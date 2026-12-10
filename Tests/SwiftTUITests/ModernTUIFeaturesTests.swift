import XCTest
@testable import SwiftTUI
@testable import SwiftTUITesting
@testable import SwiftTUIGallery

@MainActor
final class ModernTUIFeaturesTests: XCTestCase {

    // MARK: - Phase 0 & 1: Inline DiffRenderer, Scrollback insertBefore, ScrollView Horizontal, Markdown Wrapping

    func testInlineDiffRendererPreservesScrollbackAndInsertBefore() {
        let renderer = DiffRenderer(useSynchronizedOutput: true, inlineMode: true)
        var buf1 = Buffer(width: 20, height: 4)
        buf1.writeString(x: 0, y: 0, "Line 0", style: .default)
        buf1.writeString(x: 2, y: 2, "Line 2", style: .default)

        let frame1 = renderer.render(previous: nil, current: buf1)
        // Must NEVER clear full screen (CSI 2J) or set absolute scroll regions (DECSTBM)
        XCTAssertFalse(frame1.contains("\u{1B}[2J"))
        XCTAssertTrue(frame1.contains("\u{1B}[J"))
        XCTAssertTrue(frame1.contains("Line 0"))
        XCTAssertTrue(frame1.contains("Line 2"))

        // Identical frame emits 0 bytes
        let noop = renderer.render(previous: buf1, current: buf1)
        XCTAssertEqual(noop, "")

        // Test insertBefore via HeadlessBackend
        let backend = HeadlessBackend(width: 40, height: 6)
        let app = TerminalApplication(rootView: Text("Inline UI"), backend: backend)
        app.renderFrame()
        app.insertBefore("Permanent log 1\nPermanent log 2")
        XCTAssertEqual(backend.scrollbackLines, ["Permanent log 1", "Permanent log 2"])

        // ViewportMode helpers
        XCTAssertFalse(ViewportMode.alternateScreen.isInline)
        XCTAssertTrue(ViewportMode.inline(height: 8).isInline)
        XCTAssertTrue(ViewportMode.inlineAuto(maxHeight: 12).isInline)
    }

    func testScrollViewHorizontalScrollingAndScrollbar() {
        let wideLine = String(repeating: "ABCDEFGHIJ", count: 6) // 60 cols
        let harness = TestHarness(
            rootView: ScrollView(.horizontal) {
                Text(wideLine)
            },
            width: 20,
            height: 3
        )
        XCTAssertTrue(harness.snapshot().contains("ABCDEFGHIJ"))

        // Scroll right via mouse wheel
        harness.application.handleEvent(.mouse(MouseEvent(kind: .scrollRight, x: 5, y: 0)))
        let afterRight = harness.snapshot()
        XCTAssertTrue(afterRight.contains("EFGHIJ"))

        // Scroll back left via Shift+scrollUp
        harness.application.handleEvent(.mouse(MouseEvent(kind: .scrollUp, x: 5, y: 0, modifiers: [.shift])))
        XCTAssertTrue(harness.snapshot().contains("ABCD"))
    }

    func testMarkdownSoftWordWrapping() {
        let longPara = "SwiftTUI now wraps long markdown paragraphs cleanly across multiple lines without clipping."
        let harness = TestHarness(rootView: Markdown(longPara), width: 30, height: 6)
        let rows = harness.snapshot().split(separator: "\n").map(String.init).filter { !$0.isEmpty }
        XCTAssertGreaterThanOrEqual(rows.count, 3)
        XCTAssertTrue(harness.snapshot().contains("clipping."))
    }

    // MARK: - Phase 2: In-App Mouse Text Selection & OSC-52 Clipboard Read

