import Foundation

// MARK: - 1. StreamingMarkdown (AI Token-Stream Markdown with Smart Auto-Follow)

internal struct StreamingMarkdownState {
    var scrollOffset: Int = 0
    var autoFollow: Bool = true
}

/// Renders incrementally streaming Markdown (e.g. LLM responses) inside a scrollable viewport
/// with smart auto-follow: sticks to the bottom as new tokens arrive, pauses automatically when the user
/// scrolls up to inspect earlier text, and resumes when scrolling back to the bottom.
public struct StreamingMarkdown: View, _PrimitiveView {
    public typealias Body = Never
    public let content: String
    public let isStreaming: Bool
    public let focusID: AnyHashable?

    public init(_ content: String, isStreaming: Bool = false, id: AnyHashable? = nil) {
        self.content = content
        self.isStreaming = isStreaming
        self.focusID = id
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let smPath = context.appending("StreamingMarkdown").path
        let targetFocusID = focusID ?? AnyHashable(smPath)
        let store = context.store
        store.registerFocusable(targetFocusID)

        let rawContent = isStreaming ? (content + "▍") : content
        let baseBg = context.environment.backgroundColor
        let theme = context.environment.theme
        let markdownNode = Markdown(rawContent)._buildNodes(context: context.appending("MD"))[0]

        return [
            RenderNode(
                id: smPath,
                flexibleAxes: [.horizontal, .vertical],
                measure: { proposal in
                    let w = proposal.width ?? 72
                    let measured = markdownNode.sizeThatFits(ProposedViewSize(width: w, height: nil))
                    return Size(width: w, height: proposal.height ?? max(3, min(20, measured.height)))
                },
                render: { rect, buffer, interactions in
                    guard !rect.isEmpty else { return }
                    store.registerFocusableRect(rect, for: targetFocusID)

                    let contentW = max(8, rect.width - 1)
                    let contentSize = markdownNode.sizeThatFits(ProposedViewSize(width: contentW, height: nil))
                    let maxOffset = max(0, contentSize.height - rect.height)

                    var state = store.widgetState(forPath: smPath, default: StreamingMarkdownState())
                    if state.autoFollow {
                        state.scrollOffset = maxOffset
                    } else {
                        state.scrollOffset = max(0, min(maxOffset, state.scrollOffset))
                    }
                    store.setWidgetState(state, forPath: smPath, markDirty: false)

                    let viewport = Rect(x: rect.minX, y: rect.minY, width: contentW, height: rect.height)
                    let virtualRect = Rect(
                        x: rect.minX,
                        y: rect.minY - state.scrollOffset,
                        width: contentW,
                        height: max(rect.height, contentSize.height)
                    )
                    buffer.withClip(viewport) { buf in
                        markdownNode.render(in: virtualRect, buffer: &buf, interactions: interactions)
                    }

                    if contentSize.height > rect.height {
                        buffer.drawVerticalScrollbar(
                            x: rect.maxX - 1,
                            y: rect.minY,
                            height: rect.height,
                            contentLength: contentSize.height,
                            viewportLength: rect.height,
                            offset: state.scrollOffset,
                            style: .line,
                            thumbStyle: CellStyle(fg: state.autoFollow ? theme.accent : theme.warning, bg: baseBg),
                            trackStyle: CellStyle(fg: theme.muted, bg: baseBg)
                        )
                    }

                    interactions.registerFocusedKeyHandler(for: targetFocusID) { key in
                        var s = store.widgetState(forPath: smPath, default: StreamingMarkdownState())
                        switch key.key {
                        case .up, .char("k"):
                            s.scrollOffset = max(0, s.scrollOffset - 1)
                            s.autoFollow = (s.scrollOffset >= maxOffset)
                        case .down, .char("j"):
                            s.scrollOffset = min(maxOffset, s.scrollOffset + 1)
                            s.autoFollow = (s.scrollOffset >= maxOffset)
                        case .pageUp:
                            s.scrollOffset = max(0, s.scrollOffset - max(1, rect.height - 1))
                            s.autoFollow = false
                        case .pageDown:
                            s.scrollOffset = min(maxOffset, s.scrollOffset + max(1, rect.height - 1))
                            s.autoFollow = (s.scrollOffset >= maxOffset)
                        case .home:
                            s.scrollOffset = 0
                            s.autoFollow = false
                        case .end:
                            s.scrollOffset = maxOffset
                            s.autoFollow = true
                        default:
                            return false
                        }
                        store.setWidgetState(s, forPath: smPath, markDirty: true)
                        return true
                    }

                    interactions.registerMouseTarget(rect: rect, zIndex: 2) { mouse in
                        var s = store.widgetState(forPath: smPath, default: StreamingMarkdownState())
                        switch mouse.kind {
                        case .scrollUp:
                            s.scrollOffset = max(0, s.scrollOffset - 2)
                            s.autoFollow = false
                            store.setWidgetState(s, forPath: smPath, markDirty: true)
                            return true
                        case .scrollDown:
                            s.scrollOffset = min(maxOffset, s.scrollOffset + 2)
                            s.autoFollow = (s.scrollOffset >= maxOffset)
                            store.setWidgetState(s, forPath: smPath, markDirty: true)
                            return true
                        case .down(.left):
                            store.activeFocusID = targetFocusID
                            store.markDirty()
                            return false
                        default:
                            return false
                        }
                    }
                }
            )
        ]
    }
}

