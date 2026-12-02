import Foundation

// MARK: - ANSI SGR Text Parser for Terminal Logs

/// Parses ANSI SGR escape sequences (`\e[...m`) inside raw log lines into `[StyledSpan]`.
public enum ANSISGRParser {
    /// Converts a string containing ANSI SGR color/attribute codes into `[StyledSpan]`.
    public static func parse(_ raw: String, defaultStyle: CellStyle = .default) -> [StyledSpan] {
        guard raw.contains("\u{1B}") else {
            return [StyledSpan(raw, style: defaultStyle)]
        }

        var spans: [StyledSpan] = []
        var currentStyle = defaultStyle
        var currentText = ""

        func flush() {
            if !currentText.isEmpty {
                spans.append(StyledSpan(currentText, style: currentStyle))
                currentText.removeAll(keepingCapacity: true)
            }
        }

        let scalars = Array(raw.unicodeScalars)
        let n = scalars.count
        var i = 0

        while i < n {
            let s = scalars[i]
            if s.value == 0x1B, i + 1 < n, scalars[i + 1].value == 0x5B { // ESC [
                // Scan until SGR final byte ('m') or other CSI terminator (0x40...0x7E)
                var j = i + 2
                var params = ""
                let limit = min(n, i + 66)
                while j < limit {
                    let v = scalars[j].value
                    if v >= 0x40 && v <= 0x7E {
                        if v == 0x6D { // 'm'
                            flush()
                            applySGR(params: params, to: &currentStyle, defaultStyle: defaultStyle)
                        }
                        j += 1
                        break
                    }
                    params.unicodeScalars.append(scalars[j])
                    j += 1
                }
                i = j
                continue
            }
            currentText.unicodeScalars.append(s)
            i += 1
        }

        flush()
        return spans.isEmpty ? [StyledSpan("", style: defaultStyle)] : spans
    }

    private static func applySGR(params: String, to style: inout CellStyle, defaultStyle: CellStyle) {
        let codes: [Int]
        if params.isEmpty {
            codes = [0]
        } else {
            codes = params.split(separator: ";").compactMap { Int($0) }
        }
        var idx = 0
        while idx < codes.count {
            let code = codes[idx]
            switch code {
            case 0:
                style = defaultStyle
            case 1:  style.modifiers.insert(.bold)
            case 2:  style.modifiers.insert(.dim)
            case 3:  style.modifiers.insert(.italic)
            case 4:  style.modifiers.insert(.underlined)
            case 7:  style.modifiers.insert(.reversed)
            case 9:  style.modifiers.insert(.strikethrough)
            case 22: style.modifiers.remove([.bold, .dim])
            case 23: style.modifiers.remove(.italic)
            case 24: style.modifiers.remove(.underlined)
            case 27: style.modifiers.remove(.reversed)
            case 29: style.modifiers.remove(.strikethrough)
            case 30: style.fg = .black
            case 31: style.fg = .red
            case 32: style.fg = .green
            case 33: style.fg = .yellow
            case 34: style.fg = .blue
            case 35: style.fg = .magenta
            case 36: style.fg = .cyan
            case 37: style.fg = .white
            case 39: style.fg = defaultStyle.fg
            case 90: style.fg = .brightBlack
            case 91: style.fg = .brightRed
            case 92: style.fg = .brightGreen
            case 93: style.fg = .brightYellow
            case 94: style.fg = .brightBlue
            case 95: style.fg = .brightMagenta
            case 96: style.fg = .brightCyan
            case 97: style.fg = .brightWhite
            case 40: style.bg = .black
            case 41: style.bg = .red
            case 42: style.bg = .green
            case 43: style.bg = .yellow
            case 44: style.bg = .blue
            case 45: style.bg = .magenta
            case 46: style.bg = .cyan
            case 47: style.bg = .white
            case 49: style.bg = defaultStyle.bg
            case 100: style.bg = .brightBlack
            case 101: style.bg = .brightRed
            case 102: style.bg = .brightGreen
            case 103: style.bg = .brightYellow
            case 104: style.bg = .brightBlue
            case 105: style.bg = .brightMagenta
            case 106: style.bg = .brightCyan
            case 107: style.bg = .brightWhite
            case 38, 48:
                let isBg = (code == 48)
                if idx + 2 < codes.count && codes[idx + 1] == 5 {
                    let color = Color.indexed(UInt8(clamping: codes[idx + 2]))
                    if isBg { style.bg = color } else { style.fg = color }
                    idx += 2
                } else if idx + 4 < codes.count && codes[idx + 1] == 2 {
                    let r = UInt8(clamping: codes[idx + 2])
                    let g = UInt8(clamping: codes[idx + 3])
                    let b = UInt8(clamping: codes[idx + 4])
                    let color = Color.rgb(r, g, b)
                    if isBg { style.bg = color } else { style.fg = color }
                    idx += 4
                }
            default:
                break
            }
            idx += 1
        }
    }
}

