import Foundation
import Observation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - TerminalSession (Nested Subprocess / Real PTY & VT100 Interactive Controller)

/// Manages a live subprocess (either a real POSIX PTY via `openpty` or standard pipes / simulated stream)
/// for embedding inside `TerminalView`. Captures output into both a line scrollback buffer and a full `VT100Emulator` grid.
@Observable
@MainActor
public final class TerminalSession {
    public let executablePath: String
    public let arguments: [String]
    public let maxScrollbackLines: Int
    /// Full 2D VT100/ANSI screen emulator updated alongside line scrollback.
    public let emulator: VT100Emulator

    public private(set) var lines: [String] = []
    public private(set) var isRunning: Bool = false
    public private(set) var exitCode: Int32? = nil
    public private(set) var isUsingPTY: Bool = false
    private var partialLine: String = ""

    #if !os(iOS)
    private var process: Process?
    private var stdinPipe: Pipe?
    private var stdoutPipe: Pipe?
    private var ptyMasterFD: Int32 = -1
    private var ptyMasterHandle: FileHandle?
    #endif

    public init(
        executablePath: String = "/bin/sh",
        arguments: [String] = [],
        maxScrollbackLines: Int = 2_000,
        cols: Int = 80,
        rows: Int = 24
    ) {
        self.executablePath = executablePath
        self.arguments = arguments
        self.maxScrollbackLines = max(10, maxScrollbackLines)
        self.emulator = VT100Emulator(cols: cols, rows: rows, maxScrollbackRows: maxScrollbackLines)
    }

    /// Starts the subprocess attached to a real POSIX pseudo-terminal (`openpty`) so interactive CLI tools
    /// (`vim`, `fzf`, `htop`, `git diff`, colorized progress bars) see `isatty == true` and receive `TIOCSWINSZ` resizes.
    public func startPTY(
        cols: Int = 80,
        rows: Int = 24,
        environment: [String: String]? = nil,
        workingDirectory: URL? = nil
    ) throws {
        #if !os(iOS) && (canImport(Darwin) || canImport(Glibc))
        guard !isRunning else { return }
        var masterFD: Int32 = -1
        var slaveFD: Int32 = -1
        var ws = winsize(ws_row: UInt16(max(1, rows)), ws_col: UInt16(max(1, cols)), ws_xpixel: 0, ws_ypixel: 0)
        guard openpty(&masterFD, &slaveFD, nil, nil, &ws) == 0 else {
            try start(environment: environment, workingDirectory: workingDirectory)
            return
        }

        emulator.resize(cols: cols, rows: rows)
        let slaveHandle = FileHandle(fileDescriptor: slaveFD, closeOnDealloc: true)
        let masterHandle = FileHandle(fileDescriptor: masterFD, closeOnDealloc: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        if let workingDirectory {
            proc.currentDirectoryURL = workingDirectory
        }
        var env = environment ?? ProcessInfo.processInfo.environment
        env["TERM"] = env["TERM"] ?? "xterm-256color"
        env["COLORTERM"] = "truecolor"
        proc.environment = env
        proc.standardInput = slaveHandle
        proc.standardOutput = slaveHandle
        proc.standardError = slaveHandle

        masterHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            let chunk = String(decoding: data, as: UTF8.self)
            Task { @MainActor [weak self] in
                self?.feedOutput(chunk)
            }
        }

        proc.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { @MainActor [weak self] in
                self?.isRunning = false
                self?.isUsingPTY = false
                self?.exitCode = status
                self?.ptyMasterHandle?.readabilityHandler = nil
                self?.ptyMasterHandle = nil
                self?.ptyMasterFD = -1
            }
        }