// MARK: - 2. ToolCallCard (Collapsible AI Tool-Execution / Thinking Block)

/// Execution state for `ToolCallCard`.
public enum ToolCallStatus: Equatable, Hashable, Sendable {
    case thinking
    case running
    case succeeded
    case failed

    public var badge: String {
        switch self {
        case .thinking:  return "◐ THINKING"
        case .running:   return "⟳ RUNNING"
        case .succeeded: return "✓ DONE"
        case .failed:    return "✗ FAILED"
        }
    }

    public func color(in theme: Theme) -> Color {
        switch self {
        case .thinking:  return .brightMagenta
        case .running:   return theme.accent
        case .succeeded: return theme.success
        case .failed:    return theme.error
        }
    }
}

/// Collapsible card representing an AI agent tool call or reasoning block with status badge, duration, and expandable output.
public struct ToolCallCard<Detail: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let title: String
    public let subtitle: String?
    public let status: ToolCallStatus
    public let durationText: String?
    public let initiallyExpanded: Bool
    public let detail: Detail

    public init(
        _ title: String,
        subtitle: String? = nil,
        status: ToolCallStatus = .running,
        duration: String? = nil,
        expanded: Bool = false,
        @ViewBuilder detail: () -> Detail
    ) {
        self.title = title
        self.subtitle = subtitle
        self.status = status
        self.durationText = duration
        self.initiallyExpanded = expanded
        self.detail = detail()
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let cardPath = context.appending("ToolCallCard[\(title)]").path
        let focusID = AnyHashable(cardPath)
        let store = context.store
        store.registerFocusable(focusID)

        let isExpanded = store.widgetState(forPath: cardPath, default: initiallyExpanded)
        let detailNodes = isExpanded ? resolveView(detail, context: context.appending("Detail")) : []
        let detailContainer = VStackLayoutEngine.makeNode(id: "\(cardPath).body", alignment: .leading, spacing: 0, children: detailNodes)
        let theme = context.environment.theme
        let bg = context.environment.backgroundColor
        let st = status
        let titleText = title
        let subText = subtitle
        let durText = durationText

        return [
            RenderNode(
                id: cardPath,
                flexibleAxes: [.horizontal],
                measure: { proposal in
                    let w = proposal.width ?? 60
                    if !isExpanded {
                        return Size(width: w, height: 1)
                    }
                    let dSize = detailContainer.sizeThatFits(ProposedViewSize(width: max(4, w - 3), height: nil))
                    return Size(width: w, height: 1 + dSize.height)
                },
                render: { rect, buffer, interactions in
                    guard !rect.isEmpty else { return }
                    store.registerFocusableRect(Rect(x: rect.minX, y: rect.minY, width: rect.width, height: 1), for: focusID)
                    let isFocused = (store.activeFocusID == focusID)
                    let headerBg = isFocused ? theme.surface : bg
                    let arrow = isExpanded ? "▾ " : "▸ "
                    var spans: [StyledSpan] = [
                        StyledSpan(arrow, style: CellStyle(fg: theme.accent, bg: headerBg, modifiers: [.bold])),
                        StyledSpan(st.badge, style: CellStyle(fg: st.color(in: theme), bg: headerBg, modifiers: [.bold])),
                        StyledSpan(" \(titleText)", style: CellStyle(fg: theme.primary, bg: headerBg, modifiers: [.bold]))
                    ]
                    if let subText, !subText.isEmpty {
                        spans.append(StyledSpan("  \(subText)", style: CellStyle(fg: theme.muted, bg: headerBg)))
                    }
                    if let durText, !durText.isEmpty {
                        spans.append(StyledSpan("  (\(durText))", style: CellStyle(fg: theme.muted, bg: headerBg)))
                    }
                    buffer.fill(Rect(x: rect.minX, y: rect.minY, width: rect.width, height: 1), style: CellStyle(fg: theme.primary, bg: headerBg))
                    buffer.writeSpans(x: rect.minX, y: rect.minY, spans, baseStyle: CellStyle(fg: theme.primary, bg: headerBg), maxWidth: rect.width)

                    if isExpanded && rect.height > 1 {
                        // Draw left accent bar along expanded content
                        let barStyle = CellStyle(fg: st.color(in: theme), bg: bg)
                        for y in (rect.minY + 1)..<rect.maxY {
                            buffer.writeString(x: rect.minX, y: y, " ┃ ", style: barStyle, maxWidth: 3)
                        }
                        let bodyRect = Rect(x: rect.minX + 3, y: rect.minY + 1, width: max(0, rect.width - 3), height: rect.height - 1)
                        if !bodyRect.isEmpty {
                            detailContainer.render(in: bodyRect, buffer: &buffer, interactions: interactions)
                        }
                    }

                    let toggle: @MainActor () -> Void = {
                        let cur = store.widgetState(forPath: cardPath, default: initiallyExpanded)
                        store.setWidgetState(!cur, forPath: cardPath, markDirty: true)
                    }

                    interactions.registerFocusedKeyHandler(for: focusID) { key in
                        if key.key == .enter || key.key == .space {
                            toggle()
                            return true
                        }
                        return false
                    }

                    interactions.registerMouseTarget(rect: Rect(x: rect.minX, y: rect.minY, width: rect.width, height: 1), zIndex: 4) { mouse in
                        if case .down(.left) = mouse.kind {
                            store.activeFocusID = focusID
                            toggle()
                            return true
                        }
                        return false
                    }
                }
            )
        ]
    }
}