// MARK: - LogView (Streaming ANSI Log Viewer with Auto-Tail & Filter)

internal struct LogViewWidgetState {
    var scrollOffset: Int = 0
    var autoFollow: Bool = true
}

/// High-performance streaming log viewer (analogous to Textual's `RichLog` and Ratatui's `tui-logger`).
/// Supports ANSI SGR color rendering, auto-tail/follow mode (`f` to toggle), optional substring filtering,
/// keyboard (`↑`/`↓`/`j`/`k`/`PageUp`/`PageDown`/`Home`/`End`) & mouse wheel scrolling, and an aligned scrollbar.
public struct LogView: View, _PrimitiveView {
    public typealias Body = Never
    public let lines: [String]
    public let filter: String
    public let showLineNumbers: Bool
    public let initiallyFollowing: Bool
    public let focusID: AnyHashable?

    public init(
        lines: [String],
        filter: String = "",
        showLineNumbers: Bool = false,
        autoFollow: Bool = true,
        id: AnyHashable? = nil
    ) {
        self.lines = lines
        self.filter = filter
        self.showLineNumbers = showLineNumbers
        self.initiallyFollowing = autoFollow
        self.focusID = id
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let logPath = context.appending("LogView").path
        let targetFocusID = focusID ?? AnyHashable(logPath)
        let store = context.store
        store.registerFocusable(targetFocusID)

        let rawLines = lines
        let activeFilter = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        let lineNums = showLineNumbers
        let initFollow = initiallyFollowing
        let theme = context.environment.theme

        return [
            RenderNode(
                id: logPath,
                flexibleAxes: [.horizontal, .vertical],
                measure: { proposal in
                    Size(
                        width: proposal.width ?? 60,
                        height: proposal.height ?? max(1, min(20, rawLines.count))
                    )
                },
                render: { rect, buffer, interactions in
                    guard !rect.isEmpty else { return }
                    store.registerFocusableRect(rect, for: targetFocusID)

                    let indexedLines: [(Int, String)]
                    if activeFilter.isEmpty {
                        indexedLines = rawLines.enumerated().map { ($0.offset + 1, $0.element) }
                    } else {
                        indexedLines = rawLines.enumerated().compactMap { idx, line in
                            line.localizedCaseInsensitiveContains(activeFilter) ? (idx + 1, line) : nil
                        }
                    }

                    guard !indexedLines.isEmpty else {
                        let emptyMsg = activeFilter.isEmpty ? "(no log entries)" : "(no entries matching \"\(activeFilter)\")"
                        buffer.writeString(
                            x: rect.minX,
                            y: rect.minY,
                            emptyMsg,
                            style: CellStyle(fg: theme.muted, modifiers: [.italic]),
                            maxWidth: rect.width
                        )
                        return
                    }

                    var state = store.widgetState(forPath: logPath, default: LogViewWidgetState(scrollOffset: 0, autoFollow: initFollow))
                    let visibleH = max(1, rect.height)
                    let maxScroll = max(0, indexedLines.count - visibleH)
                    if state.autoFollow {
                        state.scrollOffset = maxScroll
                    } else {
                        state.scrollOffset = max(0, min(maxScroll, state.scrollOffset))
                    }
                    store.setWidgetState(state, forPath: logPath, markDirty: false)

                    let needsScrollbar = indexedLines.count > visibleH && rect.width > 2
                    let contentW = needsScrollbar ? (rect.width - 1) : rect.width
                    let numWidth = max(2, String(rawLines.count).count)
                    let gutterW = lineNums ? (numWidth + 3) : 0
                    let textW = max(1, contentW - gutterW)
                    let baseStyle = CellStyle(fg: theme.primary, bg: context.environment.backgroundColor)

                    for visRow in 0..<visibleH {
                        let idx = state.scrollOffset + visRow
                        guard idx < indexedLines.count else { break }
                        let (lineNumber, text) = indexedLines[idx]
                        let rowY = rect.minY + visRow

                        if lineNums {
                            let numStr = String(format: "%\(numWidth)d │ ", lineNumber)
                            buffer.writeString(
                                x: rect.minX,
                                y: rowY,
                                numStr,
                                style: CellStyle(fg: theme.muted, bg: context.environment.backgroundColor),
                                maxWidth: gutterW
                            )
                        }

                        let spans = ANSISGRParser.parse(text, defaultStyle: baseStyle)
                        buffer.writeSpans(
                            x: rect.minX + gutterW,
                            y: rowY,
                            spans,
                            baseStyle: baseStyle,
                            maxWidth: textW
                        )
                    }

                    if needsScrollbar {
                        buffer.drawVerticalScrollbar(
                            x: rect.maxX - 1,
                            y: rect.minY,
                            height: rect.height,
                            contentLength: indexedLines.count,
                            viewportLength: visibleH,
                            offset: state.scrollOffset,
                            style: .line,
                            thumbStyle: CellStyle(fg: state.autoFollow ? theme.success : theme.accent),
                            trackStyle: CellStyle(fg: theme.muted)
                        )
                    }

                    interactions.registerMouseTarget(rect: rect, zIndex: 2) { mouse in
                        switch mouse.kind {
                        case .scrollUp:
                            if state.scrollOffset > 0 {
                                state.scrollOffset = max(0, state.scrollOffset - 3)
                                state.autoFollow = false
                                store.setWidgetState(state, forPath: logPath, markDirty: true)
                                return true
                            }
                        case .scrollDown:
                            if state.scrollOffset < maxScroll {
                                state.scrollOffset = min(maxScroll, state.scrollOffset + 3)
                                state.autoFollow = (state.scrollOffset >= maxScroll)
                                store.setWidgetState(state, forPath: logPath, markDirty: true)
                                return true
                            }
                        case .down(.left):
                            store.activeFocusID = targetFocusID
                            store.markDirty()
                            return true
                        default:
                            break
                        }
                        return false
                    }

                    interactions.registerFocusedKeyHandler(for: targetFocusID) { key in
                        switch key.key {
                        case .up,
                             .char("k") where key.modifiers.isEmpty:
                            state.scrollOffset = max(0, state.scrollOffset - 1)
                            state.autoFollow = false
                            store.setWidgetState(state, forPath: logPath, markDirty: true)
                            return true
                        case .down,
                             .char("j") where key.modifiers.isEmpty:
                            state.scrollOffset = min(maxScroll, state.scrollOffset + 1)
                            state.autoFollow = (state.scrollOffset >= maxScroll)
                            store.setWidgetState(state, forPath: logPath, markDirty: true)
                            return true
                        case .pageUp:
                            state.scrollOffset = max(0, state.scrollOffset - visibleH)
                            state.autoFollow = false
                            store.setWidgetState(state, forPath: logPath, markDirty: true)
                            return true
                        case .pageDown:
                            state.scrollOffset = min(maxScroll, state.scrollOffset + visibleH)
                            state.autoFollow = (state.scrollOffset >= maxScroll)
                            store.setWidgetState(state, forPath: logPath, markDirty: true)
                            return true
                        case .home,
                             .char("g") where key.modifiers.isEmpty:
                            state.scrollOffset = 0
                            state.autoFollow = false
                            store.setWidgetState(state, forPath: logPath, markDirty: true)
                            return true
                        case .end,
                             .char("G"):
                            state.scrollOffset = maxScroll
                            state.autoFollow = true
                            store.setWidgetState(state, forPath: logPath, markDirty: true)
                            return true
                        case .char("f") where key.modifiers.isEmpty:
                            state.autoFollow.toggle()
                            if state.autoFollow { state.scrollOffset = maxScroll }
                            store.setWidgetState(state, forPath: logPath, markDirty: true)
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