    func testInAppTextSelectionDragWordLineAndCopy() {
        let harness = TestHarness(
            rootView: VStack(alignment: .leading, spacing: 0) {
                Text("Hello SwiftTUI World")
                Text("Second Line Here")
            },
            width: 30,
            height: 4
        )

        // Drag select "SwiftTUI" on row 0 (cols 6...13)
        harness.application.handleEvent(.mouse(MouseEvent(kind: .down(.left), x: 6, y: 0)))
        harness.application.handleEvent(.mouse(MouseEvent(kind: .drag(.left), x: 13, y: 0)))
        harness.application.handleEvent(.mouse(MouseEvent(kind: .up(.left), x: 13, y: 0)))

        let extracted = harness.application.textSelection.extractSelectedText(from: harness.buffer)
        XCTAssertEqual(extracted, "SwiftTUI")

        // Copy via Alt+C -> OSC 52 clipboard
        harness.sendKey(.char("c"), modifiers: [.alt])
        XCTAssertEqual(TerminalClipboard.shared.lastCopiedText, "SwiftTUI")
        XCTAssertNil(harness.application.textSelection.selection)

        // Double-click word selection on "Second" (x=2, y=1)
        let ctrl = harness.application.textSelection
        ctrl.handleMouse(MouseEvent(kind: .down(.left), x: 2, y: 1), in: harness.buffer, now: 100.0)
        ctrl.handleMouse(MouseEvent(kind: .down(.left), x: 2, y: 1), in: harness.buffer, now: 100.1)
        XCTAssertEqual(ctrl.extractSelectedText(from: harness.buffer), "Second")

        // Triple-click line selection on row 1
        ctrl.handleMouse(MouseEvent(kind: .down(.left), x: 2, y: 1), in: harness.buffer, now: 100.2)
        XCTAssertEqual(ctrl.extractSelectedText(from: harness.buffer), "Second Line Here")
    }

    func testOSC52ClipboardReadParsingAndCallback() {
        let readQuery = TerminalClipboard.encodeOSC52ReadSequence(target: .clipboard, isTmux: false)
        XCTAssertEqual(readQuery, "\u{1B}]52;c;?\u{07}")

        let parser = ANSIInputParser()
        let b64 = Data("CopiedFromHost".utf8).base64EncodedString()
        let events = parser.parse(Array("\u{1B}]52;c;\(b64)\u{07}".utf8))
        XCTAssertEqual(events, [.clipboardData("CopiedFromHost")])

        final class Box: @unchecked Sendable { var value: String? }
        let received = Box()
        TerminalClipboard.shared.requestRead { text in
            received.value = text
        }
        let harness = TestHarness(rootView: Text("Clipboard Test"), width: 30, height: 3)
        harness.application.handleEvent(.clipboardData("CopiedFromHost"))
        XCTAssertEqual(received.value, "CopiedFromHost")
        XCTAssertEqual(TerminalClipboard.shared.lastReadText, "CopiedFromHost")
        _ = TerminalClipboard.shared.drainPendingOSC52Sequence()
    }

    // MARK: - Phase 3: Modern DEC/OSC Protocols (CSI ? 2031, OSC 9/99/777, OSC 66, OSC 133)