// MARK: - 3. ApprovalPrompt (Interactive Agent Permission Bar)

/// User decision produced by `ApprovalPrompt`.
public enum ApprovalDecision: Equatable, Hashable, Sendable {
    case allow
    case alwaysAllow
    case deny
}

/// Interactive keyboard-first (`y`/`a`/`n`, arrows, Enter) and mouse-clickable permission prompt
/// for AI coding agents and destructive CLI operations.
public struct ApprovalPrompt: View, _PrimitiveView {
    public typealias Body = Never
    public let title: String
    public let detail: String?
    public let focusID: AnyHashable?
    public let onDecision: @MainActor (ApprovalDecision) -> Void

    public init(
        _ title: String,
        detail: String? = nil,
        id: AnyHashable? = nil,
        onDecision: @escaping @MainActor (ApprovalDecision) -> Void
    ) {
        self.title = title
        self.detail = detail
        self.focusID = id
        self.onDecision = onDecision
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let promptPath = context.appending("ApprovalPrompt[\(title)]").path
        let targetFocusID = focusID ?? AnyHashable(promptPath)
        let store = context.store
        store.registerFocusable(targetFocusID)

        let theme = context.environment.theme
        let titleText = title
        let detailText = detail
        let callback = onDecision

        return [
            RenderNode(
                id: promptPath,
                flexibleAxes: [.horizontal],
                measure: { proposal in
                    let w = proposal.width ?? 64
                    return Size(width: w, height: detailText == nil ? 4 : 5)
                },
                render: { rect, buffer, interactions in
                    guard rect.width >= 16, rect.height >= 4 else { return }
                    store.registerFocusableRect(rect, for: targetFocusID)
                    let isFocused = (store.activeFocusID == targetFocusID)
                    let selectedIdx = store.widgetState(forPath: promptPath, default: 0)

                    buffer.fill(rect, style: CellStyle(fg: theme.primary, bg: theme.surface))
                    buffer.drawBorder(
                        rect,
                        style: .rounded,
                        borderCellStyle: CellStyle(fg: isFocused ? theme.warning : theme.border, bg: theme.surface),
                        title: " Permission Required ",
                        titleStyle: CellStyle(fg: theme.warning, bg: theme.surface, modifiers: [.bold])
                    )

                    let innerW = max(1, rect.width - 4)
                    buffer.writeString(
                        x: rect.minX + 2,
                        y: rect.minY + 1,
                        titleText,
                        style: CellStyle(fg: theme.primary, bg: theme.surface, modifiers: [.bold]),
                        maxWidth: innerW
                    )
                    var btnY = rect.minY + 2
                    if let detailText, rect.height >= 5 {
                        buffer.writeString(
                            x: rect.minX + 2,
                            y: rect.minY + 2,
                            detailText,
                            style: CellStyle(fg: theme.muted, bg: theme.surface),
                            maxWidth: innerW
                        )
                        btnY = rect.minY + 3
                    }

                    let options: [(label: String, decision: ApprovalDecision, color: Color)] = [
                        ("[Y] Allow", .allow, theme.success),
                        ("[A] Always Allow", .alwaysAllow, theme.accent),
                        ("[N] Deny", .deny, theme.error)
                    ]

                    var curX = rect.minX + 2
                    for (idx, opt) in options.enumerated() {
                        let text = " \(opt.label) "
                        let w = UnicodeWidth.width(of: text)
                        let active = (idx == selectedIdx)
                        let st = active
                            ? CellStyle(fg: .black, bg: opt.color, modifiers: [.bold])
                            : CellStyle(fg: opt.color, bg: theme.surface, modifiers: [.bold])
                        buffer.writeString(x: curX, y: btnY, text, style: st, maxWidth: max(0, rect.maxX - 2 - curX))

                        let btnRect = Rect(x: curX, y: btnY, width: w, height: 1)
                        let decision = opt.decision
                        interactions.registerMouseTarget(rect: btnRect, zIndex: 6) { mouse in
                            if case .down(.left) = mouse.kind {
                                store.activeFocusID = targetFocusID
                                store.setWidgetState(idx, forPath: promptPath, markDirty: true)
                                callback(decision)
                                return true
                            }
                            return false
                        }
                        curX += w + 2
                    }

                    interactions.registerFocusedKeyHandler(for: targetFocusID) { key in
                        switch key.key {
                        case .left:
                            let next = (selectedIdx - 1 + options.count) % options.count
                            store.setWidgetState(next, forPath: promptPath, markDirty: true)
                            return true
                        case .right:
                            let next = (selectedIdx + 1) % options.count
                            store.setWidgetState(next, forPath: promptPath, markDirty: true)
                            return true
                        case .enter, .space:
                            callback(options[max(0, min(options.count - 1, selectedIdx))].decision)
                            return true
                        case .char("y"), .char("Y"):
                            callback(.allow)
                            return true
                        case .char("a"), .char("A"):
                            callback(.alwaysAllow)
                            return true
                        case .char("n"), .char("N"), .escape:
                            callback(.deny)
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

// MARK: - 4. ChatComposer (Multi-Line Prompt Composer with @file / /command & Chips)

/// Multi-line AI prompt composer combining attachment chips, `@file` / `/command` autocomplete,
/// and `Enter` submit (`Shift+Enter` or `Alt+Enter` for newline).
public struct ChatComposer: View {
    public let placeholder: String
    public let text: Binding<String>
    public let attachments: [String]
    public let files: [String]
    public let slashCommands: [String]
    public let onSubmit: @MainActor (String) -> Void
    public let onRemoveAttachment: (@MainActor (Int) -> Void)?

    public init(
        _ placeholder: String = "Ask anything... (@file, /command)",
        text: Binding<String>,
        attachments: [String] = [],
        files: [String] = [],
        slashCommands: [String] = ["/help", "/clear", "/compact", "/model", "/diff"],
        onSubmit: @escaping @MainActor (String) -> Void,
        onRemoveAttachment: (@MainActor (Int) -> Void)? = nil
    ) {
        self.placeholder = placeholder
        self.text = text
        self.attachments = attachments
        self.files = files
        self.slashCommands = slashCommands
        self.onSubmit = onSubmit
        self.onRemoveAttachment = onRemoveAttachment
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !attachments.isEmpty {
                HStack(spacing: 1) {
                    ForEach(Array(attachments.enumerated()), id: \.offset) { pair in
                        Button("📎 \(pair.element) ×") {
                            onRemoveAttachment?(pair.offset)
                        }
                    }
                }
            }

            HStack(spacing: 1) {
                Text("❯")
                    .bold()
                    .foregroundStyle(.brightCyan)
                TextField(placeholder, text: text, onSubmit: {
                    let current = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !current.isEmpty else { return }
                    onSubmit(current)
                })
                .autocomplete { ctx in
                    let line = ctx.lineText
                    if let slashIdx = line.lastIndex(of: "/"), slashIdx == line.startIndex || line[line.index(before: slashIdx)] == " " {
                        let prefix = String(line[slashIdx...]).lowercased()
                        return slashCommands
                            .filter { $0.lowercased().hasPrefix(prefix) }
                            .map { AutocompleteItem(label: $0, insertText: $0 + " ", kind: .custom(badge: "CMD", color: .brightMagenta)) }
                    }
                    if let atIdx = line.lastIndex(of: "@") {
                        let prefix = String(line[line.index(after: atIdx)...]).lowercased()
                        return files
                            .filter { prefix.isEmpty || $0.lowercased().contains(prefix) }
                            .prefix(8)
                            .map { AutocompleteItem(label: "@" + $0, insertText: $0 + " ", kind: .custom(badge: "FIL", color: .brightCyan)) }
                    }
                    return []
                }
            }
        }
        .padding(.horizontal, 1)
        .border(.rounded, color: .brightCyan, title: "Prompt")
    }
}
