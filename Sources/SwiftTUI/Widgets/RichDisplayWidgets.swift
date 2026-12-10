import Foundation

// MARK: - 1. Digits (Big Block-Art Dashboard Numbers & Banner Text)

/// Renders crisp 3-row Unicode block-art digits and KPI symbols (`0-9`, `:`, `.`, `-`, `+`, `%`, `/`, `,`, ` `)
/// for terminal dashboards, clocks, and telemetry counters (analogous to Textual's `Digits`).
public struct Digits: View, _PrimitiveView, Sendable {
    public typealias Body = Never
    public let text: String
    public let color: Color?

    public init(_ text: String, color: Color? = nil) {
        self.text = text
        self.color = color
    }

    private static let glyphs: [Character: [String]] = [
        "0": ["┏━┓", "┃ ┃", "┗━┛"],
        "1": [" ┓ ", " ┃ ", " ┻ "],
        "2": ["┏━┓", "┏━┛", "┗━━"],
        "3": ["┏━┓", " ━┫", "┗━┛"],
        "4": ["╻ ╻", "┗━┫", "  ╹"],
        "5": ["┏━━", "┗━┓", "┗━┛"],
        "6": ["┏━┓", "┣━┓", "┗━┛"],
        "7": ["━━┓", "  ┃", "  ╹"],
        "8": ["┏━┓", "┣━┫", "┗━┛"],
        "9": ["┏━┓", "┗━┫", "┗━┛"],
        ":": ["   ", " ● ", " ● "],
        ".": ["   ", "   ", " ● "],
        ",": ["   ", "   ", " ╻ "],
        "-": ["   ", "━━━", "   "],
        "+": ["   ", "━╋━", "   "],
        "%": ["● ╱", " ╱ ", "╱ ●"],
        "/": ["  ╱", " ╱ ", "╱  "],
        " ": ["  ", "  ", "  "]
    ]

    public static func renderRows(for text: String) -> [String] {
        var rows = ["", "", ""]
        for (idx, ch) in text.enumerated() {
            let g = glyphs[ch] ?? ["   ", " \(ch) ", "   "]
            let sep = idx > 0 ? " " : ""
            for r in 0..<3 {
                rows[r] += sep + g[r]
            }
        }
        return rows
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let rows = Self.renderRows(for: text)
        let width = rows.map { UnicodeWidth.width(of: $0) }.max() ?? 1
        let fg = color ?? context.environment.theme.accent
        let bg = context.environment.backgroundColor
        let style = CellStyle(fg: fg, bg: bg, modifiers: [.bold])

        return [
            RenderNode(
                id: "\(context.path).Digits",
                measure: { _ in Size(width: width, height: 3) },
                render: { rect, buffer, _ in
                    guard !rect.isEmpty else { return }
                    for (idx, line) in rows.enumerated() {
                        let y = rect.minY + idx
                        if y >= rect.maxY { break }
                        buffer.writeString(x: rect.minX, y: y, line, style: style, maxWidth: rect.width)
                    }
                }
            )
        ]
    }
}

// MARK: - 2. DatePicker / CalendarView (Interactive Month Calendar Grid)

/// Interactive terminal month calendar & date picker supporting arrow-key day navigation,
/// `[`/`]` or `PageUp`/`PageDown` month switching, today highlight, and mouse clicking.
public struct DatePicker: View, _PrimitiveView {
    public typealias Body = Never
    public let title: String?
    public let selection: Binding<Date>
    public let focusID: AnyHashable?
    public let calendar: Calendar

    public init(
        _ title: String? = nil,
        selection: Binding<Date>,
        id: AnyHashable? = nil,
        calendar: Calendar = Calendar(identifier: .gregorian)
    ) {
        self.title = title
        self.selection = selection
        self.focusID = id
        self.calendar = calendar
    }

    private static let monthNames = [
        "January", "February", "March", "April", "May", "June",
        "July", "August", "September", "October", "November", "December"
    ]

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let calPath = context.appending("DatePicker").path
        let targetFocusID = focusID ?? AnyHashable(calPath)
        let store = context.store
        let isEnabled = context.environment.isEnabled
        if isEnabled {
            store.registerFocusable(targetFocusID)
        }

        let binding = selection
        let cal = calendar
        let headerTitle = title
        let theme = context.environment.theme