    func testLiveColorSchemeNotificationsAndModernOSCProtocols() {
        let parser = ANSIInputParser()
        XCTAssertEqual(parser.parse(Array("\u{1B}[?997;1n".utf8)), [.colorSchemeChanged(.dark)])
        XCTAssertEqual(parser.parse(Array("\u{1B}[?997;2n".utf8)), [.colorSchemeChanged(.light)])

        let harness = TestHarness(rootView: Text("Theme Watch"), width: 20, height: 3)
        XCTAssertEqual(harness.application.colorScheme, .dark)
        harness.application.handleEvent(.colorSchemeChanged(.light))
        XCTAssertEqual(harness.application.colorScheme, .light)

        // Desktop notifications
        XCTAssertEqual(
            TerminalCapabilities.encodeNotificationSequence(title: "Build", body: "Passed", protocol: .osc777),
            "\u{1B}]777;notify;Build;Passed\u{07}"
        )
        XCTAssertEqual(
            TerminalCapabilities.encodeNotificationSequence(title: "Build", body: "Passed", protocol: .osc9),
            "\u{1B}]9;Build: Passed\u{07}"
        )
        XCTAssertTrue(
            TerminalCapabilities.encodeNotificationSequence(title: "Build", body: "Passed", protocol: .osc99)
                .contains("\u{1B}]99;i=1:d=0:p=title;Build")
        )

        // Notification queue drains through DiffRenderer
        TerminalNotificationCenter.shared.post(title: "Agent", body: "Ready", protocol: .osc777)
        let renderer = DiffRenderer(useSynchronizedOutput: false)
        let buf = Buffer(width: 10, height: 2)
        let out = renderer.render(previous: buf, current: buf)
        XCTAssertTrue(out.contains("\u{1B}]777;notify;Agent;Ready\u{07}"))

        // OSC 66 & OSC 133
        XCTAssertEqual(TerminalCapabilities.encodeOSC66TextSizing(text: "Title", scale: 3), "\u{1B}]66;s=3;Title\u{07}")
        XCTAssertEqual(ShellIntegrationMarker.promptStart.ansiSequence, "\u{1B}]133;A\u{07}")
        XCTAssertEqual(ShellIntegrationMarker.commandFinished(exitCode: 0).ansiSequence, "\u{1B}]133;D;0\u{07}")

        // Capability detection for Ghostty
        let ghostty = TerminalCapabilities.detect(environment: ["TERM": "xterm-ghostty", "TERM_PROGRAM": "ghostty"])
        XCTAssertTrue(ghostty.supportsColorSchemeNotifications)
        XCTAssertTrue(ghostty.supportsGraphemeClustering)
        XCTAssertTrue(ghostty.supportsTextSizing)
    }

    // MARK: - Phase 4: Kitty Image ID Caching, Deletion, Tmux Passthrough & Cross-Platform Decoders

    func testKittyGraphicsLifecycleCachingDeletionAndDecoders() {
        let bmp = PixelBitmap(width: 2, height: 2, fill: PixelRGBA(r: 255, g: 0, b: 128, a: 255))
        let id = bmp.kittyImageID
        XCTAssertGreaterThan(id, 0)

        let transmit = bmp.encodeKittyEscapeSequence(columns: 2, rows: 1, imageID: id)
        let place = PixelBitmap.encodeKittyPlaceSequence(imageID: id, columns: 2, rows: 1)
        let placement1 = GraphicsPlacement(origin: Point(x: 0, y: 0), sequence: transmit, kittyImageID: id, kittyPlaceSequence: place)
        let placementMoved = GraphicsPlacement(origin: Point(x: 4, y: 1), sequence: transmit, kittyImageID: id, kittyPlaceSequence: place)

        let renderer = DiffRenderer(useSynchronizedOutput: false)
        var buf1 = Buffer(width: 10, height: 4)
        buf1.graphicsPlacements = [placement1]

        // 1. First frame transmits full payload
        let out1 = renderer.render(previous: nil, current: buf1)
        XCTAssertTrue(out1.contains("a=T,f=32"))

        // 2. Identical second frame is a 0-byte no-op (bug fix verified)
        let out2 = renderer.render(previous: buf1, current: buf1)
        XCTAssertEqual(out2, "")

        // 3. Moving same image emits lightweight a=p placement instead of re-transmitting
        var buf2 = Buffer(width: 10, height: 4)
        buf2.graphicsPlacements = [placementMoved]
        let out3 = renderer.render(previous: buf1, current: buf2)
        XCTAssertTrue(out3.contains("a=p,i=\(id)"))
        XCTAssertFalse(out3.contains("a=T,f=32"))

        // 4. Removing image emits Kitty delete sequence a=d,d=I,i=<id>
        let buf3 = Buffer(width: 10, height: 4)
        let out4 = renderer.render(previous: buf2, current: buf3)
        XCTAssertTrue(out4.contains("a=d,d=I,i=\(id)"))

        // 5. Tmux passthrough wrapping
        let tmuxWrapped = PixelBitmap.wrapTmuxPassthrough("\u{1B}_Ga=d;\u{1B}\\")
        XCTAssertTrue(tmuxWrapped.hasPrefix("\u{1B}Ptmux;\u{1B}\u{1B}_G"))

        // 6. Cross-platform PPM P6 decoder
        let ppmHeader = "P6\n2 1\n255\n"
        var ppmData = Data(ppmHeader.utf8)
        ppmData.append(contentsOf: [255, 0, 0, 0, 255, 0])
        let decoded = PixelBitmap(ppmData: ppmData)
        XCTAssertEqual(decoded?.width, 2)
        XCTAssertEqual(decoded?.height, 1)
        XCTAssertEqual(decoded?.pixel(x: 0, y: 0), PixelRGBA(r: 255, g: 0, b: 0, a: 255))
        XCTAssertEqual(decoded?.pixel(x: 1, y: 0), PixelRGBA(r: 0, g: 255, b: 0, a: 255))
    }