        try proc.run()
        self.process = proc
        self.ptyMasterFD = masterFD
        self.ptyMasterHandle = masterHandle
        self.isRunning = true
        self.isUsingPTY = true
        self.exitCode = nil
        #else
        try start(environment: environment, workingDirectory: workingDirectory)
        #endif
    }

    /// Updates the PTY window size (`TIOCSWINSZ`) and VT100 grid dimensions.
    public func resize(cols: Int, rows: Int) {
        let c = max(1, cols)
        let r = max(1, rows)
        emulator.resize(cols: c, rows: r)
        #if !os(iOS) && (canImport(Darwin) || canImport(Glibc))
        if ptyMasterFD >= 0 {
            var ws = winsize(ws_row: UInt16(r), ws_col: UInt16(c), ws_xpixel: 0, ws_ypixel: 0)
            _ = ioctl(ptyMasterFD, UInt(TIOCSWINSZ), &ws)
        }
        #endif
    }

    /// Starts the subprocess and begins streaming its stdout/stderr asynchronously.
    public func start(environment: [String: String]? = nil, workingDirectory: URL? = nil) throws {
        #if !os(iOS)
        guard !isRunning else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        if let workingDirectory {
            proc.currentDirectoryURL = workingDirectory
        }
        var env = environment ?? ProcessInfo.processInfo.environment
        env["TERM"] = env["TERM"] ?? "xterm-256color"
        env["CLICOLOR_FORCE"] = "1"
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = outPipe

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            let chunk = String(decoding: data, as: UTF8.self)
            Task { @MainActor [weak self] in
                self?.feedOutput(chunk)
            }
        }

        proc.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { @MainActor [weak self] in
                self?.isRunning = false
                self?.exitCode = status
                if let pending = self?.partialLine, !pending.isEmpty {
                    self?.appendLine(pending)
                    self?.partialLine = ""
                }
            }
        }

        try proc.run()
        self.process = proc
        self.stdinPipe = inPipe
        self.stdoutPipe = outPipe
        self.isRunning = true
        self.exitCode = nil
        #endif
    }

    /// Sends raw text / keystrokes to the running subprocess's stdin or PTY master.
    public func sendInput(_ text: String) {
        #if !os(iOS)
        guard isRunning, let data = text.data(using: .utf8) else { return }
        if let master = ptyMasterHandle {
            try? master.write(contentsOf: data)
        } else if let pipe = stdinPipe {
            try? pipe.fileHandleForWriting.write(contentsOf: data)
        }
        #endif
    }

    /// Feeds ANSI-formatted output text into both the VT100 screen emulator and line scrollback buffer.
    public func feedOutput(_ chunk: String) {
        emulator.feed(chunk)
        let normalized = chunk.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let combined = partialLine + normalized
        let parts = combined.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if normalized.hasSuffix("\n") {
            for p in parts.dropLast() {
                appendLine(p)
            }
            partialLine = ""
        } else if parts.count > 1 {
            for p in parts.dropLast() {
                appendLine(p)
            }
            partialLine = parts.last ?? ""
        } else {
            partialLine = combined
        }
    }

    /// Terminates the running subprocess if active.
    public func terminate() {
        #if !os(iOS)
        stdoutPipe?.fileHandleForReading.readabilityHandler = nil
        ptyMasterHandle?.readabilityHandler = nil
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        stdinPipe = nil
        stdoutPipe = nil
        ptyMasterHandle = nil
        ptyMasterFD = -1
        isRunning = false
        isUsingPTY = false
        #endif
    }

    /// Clears all buffered output lines and resets the VT100 emulator grid.
    public func clear() {
        lines.removeAll(keepingCapacity: true)
        partialLine = ""
        emulator.reset()
    }

    /// All visible lines including any uncommitted partial prompt line.
    public var displayLines: [String] {
        partialLine.isEmpty ? lines : (lines + [partialLine])
    }

    private func appendLine(_ line: String) {
        lines.append(line)
        if lines.count > maxScrollbackLines {
            lines.removeFirst(lines.count - maxScrollbackLines)
        }
    }
}

// MARK: - TerminalView (Embedded Interactive Subprocess Pane)

internal struct TerminalViewState {
    var inputBuffer: String = ""
    var scrollOffset: Int = 0
    var autoFollow: Bool = true
}

/// Embeds an interactive `TerminalSession` (shell or subprocess) inside a `SwiftTUI` pane with
/// ANSI SGR color rendering, auto-tail scrolling, aligned `┃`/`│` scrollbar, and stdin input forwarding.
public struct TerminalView: View, _PrimitiveView {
    public typealias Body = Never
    public let session: TerminalSession
    public let title: String
    public let useVT100Grid: Bool
    public let focusID: AnyHashable?