        return [
            RenderNode(
                id: calPath,
                measure: { _ in
                    // 7 columns * 3 chars = 21 + 2 border/padding = 24 wide; header + weekdays + 6 week rows = 8 + optional title
                    Size(width: 24, height: headerTitle == nil ? 8 : 9)
                },
                render: { rect, buffer, interactions in
                    guard !rect.isEmpty else { return }
                    if isEnabled {
                        store.registerFocusableRect(rect, for: targetFocusID)
                    }
                    let isFocused = isEnabled && (store.activeFocusID == targetFocusID)
                    let selectedDate = binding.wrappedValue
                    let comps = cal.dateComponents([.year, .month, .day], from: selectedDate)
                    let year = comps.year ?? 2026
                    let month = max(1, min(12, comps.month ?? 1))
                    let selectedDay = comps.day ?? 1

                    let todayComps = cal.dateComponents([.year, .month, .day], from: Date())
                    let isCurrentMonth = (todayComps.year == year && todayComps.month == month)

                    var rowY = rect.minY
                    if let headerTitle, !headerTitle.isEmpty {
                        buffer.writeString(
                            x: rect.minX,
                            y: rowY,
                            headerTitle,
                            style: CellStyle(fg: theme.accent, bg: context.environment.backgroundColor, modifiers: [.bold]),
                            maxWidth: rect.width
                        )
                        rowY += 1
                    }

                    // Month & Year header with [<] and [>] affordances
                    let monthLabel = "\(Self.monthNames[month - 1]) \(year)"
                    let navHeader = "◀ \(UnicodeWidth.fit(monthLabel, width: 17, alignment: .center)) ▶"
                    buffer.writeString(
                        x: rect.minX,
                        y: rowY,
                        navHeader,
                        style: CellStyle(fg: isFocused ? theme.warning : theme.primary, bg: theme.surface, modifiers: [.bold]),
                        maxWidth: rect.width
                    )
                    rowY += 1

                    // Weekday header
                    if rowY < rect.maxY {
                        buffer.writeString(
                            x: rect.minX,
                            y: rowY,
                            "Su Mo Tu We Th Fr Sa",
                            style: CellStyle(fg: theme.muted, bg: context.environment.backgroundColor, modifiers: [.bold]),
                            maxWidth: rect.width
                        )
                        rowY += 1
                    }

                    // First day of month and total days
                    let firstOfMonth = cal.date(from: DateComponents(year: year, month: month, day: 1)) ?? selectedDate
                    let firstWeekday = (cal.component(.weekday, from: firstOfMonth) - 1) // 0 = Sun
                    let daysInMonth = cal.range(of: .day, in: .month, for: firstOfMonth)?.count ?? 30

                    var day = 1
                    for week in 0..<6 {
                        let y = rowY + week
                        if y >= rect.maxY || day > daysInMonth { break }
                        for dow in 0..<7 {
                            if week == 0 && dow < firstWeekday { continue }
                            if day > daysInMonth { break }
                            let cellX = rect.minX + dow * 3
                            if cellX + 2 > rect.maxX { break }

                            let isSelected = (day == selectedDay)
                            let isToday = (isCurrentMonth && day == todayComps.day)
                            let dayStr = String(format: "%2d", day)
                            let cellStyle: CellStyle
                            if isSelected {
                                cellStyle = CellStyle(
                                    fg: isFocused ? .black : theme.selectionForeground,
                                    bg: isFocused ? theme.accent : theme.selectionBackground,
                                    modifiers: [.bold]
                                )
                            } else if isToday {
                                cellStyle = CellStyle(fg: theme.success, bg: context.environment.backgroundColor, modifiers: [.bold, .underlined])
                            } else {
                                cellStyle = CellStyle(fg: theme.primary, bg: context.environment.backgroundColor)
                            }
                            buffer.writeString(x: cellX, y: y, dayStr, style: cellStyle, maxWidth: 2)

                            if isEnabled {
                                let capturedDay = day
                                let hit = Rect(x: cellX, y: y, width: 2, height: 1)
                                interactions.registerMouseTarget(rect: hit, zIndex: 5) { mouse in
                                    if case .down(.left) = mouse.kind {
                                        store.activeFocusID = targetFocusID
                                        if let nextDate = cal.date(from: DateComponents(year: year, month: month, day: capturedDay)) {
                                            binding.wrappedValue = nextDate
                                            store.markDirty()
                                        }
                                        return true
                                    }
                                    return false
                                }
                            }
                            day += 1
                        }
                    }

                    guard isEnabled else { return }

                    interactions.registerFocusedKeyHandler(for: targetFocusID) { key in
                        let addDays: (Int) -> Void = { delta in
                            if let next = cal.date(byAdding: .day, value: delta, to: selectedDate) {
                                binding.wrappedValue = next
                                store.markDirty()
                            }
                        }
                        let addMonths: (Int) -> Void = { delta in
                            if let next = cal.date(byAdding: .month, value: delta, to: selectedDate) {
                                binding.wrappedValue = next
                                store.markDirty()
                            }
                        }
                        switch key.key {
                        case .left:  addDays(-1); return true
                        case .right: addDays(1); return true
                        case .up:    addDays(-7); return true
                        case .down:  addDays(7); return true
                        case .pageUp,
                             .char("[") where key.modifiers.isEmpty:
                            addMonths(-1); return true
                        case .pageDown,
                             .char("]") where key.modifiers.isEmpty:
                            addMonths(1); return true
                        default:
                            return false
                        }
                    }
                }
            )
        ]
    }
}