    // MARK: - Phase 5: Syntax Highlighter, Intra-Line Diffs & AI Agent Widgets

    func testSyntaxHighlighterIntraLineDiffsAndAgentWidgets() {
        let swiftSpans = SyntaxHighlighter.highlight(line: "let x = 42 // answer", language: .swift)
        XCTAssertTrue(swiftSpans.contains { $0.text == "let" && $0.style.modifiers.contains(.bold) })
        XCTAssertTrue(swiftSpans.contains { $0.text == "42" })
        XCTAssertTrue(swiftSpans.contains { $0.text == "// answer" && $0.style.modifiers.contains(.italic) })

        let intra = DiffView.computeIntraLineSpans(
            old: "let count = 10",
            new: "let count = 20",
            baseRemoved: .default,
            emphRemoved: CellStyle(fg: .brightRed, modifiers: [.bold]),
            baseAdded: .default,
            emphAdded: CellStyle(fg: .brightGreen, modifiers: [.bold])
        )
        XCTAssertTrue(intra.oldSpans.contains { $0.text == "10" && $0.style.modifiers.contains(.bold) })
        XCTAssertTrue(intra.newSpans.contains { $0.text == "20" && $0.style.modifiers.contains(.bold) })

        // ToolCallCard expand/collapse
        let cardHarness = TestHarness(
            rootView: ToolCallCard("run_tests", subtitle: "swift test", status: .succeeded, duration: "1.1s") {
                Text("28 tests passed")
            },
            width: 50,
            height: 4
        )
        XCTAssertTrue(cardHarness.snapshot().contains("DONE"))
        XCTAssertFalse(cardHarness.snapshot().contains("28 tests passed"))
        cardHarness.sendKey(.enter)
        XCTAssertTrue(cardHarness.snapshot().contains("28 tests passed"))

        // ApprovalPrompt keyboard decision
        var decision: ApprovalDecision?
        let promptHarness = TestHarness(
            rootView: ApprovalPrompt("Run rm -rf .build?", detail: "Workspace cleanup") { d in
                decision = d
            },
            width: 60,
            height: 6
        )
        promptHarness.sendKey(.char("y"))
        XCTAssertEqual(decision, .allow)

        // StreamingMarkdown
        let smHarness = TestHarness(
            rootView: StreamingMarkdown("# Plan\n\n```swift\nlet ok = true\n```", isStreaming: true),
            width: 50,
            height: 8
        )
        XCTAssertTrue(smHarness.snapshot().contains("Plan"))
        XCTAssertTrue(smHarness.snapshot().contains("let ok = true"))
    }

    // MARK: - Phase 6: VT100 Emulator & TerminalView Grid Mode

