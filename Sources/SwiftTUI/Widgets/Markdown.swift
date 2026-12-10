import Foundation

// MARK: - Rich Text & Markdown View (Zero-Dependency Terminal Markdown Renderer)

/// Renders Markdown-formatted text (headings, inline bold/italic/code, bulleted/numbered/task lists, blockquotes, horizontal rules, and fenced code blocks) into styled terminal lines.
public struct Markdown: View, _PrimitiveView {
    public typealias Body = Never
    public let content: String

    public init(_ content: String) {
        self.content = content
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let baseBg = context.environment.backgroundColor
        let parsedBlocks = Self.parseBlocks(content)

        return [
            RenderNode(
                id: "\(context.path).Markdown",
                flexibleAxes: [.horizontal],
                measure: { proposal in
                    let w = proposal.width ?? 72
                    let lines = Self.layoutLines(blocks: parsedBlocks, width: w, baseBg: baseBg)
                    return Size(width: w, height: max(1, lines.count))
                },
                render: { rect, buffer, _ in
                    guard !rect.isEmpty else { return }
                    let lines = Self.layoutLines(blocks: parsedBlocks, width: rect.width, baseBg: baseBg)
                    for (idx, line) in lines.enumerated() {
                        let rowY = rect.minY + idx
                        if rowY >= rect.maxY { break }
                        buffer.writeSpans(x: rect.minX, y: rowY, line.spans, baseStyle: CellStyle(fg: .white, bg: baseBg), maxWidth: rect.width)
                    }
                }
            )
        ]
    }

    // MARK: - Block & Inline Markdown Parser