    public init(
        session: TerminalSession,
        title: String = "Terminal",
        useVT100Grid: Bool = false,
        id: AnyHashable? = nil
    ) {
        self.session = session
        self.title = title
        self.useVT100Grid = useVT100Grid
        self.focusID = id
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let termPath = context.appending("TerminalView").path
        let targetFocusID = focusID ?? AnyHashable(termPath)
        let store = context.store
        store.registerFocusable(targetFocusID)

        let sess = session
        let headerTitle = title
        let theme = context.environment.theme
        let outputLines = sess.displayLines

        return [
            RenderNode(
                id: termPath,
                flexibleAxes: [.horizontal, .vertical],
                measure: { proposal in
                    proposal.replacingUnspecifiedDimensions(by: Size(width: 64, height: 14))
                },
                render: { rect, buffer, interactions in
                    guard !rect.isEmpty else { return }
                    store.registerFocusableRect(rect, for: targetFocusID)
                    let isFocused = (store.activeFocusID == targetFocusID)

                    var state = store.widgetState(forPath: termPath, default: TerminalViewState())

                    // 1. Header bar showing title & process status
                    let statusBadge: String
                    let statusColor: Color
                    if sess.isRunning {
                        statusBadge = "● Running"
                        statusColor = theme.success
                    } else if let code = sess.exitCode {
                        statusBadge = "○ Exited (\(code))"
                        statusColor = (code == 0) ? theme.muted : theme.error
                    } else {
                        statusBadge = "○ Ready"
                        statusColor = theme.muted
                    }

                    let headerRect = Rect(x: rect.minX, y: rect.minY, width: rect.width, height: 1)
                    buffer.fill(headerRect, symbol: " ", style: CellStyle(fg: theme.primary, bg: theme.surface))
                    buffer.writeString(
                        x: rect.minX + 1,
                        y: rect.minY,
                        "❯ \(headerTitle)",
                        style: CellStyle(fg: isFocused ? theme.accent : theme.primary, bg: theme.surface, modifiers: [.bold]),
                        maxWidth: max(1, rect.width - 16)
                    )
                    let badgeW = UnicodeWidth.width(of: statusBadge)
                    if rect.width > badgeW + 2 {
                        buffer.writeString(
                            x: rect.maxX - badgeW - 1,
                            y: rect.minY,
                            statusBadge,
                            style: CellStyle(fg: statusColor, bg: theme.surface, modifiers: [.bold]),
                            maxWidth: badgeW
                        )
                    }

                    // 2. Output viewport (leaves bottom row for interactive input line if height >= 3)
                    let hasInputRow = rect.height >= 3
                    let outputStartY = rect.minY + 1
                    let outputH = max(0, rect.height - 1 - (hasInputRow ? 1 : 0))
                    let renderVTGrid = useVT100Grid || sess.isUsingPTY || sess.emulator.isAlternateScreen

                    if outputH > 0 {
                        if renderVTGrid {
                            sess.resize(cols: max(1, rect.width), rows: outputH)
                            let gridRect = Rect(x: rect.minX, y: outputStartY, width: rect.width, height: outputH)
                            sess.emulator.render(into: &buffer, rect: gridRect)
                        } else {
                            let maxScroll = max(0, outputLines.count - outputH)
                            if state.autoFollow {
                                state.scrollOffset = maxScroll
                            } else {
                                state.scrollOffset = max(0, min(maxScroll, state.scrollOffset))
                            }
                            store.setWidgetState(state, forPath: termPath, markDirty: false)

                            let needsScroll = outputLines.count > outputH && rect.width > 2
                            let contentW = needsScroll ? (rect.width - 1) : rect.width
                            let baseStyle = CellStyle(fg: theme.primary, bg: context.environment.backgroundColor)

                            for visRow in 0..<outputH {
                                let idx = state.scrollOffset + visRow
                                guard idx < outputLines.count else { break }
                                let spans = ANSISGRParser.parse(outputLines[idx], defaultStyle: baseStyle)
                                buffer.writeSpans(
                                    x: rect.minX,
                                    y: outputStartY + visRow,
                                    spans,
                                    baseStyle: baseStyle,
                                    maxWidth: contentW
                                )
                            }

                            if needsScroll {
                                buffer.drawVerticalScrollbar(
                                    x: rect.maxX - 1,
                                    y: outputStartY,
                                    height: outputH,
                                    contentLength: outputLines.count,
                                    viewportLength: outputH,
                                    offset: state.scrollOffset,
                                    style: .line,
                                    thumbStyle: CellStyle(fg: theme.accent),
                                    trackStyle: CellStyle(fg: theme.muted)
                                )
                            }
                        }
                    }

                    // 3. Bottom stdin prompt row
                    if hasInputRow {
                        let inputY = rect.maxY - 1
                        let inputRect = Rect(x: rect.minX, y: inputY, width: rect.width, height: 1)
                        let inputBg = isFocused ? theme.surface : context.environment.backgroundColor
                        buffer.fill(inputRect, symbol: " ", style: CellStyle(fg: theme.primary, bg: inputBg))
                        let promptStr = "$ " + state.inputBuffer
                        buffer.writeString(
                            x: rect.minX,
                            y: inputY,
                            promptStr,
                            style: CellStyle(fg: isFocused ? theme.primary : theme.muted, bg: inputBg),
                            maxWidth: rect.width
                        )
                        if isFocused {
                            let curX = min(rect.maxX - 1, rect.minX + UnicodeWidth.width(of: promptStr))
                            buffer.cursorPosition = Point(x: curX, y: inputY)
                            buffer.cursorShape = .steadyBar
                        }
                    }

                    // 4. Keyboard & mouse handlers
                    interactions.registerMouseTarget(rect: rect, zIndex: 5) { mouse in
                        let maxScroll = max(0, outputLines.count - max(1, outputH))
                        switch mouse.kind {
                        case .down(.left):
                            store.activeFocusID = targetFocusID
                            store.markDirty()
                            return true
                        case .scrollUp:
                            state.scrollOffset = max(0, state.scrollOffset - 2)
                            state.autoFollow = false
                            store.setWidgetState(state, forPath: termPath, markDirty: true)
                            return true
                        case .scrollDown:
                            state.scrollOffset = min(maxScroll, state.scrollOffset + 2)
                            state.autoFollow = (state.scrollOffset >= maxScroll)
                            store.setWidgetState(state, forPath: termPath, markDirty: true)
                            return true
                        default:
                            return false
                        }
                    }

                    interactions.registerFocusedKeyHandler(for: targetFocusID) { key in
                        let maxScroll = max(0, outputLines.count - max(1, outputH))
                        switch key.key {
                        case .pageUp:
                            state.scrollOffset = max(0, state.scrollOffset - max(1, outputH))
                            state.autoFollow = false
                            store.setWidgetState(state, forPath: termPath, markDirty: true)
                            return true
                        case .pageDown:
                            state.scrollOffset = min(maxScroll, state.scrollOffset + max(1, outputH))
                            state.autoFollow = (state.scrollOffset >= maxScroll)
                            store.setWidgetState(state, forPath: termPath, markDirty: true)
                            return true
                        case .enter:
                            let cmd = state.inputBuffer
                            state.inputBuffer = ""
                            state.autoFollow = true
                            sess.feedOutput("\u{1B}[36m$\u{1B}[0m \(cmd)\n")
                            sess.sendInput(cmd + "\n")
                            store.setWidgetState(state, forPath: termPath, markDirty: true)
                            return true
                        case .backspace:
                            if !state.inputBuffer.isEmpty {
                                state.inputBuffer.removeLast()
                                store.setWidgetState(state, forPath: termPath, markDirty: true)
                            }
                            return true
                        case .space where key.modifiers.isEmpty:
                            state.inputBuffer.append(" ")
                            store.setWidgetState(state, forPath: termPath, markDirty: true)
                            return true
                        case .char(let ch) where key.modifiers.isEmpty || key.modifiers == [.shift]:
                            state.inputBuffer.append(ch)
                            store.setWidgetState(state, forPath: termPath, markDirty: true)
                            return true
                        default:
                            return false
                        }
                    }
                }
            )
        ]
    }
}