// MARK: - 3. DiffView (Unified & Side-by-Side Colored Diff Viewer)

/// Display layout for `DiffView`.
public enum DiffViewMode: Equatable, Hashable, Sendable {
    case unified
    case sideBySide
}

/// A single line entry produced by `DiffView.computeDiff(old:new:)`.
public struct DiffLine: Equatable, Hashable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable {
        case context
        case added
        case removed
    }
    public let kind: Kind
    public let oldLineNumber: Int?
    public let newLineNumber: Int?
    public let text: String

    public init(kind: Kind, oldLineNumber: Int?, newLineNumber: Int?, text: String) {
        self.kind = kind
        self.oldLineNumber = oldLineNumber
        self.newLineNumber = newLineNumber
        self.text = text
    }
}

internal struct DiffViewState {
    var scrollOffset: Int = 0
}

/// Colored terminal diff viewer supporting `.unified` and `.sideBySide` modes with LCS line diffing,
/// `+`/`-` highlights, line numbers, keyboard/mouse scrolling, and an aligned `┃`/`│` scrollbar.
public struct DiffView: View, _PrimitiveView {
    public typealias Body = Never
    public let oldText: String
    public let newText: String
    public let mode: DiffViewMode
    public let language: SyntaxLanguage?
    public let focusID: AnyHashable?

    public init(
        old oldText: String,
        new newText: String,
        mode: DiffViewMode = .unified,
        language: SyntaxLanguage? = nil,
        id: AnyHashable? = nil
    ) {
        self.oldText = oldText
        self.newText = newText
        self.mode = mode
        self.language = language
        self.focusID = id
    }

    /// Computes word-level intra-line diff highlight spans for a paired `(removed, added)` line.
    public static func computeIntraLineSpans(
        old: String,
        new: String,
        baseRemoved: CellStyle,
        emphRemoved: CellStyle,
        baseAdded: CellStyle,
        emphAdded: CellStyle
    ) -> (oldSpans: [StyledSpan], newSpans: [StyledSpan]) {
        func tokenize(_ s: String) -> [String] {
            var tokens: [String] = []
            var cur = ""
            var curIsWord: Bool? = nil
            for ch in s {
                let isW = ch.isLetter || ch.isNumber || ch == "_"
                if let prev = curIsWord, prev != isW {
                    tokens.append(cur)
                    cur = String(ch)
                    curIsWord = isW
                } else {
                    cur.append(ch)
                    curIsWord = isW
                }
            }
            if !cur.isEmpty { tokens.append(cur) }
            return tokens
        }

        let a = tokenize(old)
        let b = tokenize(new)
        let m = a.count, n = b.count
        if m == 0 || n == 0 || m * n > 10_000 {
            return ([StyledSpan(old, style: emphRemoved)], [StyledSpan(new, style: emphAdded)])
        }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        for i in stride(from: m - 1, through: 0, by: -1) {
            for j in stride(from: n - 1, through: 0, by: -1) {
                dp[i][j] = (a[i] == b[j]) ? (dp[i + 1][j + 1] + 1) : max(dp[i + 1][j], dp[i][j + 1])
            }
        }

        var oldSpans: [StyledSpan] = []
        var newSpans: [StyledSpan] = []
        func push(_ text: String, style: CellStyle, into arr: inout [StyledSpan]) {
            if let last = arr.last, last.style == style {
                arr[arr.count - 1].text.append(text)
            } else {
                arr.append(StyledSpan(text, style: style))
            }
        }

        var i = 0, j = 0
        while i < m && j < n {
            if a[i] == b[j] {
                push(a[i], style: baseRemoved, into: &oldSpans)
                push(b[j], style: baseAdded, into: &newSpans)
                i += 1; j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                push(a[i], style: emphRemoved, into: &oldSpans)
                i += 1
            } else {
                push(b[j], style: emphAdded, into: &newSpans)
                j += 1
            }
        }
        while i < m { push(a[i], style: emphRemoved, into: &oldSpans); i += 1 }
        while j < n { push(b[j], style: emphAdded, into: &newSpans); j += 1 }
        return (oldSpans, newSpans)
    }