    func testVT100EmulatorCursorOverwriteSGRAndAltScreen() {
        let emu = VT100Emulator(cols: 30, rows: 5)
        emu.feed("Progress: 10%\rProgress: 100%\n")
        XCTAssertEqual(emu.plainTextRow(0), "Progress: 100%")

        // Cursor positioning
        emu.feed("\u{1B}[3;5HHello")
        XCTAssertEqual(emu.plainTextRow(2), "    Hello")

        // Alternate screen save/restore
        emu.feed("\u{1B}[?1049h\u{1B}[1;1HAltScreen")
        XCTAssertTrue(emu.isAlternateScreen)
        XCTAssertEqual(emu.plainTextRow(0), "AltScreen")
        emu.feed("\u{1B}[?1049l")
        XCTAssertFalse(emu.isAlternateScreen)
        XCTAssertEqual(emu.plainTextRow(0), "Progress: 100%")

        // TerminalView rendering VT100 grid
        let sess = TerminalSession(cols: 30, rows: 5)
        sess.feedOutput("\u{1B}[1;1H\u{1B}[32mVT100 OK\u{1B}[0m")
        let harness = TestHarness(rootView: TerminalView(session: sess, title: "PTY", useVT100Grid: true), width: 30, height: 6)
        XCTAssertTrue(harness.snapshot().contains("VT100 OK"))
    }

    // MARK: - Phase 7: KeyChord Registry, Contextual ShortcutBar & Vim Modal Controller

    func testKeyChordsShortcutBarAndVimModalEditing() {
        var topTriggered = false
        var commentTriggered = false

        let harness = TestHarness(
            rootView: VStack(alignment: .leading, spacing: 0) {
                Text("Main View")
                    .keyBinding(.sequence("g", "g"), label: "Top") { topTriggered = true }
                    .keyBinding(KeyChord.ctrl("k").then(.ctrl("c")), label: "Comment") { commentTriggered = true }
                Spacer()
                ShortcutBar(extraItems: [(key: "?", label: "Help")])
            },
            width: 60,
            height: 4
        )

        // ShortcutBar auto-renders registered bindings
        let screen = harness.snapshot()
        XCTAssertTrue(screen.contains("g g"))
        XCTAssertTrue(screen.contains("Top"))
        XCTAssertTrue(screen.contains("Comment"))

        // Multi-key chord: g then g
        harness.sendKey(.char("g"))
        XCTAssertFalse(topTriggered)
        harness.sendKey(.char("g"))
        XCTAssertTrue(topTriggered)

        // Multi-key modifier chord: Ctrl+K then Ctrl+C
        harness.sendKey(.char("k"), modifiers: [.control])
        XCTAssertFalse(commentTriggered)
        harness.sendKey(.char("c"), modifiers: [.control])
        XCTAssertTrue(commentTriggered)

        // VimModalController
        var vim = VimModalController(mode: .normal)
        var lines = ["first line", "second line"]
        var row = 0, col = 0
        XCTAssertTrue(vim.handle(KeyEvent(.char("j")), lines: &lines, cursorLine: &row, cursorCol: &col))
        XCTAssertEqual(row, 1)
        XCTAssertTrue(vim.handle(KeyEvent(.char("d")), lines: &lines, cursorLine: &row, cursorCol: &col))
        XCTAssertTrue(vim.handle(KeyEvent(.char("d")), lines: &lines, cursorLine: &row, cursorCol: &col))
        XCTAssertEqual(lines, ["first line"])
        XCTAssertTrue(vim.handle(KeyEvent(.char("p")), lines: &lines, cursorLine: &row, cursorCol: &col))
        XCTAssertEqual(lines, ["first line", "second line"])
        XCTAssertTrue(vim.handle(KeyEvent(.char("i")), lines: &lines, cursorLine: &row, cursorCol: &col))
        XCTAssertEqual(vim.mode, .insert)
        XCTAssertTrue(vim.handle(KeyEvent(.escape), lines: &lines, cursorLine: &row, cursorCol: &col))
        XCTAssertEqual(vim.mode, .normal)
    }

    // MARK: - Phase 8: FlowLayout, StreamTerminalBackend, AsciinemaRecorder & DebugInspector