    private enum MarkdownBlock {
        case heading(level: Int, text: String)
        case codeBlock(language: String, lines: [String])
        case table(headers: [String], rows: [[String]])
        case blockquote(text: String)
        case listItem(prefix: String, prefixColor: Color, text: String)
        case horizontalRule
        case paragraph(text: String)
        case blank
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") { trimmed.removeFirst() }
        if trimmed.hasSuffix("|") { trimmed.removeLast() }
        return trimmed.split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isTableSeparatorLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|"), trimmed.contains("-") else { return false }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else { return false }
        return cells.allSatisfy { cell in
            let stripped = cell.replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "").trimmingCharacters(in: .whitespaces)
            return stripped.isEmpty && cell.contains("-")
        }
    }

    private static func parseBlocks(_ raw: String) -> [MarkdownBlock] {
        let rawLines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [MarkdownBlock] = []
        var i = 0

        while i < rawLines.count {
            let line = rawLines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Fenced code block: ```lang ... ```
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                var codeLines: [String] = []
                i += 1
                while i < rawLines.count {
                    if rawLines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                        i += 1
                        break
                    }
                    codeLines.append(rawLines[i])
                    i += 1
                }
                blocks.append(.codeBlock(language: lang, lines: codeLines))
                continue
            }

            if trimmed.isEmpty {
                blocks.append(.blank)
                i += 1
                continue
            }

            // Horizontal rule: --- or ***
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                blocks.append(.horizontalRule)
                i += 1
                continue
            }

            // Headings: #, ##, ###
            if trimmed.hasPrefix("### ") {
                blocks.append(.heading(level: 3, text: String(trimmed.dropFirst(4))))
                i += 1
                continue
            }
            if trimmed.hasPrefix("## ") {
                blocks.append(.heading(level: 2, text: String(trimmed.dropFirst(3))))
                i += 1
                continue
            }
            if trimmed.hasPrefix("# ") {
                blocks.append(.heading(level: 1, text: String(trimmed.dropFirst(2))))
                i += 1
                continue
            }

            // Blockquote: > text
            if trimmed.hasPrefix("> ") || trimmed == ">" {
                let qText = trimmed.count > 2 ? String(trimmed.dropFirst(2)) : ""
                blocks.append(.blockquote(text: qText))
                i += 1
                continue
            }

            // Task list item: - [x] or - [ ]
            if trimmed.hasPrefix("- [x] ") || trimmed.hasPrefix("- [X] ") {
                blocks.append(.listItem(prefix: " [✓] ", prefixColor: .brightGreen, text: String(trimmed.dropFirst(6))))
                i += 1
                continue
            }
            if trimmed.hasPrefix("- [ ] ") {
                blocks.append(.listItem(prefix: " [ ] ", prefixColor: .brightBlack, text: String(trimmed.dropFirst(6))))
                i += 1
                continue
            }

            // Bullet list: - or *
            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                blocks.append(.listItem(prefix: " • ", prefixColor: .brightCyan, text: String(trimmed.dropFirst(2))))
                i += 1
                continue
            }

            // Numbered list: 1. 2. etc.
            if let dotIdx = trimmed.firstIndex(of: "."),
               dotIdx != trimmed.startIndex,
               let num = Int(trimmed[..<dotIdx]),
               trimmed.index(after: dotIdx) < trimmed.endIndex,
               trimmed[trimmed.index(after: dotIdx)] == " " {
                let rest = String(trimmed[trimmed.index(dotIdx, offsetBy: 2)...])
                blocks.append(.listItem(prefix: " \(num). ", prefixColor: .brightYellow, text: rest))
                i += 1
                continue
            }

            // GFM Table: | Header 1 | Header 2 | followed by | --- | --- |
            if trimmed.contains("|"), i + 1 < rawLines.count, isTableSeparatorLine(rawLines[i + 1]) {
                let headers = splitTableRow(trimmed)
                i += 2
                var tableRows: [[String]] = []
                while i < rawLines.count {
                    let rowLine = rawLines[i].trimmingCharacters(in: .whitespaces)
                    if rowLine.isEmpty || !rowLine.contains("|") { break }
                    tableRows.append(splitTableRow(rowLine))
                    i += 1
                }
                blocks.append(.table(headers: headers, rows: tableRows))
                continue
            }

            blocks.append(.paragraph(text: line))
            i += 1
        }

        return blocks
    }

    private static func layoutLines(blocks: [MarkdownBlock], width: Int, baseBg: Color) -> [StyledLine] {
        var out: [StyledLine] = []
        let safeW = max(8, width)

        for block in blocks {
            switch block {
            case .blank:
                out.append(StyledLine(""))

            case .horizontalRule:
                let rule = String(repeating: "─", count: safeW)
                out.append(StyledLine([StyledSpan(rule, style: CellStyle(fg: .brightBlack, bg: baseBg))]))

            case .heading(let level, let text):
                let color: Color = (level == 1) ? .brightCyan : ((level == 2) ? .brightYellow : .brightGreen)
                let prefix = (level == 1) ? "◆ " : ((level == 2) ? "▸ " : "▪ ")
                let hStyle = CellStyle(fg: color, bg: baseBg, modifiers: level == 1 ? [.bold, .underlined] : [.bold])
                out.append(StyledLine([StyledSpan(prefix + text, style: hStyle)]))

            case .blockquote(let text):
                let prefixSpan = StyledSpan(" ┃ ", style: CellStyle(fg: .brightMagenta, bg: baseBg, modifiers: [.bold]))
                let bodySpans = parseInlineSpans(text, baseStyle: CellStyle(fg: .brightWhite, bg: baseBg, modifiers: [.italic]))
                out.append(contentsOf: wrapSpans(bodySpans, maxWidth: safeW, firstLinePrefix: [prefixSpan], continuationPrefix: [prefixSpan]))

            case .listItem(let prefix, let prefixColor, let text):
                let prefixSpan = StyledSpan(prefix, style: CellStyle(fg: prefixColor, bg: baseBg, modifiers: [.bold]))
                let indentWidth = UnicodeWidth.width(of: prefix)
                let contSpan = StyledSpan(String(repeating: " ", count: indentWidth), style: CellStyle(fg: .white, bg: baseBg))
                let bodySpans = parseInlineSpans(text, baseStyle: CellStyle(fg: .white, bg: baseBg))
                out.append(contentsOf: wrapSpans(bodySpans, maxWidth: safeW, firstLinePrefix: [prefixSpan], continuationPrefix: [contSpan]))

            case .codeBlock(let lang, let codeLines):
                let codeBg = Color.rgb(26, 30, 46)
                let syntaxLang = SyntaxLanguage(alias: lang)
                let borderW = min(safeW, max(24, (codeLines.map { UnicodeWidth.width(of: $0) }.max() ?? 16) + 6))
                let innerW = max(1, borderW - 2)
                let titleStr = lang.isEmpty ? " code " : " \(lang) "
                let topDashCount = max(1, borderW - 3 - UnicodeWidth.width(of: titleStr))
                let topBorder = "╭─" + titleStr + String(repeating: "─", count: topDashCount) + "╮"
                out.append(StyledLine([StyledSpan(topBorder, style: CellStyle(fg: .brightBlue, bg: baseBg, modifiers: [.bold]))]))

                for cLine in codeLines {
                    let highlighted = SyntaxHighlighter.highlight(line: " " + cLine, language: syntaxLang, theme: .dark, background: codeBg)
                    // Fit/pad highlighted spans to exact innerW
                    var rowSpans: [StyledSpan] = [StyledSpan("│", style: CellStyle(fg: .brightBlue, bg: baseBg))]
                    var usedW = 0
                    for sp in highlighted {
                        if usedW >= innerW { break }
                        let avail = innerW - usedW
                        let spW = sp.displayWidth
                        if spW <= avail {
                            rowSpans.append(sp)
                            usedW += spW
                        } else {
                            let clipped = UnicodeWidth.truncate(sp.text, maxWidth: avail)
                            rowSpans.append(StyledSpan(clipped, style: sp.style))
                            usedW += UnicodeWidth.width(of: clipped)
                            break
                        }
                    }
                    if usedW < innerW {
                        rowSpans.append(StyledSpan(String(repeating: " ", count: innerW - usedW), style: CellStyle(fg: .white, bg: codeBg)))
                    }
                    rowSpans.append(StyledSpan("│", style: CellStyle(fg: .brightBlue, bg: baseBg)))
                    out.append(StyledLine(rowSpans))
                }

                let bottomBorder = "╰" + String(repeating: "─", count: innerW) + "╯"
                out.append(StyledLine([StyledSpan(bottomBorder, style: CellStyle(fg: .brightBlue, bg: baseBg))]))

            case .table(let headers, let rows):
                let colCount = max(headers.count, rows.map(\.count).max() ?? 0)
                guard colCount > 0 else { continue }
                var colWidths = Array(repeating: 3, count: colCount)
                for c in 0..<colCount {
                    if c < headers.count {
                        colWidths[c] = max(colWidths[c], UnicodeWidth.width(of: headers[c]))
                    }
                    for r in rows where c < r.count {
                        colWidths[c] = max(colWidths[c], UnicodeWidth.width(of: r[c]))
                    }
                }
                // Cap column widths proportionally if table exceeds available width
                let borderOverhead = colCount * 3 + 1
                let maxContentW = max(colCount * 3, safeW - borderOverhead)
                let totalContentW = colWidths.reduce(0, +)
                if totalContentW > maxContentW {
                    for c in 0..<colCount {
                        colWidths[c] = max(3, (colWidths[c] * maxContentW) / max(1, totalContentW))
                    }
                }

                let borderStyle = CellStyle(fg: .brightBlack, bg: baseBg)
                let topLine = "╭" + colWidths.map { String(repeating: "─", count: $0 + 2) }.joined(separator: "┬") + "╮"
                let midLine = "├" + colWidths.map { String(repeating: "─", count: $0 + 2) }.joined(separator: "┼") + "┤"
                let botLine = "╰" + colWidths.map { String(repeating: "─", count: $0 + 2) }.joined(separator: "┴") + "╯"

                out.append(StyledLine([StyledSpan(topLine, style: borderStyle)]))
                var headerSpans: [StyledSpan] = [StyledSpan("│", style: borderStyle)]
                for c in 0..<colCount {
                    let text = c < headers.count ? headers[c] : ""
                    let fitted = " " + UnicodeWidth.fit(text, width: colWidths[c]) + " "
                    headerSpans.append(StyledSpan(fitted, style: CellStyle(fg: .brightCyan, bg: baseBg, modifiers: [.bold])))
                    headerSpans.append(StyledSpan("│", style: borderStyle))
                }
                out.append(StyledLine(headerSpans))
                out.append(StyledLine([StyledSpan(midLine, style: borderStyle)]))

                for r in rows {
                    var rowSpans: [StyledSpan] = [StyledSpan("│", style: borderStyle)]
                    for c in 0..<colCount {
                        let text = c < r.count ? r[c] : ""
                        let fitted = " " + UnicodeWidth.fit(text, width: colWidths[c]) + " "
                        rowSpans.append(StyledSpan(fitted, style: CellStyle(fg: .white, bg: baseBg)))
                        rowSpans.append(StyledSpan("│", style: borderStyle))
                    }
                    out.append(StyledLine(rowSpans))
                }
                out.append(StyledLine([StyledSpan(botLine, style: borderStyle)]))

            case .paragraph(let text):
                let bodySpans = parseInlineSpans(text, baseStyle: CellStyle(fg: .white, bg: baseBg))
                out.append(contentsOf: wrapSpans(bodySpans, maxWidth: safeW))
            }
        }

        return out
    }

    /// Word-wraps an array of styled spans to `maxWidth` display columns while preserving inline styles.
    public static func wrapSpans(
        _ spans: [StyledSpan],
        maxWidth: Int,
        firstLinePrefix: [StyledSpan] = [],
        continuationPrefix: [StyledSpan] = []
    ) -> [StyledLine] {
        let limit = max(4, maxWidth)
        let firstPrefixW = firstLinePrefix.reduce(0) { $0 + $1.displayWidth }
        let contPrefixW = continuationPrefix.reduce(0) { $0 + $1.displayWidth }

        // Tokenize spans into word/whitespace atoms so styles stay intact across wraps
        var tokens: [(text: String, style: CellStyle, isSpace: Bool)] = []
        for span in spans {
            var current = ""
            var currentIsSpace: Bool? = nil
            for ch in span.text {
                let isSp = (ch == " " || ch == "\t")
                if let prev = currentIsSpace, prev != isSp {
                    tokens.append((current, span.style, prev))
                    current = String(ch)
                    currentIsSpace = isSp
                } else {
                    current.append(ch)
                    currentIsSpace = isSp
                }
            }
            if !current.isEmpty, let isSp = currentIsSpace {
                tokens.append((current, span.style, isSp))
            }
        }

        var lines: [StyledLine] = []
        var curSpans: [StyledSpan] = firstLinePrefix
        var curWidth = firstPrefixW
        var isFirstLine = true

        func startNextLine() {
            lines.append(StyledLine(curSpans))
            isFirstLine = false
            curSpans = continuationPrefix
            curWidth = contPrefixW
        }

        func appendSpan(_ text: String, style: CellStyle) {
            if let last = curSpans.last, last.style == style {
                curSpans[curSpans.count - 1].text.append(text)
            } else {
                curSpans.append(StyledSpan(text, style: style))
            }
        }

        for token in tokens {
            let tokW = UnicodeWidth.width(of: token.text)
            let prefixW = isFirstLine ? firstPrefixW : contPrefixW
            if curWidth + tokW <= limit {
                appendSpan(token.text, style: token.style)
                curWidth += tokW
            } else if token.isSpace {
                // Drop trailing whitespace at line wrap boundary
                if curWidth > prefixW {
                    startNextLine()
                }
            } else {
                // Word doesn't fit on current line
                if curWidth > prefixW {
                    startNextLine()
                }
                let avail = max(1, limit - curWidth)
                if tokW <= avail {
                    appendSpan(token.text, style: token.style)
                    curWidth += tokW
                } else {
                    // Hard-wrap an overlong single word/URL character by character
                    for ch in token.text {
                        let chStr = String(ch)
                        let chW = UnicodeWidth.width(of: chStr)
                        if curWidth + chW > limit && curWidth > (isFirstLine ? firstPrefixW : contPrefixW) {
                            startNextLine()
                        }
                        appendSpan(chStr, style: token.style)
                        curWidth += chW
                    }
                }
            }
        }

        if !curSpans.isEmpty || lines.isEmpty {
            lines.append(StyledLine(curSpans))
        }
        return lines
    }

    /// Parses inline Markdown spans (`**bold**`, `*italic*`, and `` `inline code` ``).
    public static func parseInlineSpans(_ text: String, baseStyle: CellStyle = .default) -> [StyledSpan] {
        var spans: [StyledSpan] = []
        let chars = Array(text)
        let n = chars.count
        var i = 0
        var currentPlain = ""

        func flushPlain() {
            if !currentPlain.isEmpty {
                spans.append(StyledSpan(currentPlain, style: baseStyle))
                currentPlain = ""
            }
        }

        while i < n {
            // Markdown Link: [label](url) -> clickable OSC-8 hyperlink span
            if chars[i] == "[" {
                if let closeBracket = chars[(i + 1)..<n].firstIndex(of: "]"),
                   closeBracket + 1 < n,
                   chars[closeBracket + 1] == "(",
                   let closeParen = chars[(closeBracket + 2)..<n].firstIndex(of: ")") {
                    flushPlain()
                    let label = String(chars[(i + 1)..<closeBracket])
                    let rawURL = String(chars[(closeBracket + 2)..<closeParen])
                    let cleanURL = Cell.sanitizeURL(rawURL)
                    var linkStyle = baseStyle
                    linkStyle.fg = .brightCyan
                    linkStyle.modifiers.insert(.underlined)
                    linkStyle.hyperlink = cleanURL
                    spans.append(StyledSpan(label, style: linkStyle))
                    i = closeParen + 1
                    continue
                }
            }

            // Inline code: `...`
            if chars[i] == "`" {
                if let endIdx = chars[(i + 1)..<n].firstIndex(of: "`") {
                    flushPlain()
                    let codeText = String(chars[(i + 1)..<endIdx])
                    let codeStyle = CellStyle(
                        fg: .brightYellow,
                        bg: .rgb(36, 40, 58),
                        modifiers: [.bold]
                    )
                    spans.append(StyledSpan(" \(codeText) ", style: codeStyle))
                    i = endIdx + 1
                    continue
                }
            }

            // Bold: **...**
            if i + 1 < n && chars[i] == "*" && chars[i + 1] == "*" {
                var closeIdx: Int? = nil
                var scan = i + 2
                while scan + 1 < n {
                    if chars[scan] == "*" && chars[scan + 1] == "*" {
                        closeIdx = scan
                        break
                    }
                    scan += 1
                }
                if let end = closeIdx {
                    flushPlain()
                    let boldText = String(chars[(i + 2)..<end])
                    var bStyle = baseStyle.bold()
                    bStyle.fg = .brightWhite
                    spans.append(StyledSpan(boldText, style: bStyle))
                    i = end + 2
                    continue
                }
            }

            // Italic: *...*
            if chars[i] == "*" {
                if let endIdx = chars[(i + 1)..<n].firstIndex(of: "*") {
                    flushPlain()
                    let italicText = String(chars[(i + 1)..<endIdx])
                    spans.append(StyledSpan(italicText, style: baseStyle.italic()))
                    i = endIdx + 1
                    continue
                }
            }

            currentPlain.append(chars[i])
            i += 1
        }

        flushPlain()
        return spans.isEmpty ? [StyledSpan("", style: baseStyle)] : spans
    }
}