    /// Computes a line-level Longest Common Subsequence (LCS) diff between `old` and `new`.
    public static func computeDiff(old: String, new: String) -> [DiffLine] {
        let a = old.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let b = new.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let m = a.count
        let n = b.count

        // Guard DP table size for very large inputs
        if m * n > 250_000 {
            var fallback: [DiffLine] = []
            for (i, line) in a.enumerated() {
                fallback.append(DiffLine(kind: .removed, oldLineNumber: i + 1, newLineNumber: nil, text: line))
            }
            for (j, line) in b.enumerated() {
                fallback.append(DiffLine(kind: .added, oldLineNumber: nil, newLineNumber: j + 1, text: line))
            }
            return fallback
        }

        var dp = Array(repeating: Array(repeating: 0, count: n + 1), count: m + 1)
        if m > 0 && n > 0 {
            for i in stride(from: m - 1, through: 0, by: -1) {
                for j in stride(from: n - 1, through: 0, by: -1) {
                    if a[i] == b[j] {
                        dp[i][j] = dp[i + 1][j + 1] + 1
                    } else {
                        dp[i][j] = max(dp[i + 1][j], dp[i][j + 1])
                    }
                }
            }
        }

        var result: [DiffLine] = []
        var i = 0
        var j = 0
        while i < m && j < n {
            if a[i] == b[j] {
                result.append(DiffLine(kind: .context, oldLineNumber: i + 1, newLineNumber: j + 1, text: a[i]))
                i += 1
                j += 1
            } else if dp[i + 1][j] >= dp[i][j + 1] {
                result.append(DiffLine(kind: .removed, oldLineNumber: i + 1, newLineNumber: nil, text: a[i]))
                i += 1
            } else {
                result.append(DiffLine(kind: .added, oldLineNumber: nil, newLineNumber: j + 1, text: b[j]))
                j += 1
            }
        }
        while i < m {
            result.append(DiffLine(kind: .removed, oldLineNumber: i + 1, newLineNumber: nil, text: a[i]))
            i += 1
        }
        while j < n {
            result.append(DiffLine(kind: .added, oldLineNumber: nil, newLineNumber: j + 1, text: b[j]))
            j += 1
        }
        return result
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let diffPath = context.appending("DiffView").path
        let targetFocusID = focusID ?? AnyHashable(diffPath)
        let store = context.store
        store.registerFocusable(targetFocusID)

        let diffLines = Self.computeDiff(old: oldText, new: newText)
        let viewMode = mode
        let theme = context.environment.theme

        // Pair removed/added runs for side-by-side layout
        let sideRows: [(left: DiffLine?, right: DiffLine?)] = {
            guard viewMode == .sideBySide else { return [] }
            var pairs: [(DiffLine?, DiffLine?)] = []
            var idx = 0
            while idx < diffLines.count {
                let cur = diffLines[idx]
                if cur.kind == .context {
                    pairs.append((cur, cur))
                    idx += 1
                } else {
                    var removed: [DiffLine] = []
                    var added: [DiffLine] = []
                    while idx < diffLines.count && diffLines[idx].kind == .removed {
                        removed.append(diffLines[idx]); idx += 1
                    }
                    while idx < diffLines.count && diffLines[idx].kind == .added {
                        added.append(diffLines[idx]); idx += 1
                    }
                    let count = max(removed.count, added.count)
                    for k in 0..<count {
                        pairs.append((k < removed.count ? removed[k] : nil, k < added.count ? added[k] : nil))
                    }
                }
            }
            return pairs
        }()

        let totalRows = (viewMode == .sideBySide) ? sideRows.count : diffLines.count

        return [
            RenderNode(
                id: diffPath,
                flexibleAxes: [.horizontal, .vertical],
                measure: { proposal in
                    Size(
                        width: proposal.width ?? 64,
                        height: proposal.height ?? max(1, min(20, totalRows))
                    )
                },
                render: { rect, buffer, interactions in
                    guard !rect.isEmpty else { return }
                    store.registerFocusableRect(rect, for: targetFocusID)

                    var state = store.widgetState(forPath: diffPath, default: DiffViewState())
                    let visibleH = max(1, rect.height)
                    let maxScroll = max(0, totalRows - visibleH)
                    state.scrollOffset = max(0, min(maxScroll, state.scrollOffset))
                    store.setWidgetState(state, forPath: diffPath, markDirty: false)

                    let needsScroll = totalRows > visibleH && rect.width > 2
                    let contentW = needsScroll ? (rect.width - 1) : rect.width
                    let addedBg = Color.rgb(22, 54, 34)
                    let addedEmphBg = Color.rgb(38, 96, 56)
                    let removedBg = Color.rgb(64, 24, 30)
                    let removedEmphBg = Color.rgb(112, 38, 46)
                    let syntaxLang = language

                    for visRow in 0..<visibleH {
                        let idx = state.scrollOffset + visRow
                        guard idx < totalRows else { break }
                        let rowY = rect.minY + visRow

                        if viewMode == .unified {
                            let line = diffLines[idx]
                            let oldStr = line.oldLineNumber.map { String(format: "%3d", $0) } ?? "   "
                            let newStr = line.newLineNumber.map { String(format: "%3d", $0) } ?? "   "
                            let (prefix, fg, bg): (String, Color, Color) = {
                                switch line.kind {
                                case .added:   return ("+", theme.success, addedBg)
                                case .removed: return ("-", theme.error, removedBg)
                                case .context: return (" ", theme.primary, context.environment.backgroundColor)
                                }
                            }()
                            let rowRect = Rect(x: rect.minX, y: rowY, width: contentW, height: 1)
                            if bg != .default {
                                buffer.fill(rowRect, symbol: " ", style: CellStyle(fg: fg, bg: bg))
                            }
                            let gutter = "\(oldStr) \(newStr) \(prefix) "
                            var spans: [StyledSpan] = [StyledSpan(gutter, style: CellStyle(fg: fg, bg: bg))]
                            if let syntaxLang, syntaxLang != .plain {
                                spans.append(contentsOf: SyntaxHighlighter.highlight(line: line.text, language: syntaxLang, theme: theme, background: bg))
                            } else {
                                spans.append(StyledSpan(line.text, style: CellStyle(fg: fg, bg: bg)))
                            }
                            buffer.writeSpans(x: rect.minX, y: rowY, spans, baseStyle: CellStyle(fg: fg, bg: bg), maxWidth: contentW)
                        } else {
                            let pair = sideRows[idx]
                            let halfW = max(4, (contentW - 1) / 2)
                            let rightX = rect.minX + halfW + 1
                            let rightW = max(1, contentW - halfW - 1)

                            // Compute intra-line word diff spans when both sides are modified
                            let intraSpans: (oldSpans: [StyledSpan], newSpans: [StyledSpan])? = {
                                if let l = pair.left, let r = pair.right, l.kind == .removed, r.kind == .added {
                                    return Self.computeIntraLineSpans(
                                        old: l.text,
                                        new: r.text,
                                        baseRemoved: CellStyle(fg: theme.error, bg: removedBg),
                                        emphRemoved: CellStyle(fg: .brightWhite, bg: removedEmphBg, modifiers: [.bold]),
                                        baseAdded: CellStyle(fg: theme.success, bg: addedBg),
                                        emphAdded: CellStyle(fg: .brightWhite, bg: addedEmphBg, modifiers: [.bold])
                                    )
                                }
                                return nil
                            }()

                            if let l = pair.left {
                                let bg: Color = (l.kind == .removed) ? removedBg : context.environment.backgroundColor
                                let fg: Color = (l.kind == .removed) ? theme.error : theme.primary
                                let num = l.oldLineNumber.map { String(format: "%3d", $0) } ?? "   "
                                let prefix = (l.kind == .removed) ? "-" : " "
                                if bg != .default {
                                    buffer.fill(Rect(x: rect.minX, y: rowY, width: halfW, height: 1), symbol: " ", style: CellStyle(fg: fg, bg: bg))
                                }
                                var spans: [StyledSpan] = [StyledSpan("\(num) \(prefix) ", style: CellStyle(fg: fg, bg: bg))]
                                if let intra = intraSpans {
                                    spans.append(contentsOf: intra.oldSpans)
                                } else if let syntaxLang, syntaxLang != .plain {
                                    spans.append(contentsOf: SyntaxHighlighter.highlight(line: l.text, language: syntaxLang, theme: theme, background: bg))
                                } else {
                                    spans.append(StyledSpan(l.text, style: CellStyle(fg: fg, bg: bg)))
                                }
                                buffer.writeSpans(x: rect.minX, y: rowY, spans, baseStyle: CellStyle(fg: fg, bg: bg), maxWidth: halfW)
                            }

                            buffer.setCell(x: rect.minX + halfW, y: rowY, symbol: "│", style: CellStyle(fg: theme.border))

                            if let r = pair.right {
                                let bg: Color = (r.kind == .added) ? addedBg : context.environment.backgroundColor
                                let fg: Color = (r.kind == .added) ? theme.success : theme.primary
                                let num = r.newLineNumber.map { String(format: "%3d", $0) } ?? "   "
                                let prefix = (r.kind == .added) ? "+" : " "
                                if bg != .default {
                                    buffer.fill(Rect(x: rightX, y: rowY, width: rightW, height: 1), symbol: " ", style: CellStyle(fg: fg, bg: bg))
                                }
                                var spans: [StyledSpan] = [StyledSpan("\(num) \(prefix) ", style: CellStyle(fg: fg, bg: bg))]
                                if let intra = intraSpans {
                                    spans.append(contentsOf: intra.newSpans)
                                } else if let syntaxLang, syntaxLang != .plain {
                                    spans.append(contentsOf: SyntaxHighlighter.highlight(line: r.text, language: syntaxLang, theme: theme, background: bg))
                                } else {
                                    spans.append(StyledSpan(r.text, style: CellStyle(fg: fg, bg: bg)))
                                }
                                buffer.writeSpans(x: rightX, y: rowY, spans, baseStyle: CellStyle(fg: fg, bg: bg), maxWidth: rightW)
                            }
                        }
                    }

                    if needsScroll {
                        buffer.drawVerticalScrollbar(
                            x: rect.maxX - 1,
                            y: rect.minY,
                            height: rect.height,
                            contentLength: totalRows,
                            viewportLength: visibleH,
                            offset: state.scrollOffset,
                            style: .line,
                            thumbStyle: CellStyle(fg: theme.accent),
                            trackStyle: CellStyle(fg: theme.muted)
                        )
                    }

                    interactions.registerFocusedKeyHandler(for: targetFocusID) { key in
                        switch key.key {
                        case .up,
                             .char("k") where key.modifiers.isEmpty:
                            state.scrollOffset = max(0, state.scrollOffset - 1)
                            store.setWidgetState(state, forPath: diffPath, markDirty: true)
                            return true
                        case .down,
                             .char("j") where key.modifiers.isEmpty:
                            state.scrollOffset = min(maxScroll, state.scrollOffset + 1)
                            store.setWidgetState(state, forPath: diffPath, markDirty: true)
                            return true
                        case .pageUp:
                            state.scrollOffset = max(0, state.scrollOffset - visibleH)
                            store.setWidgetState(state, forPath: diffPath, markDirty: true)
                            return true
                        case .pageDown:
                            state.scrollOffset = min(maxScroll, state.scrollOffset + visibleH)
                            store.setWidgetState(state, forPath: diffPath, markDirty: true)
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