    func testFlowLayoutStreamBackendAsciinemaAndDebugInspector() {
        // 1. FlowLayout wrapping
        let flowHarness = TestHarness(
            rootView: FlowLayout(horizontalSpacing: 1, verticalSpacing: 0) {
                Text("[Swift]")
                Text("[Ratatui]")
                Text("[Ghostty]")
                Text("[Kitty]")
            },
            width: 18,
            height: 4
        )
        let flowLines = flowHarness.snapshot().split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertTrue(flowLines[0].contains("[Swift]"))
        XCTAssertTrue(flowLines[0].contains("[Ratatui]"))
        XCTAssertTrue(flowLines[1].contains("[Ghostty]"))

        // 2. StreamTerminalBackend (SSH / WebSocket adapter)
        final class OutputBox: @unchecked Sendable {
            var chunks: [String] = []
        }
        let box = OutputBox()
        let stream = StreamTerminalBackend(initialSize: Size(width: 40, height: 10)) { bytes in
            box.chunks.append(String(decoding: bytes, as: UTF8.self))
        }
        try? stream.setup()
        stream.pushInput(Array("a".utf8))
        let polled = stream.pollEvents(timeoutMs: 10)
        XCTAssertEqual(polled, [.key(KeyEvent(.char("a")))])
        stream.notifyResize(width: 100, height: 30)
        XCTAssertEqual(stream.size(), Size(width: 100, height: 30))
        stream.flush(flowHarness.buffer)
        XCTAssertFalse(box.chunks.isEmpty)

        // 3. Asciinema v2 (.cast) recorder
        let recorder = AsciinemaRecorder(width: 18, height: 4, title: "Flow Demo")
        recorder.record(buffer: flowHarness.buffer, delay: 0.25)
        let cast = recorder.exportCastV2()
        XCTAssertTrue(cast.contains("\"version\": 2"))
        XCTAssertTrue(cast.contains("\"title\": \"Flow Demo\""))
        XCTAssertTrue(cast.contains("0.250000, \"o\""))

        // 4. DebugInspector overlay
        let inspHarness = TestHarness(
            rootView: Text("App Body").debugInspector(isPresented: true),
            width: 50,
            height: 12
        )
        let inspText = inspHarness.snapshot()
        XCTAssertTrue(inspText.contains("Inspector"))
        XCTAssertTrue(inspText.contains("50x12"))
    }

    func testTextEditorVimModeAndGalleryAIModernCategory() {
        // 1. TextEditor wired to VimModalController via .editorInputMode(.vim)
        var code = "line one\nline two"
        let editorHarness = TestHarness(
            rootView: TextEditor(text: Binding(get: { code }, set: { code = $0 }), id: "vimEd")
                .editorInputMode(.vim),
            width: 40,
            height: 6
        )
        editorHarness.activeFocusID = "vimEd"
        // In Normal mode: j moves to line 2, dd deletes line 2
        editorHarness.sendKey(.char("j"))
        editorHarness.sendKey(.char("d"))
        editorHarness.sendKey(.char("d"))
        XCTAssertEqual(code, "line one")

        // i enters Insert mode, type "!", Esc returns to Normal mode
        editorHarness.sendKey(.char("i"))
        editorHarness.sendKey(.char("!"))
        editorHarness.sendKey(.escape)
        XCTAssertTrue(code.contains("!"))

        // 2. Gallery "AI & Modern TUI" category renders cleanly
        let vm = GalleryViewModel()
        vm.selectedCategory = .aiAndModern
        let galleryHarness = TestHarness(rootView: GalleryMainView(viewModel: vm), width: 120, height: 36)
        let snap = galleryHarness.snapshot()
        XCTAssertTrue(snap.contains("AI & Modern TUI"))
        XCTAssertTrue(snap.contains("Permission Required"))
        XCTAssertTrue(snap.contains("[Inline Mode]"))
    }
}
