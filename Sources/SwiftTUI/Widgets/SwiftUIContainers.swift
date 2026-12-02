import Foundation

// MARK: - 1. Label (Icon + Title Pair)

/// A standard user interface item consisting of a terminal icon/glyph alongside a title.
/// Matches SwiftUI's `Label`.
public struct Label: View, _PrimitiveView {
    public typealias Body = Never
    public let title: String
    public let icon: String
    public let iconColor: Color?

    public init(_ title: String, icon: String, iconColor: Color? = nil) {
        self.title = title
        self.icon = icon
        self.iconColor = iconColor
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let theme = context.environment.theme
        let icColor = iconColor ?? theme.accent
        let fg = context.environment.foregroundColor == .default ? theme.primary : context.environment.foregroundColor
        let bg = context.environment.backgroundColor
        let mods = context.environment.cellModifiers
        let spans = [
            StyledSpan("\(icon) ", style: CellStyle(fg: icColor, bg: bg, modifiers: mods.union([.bold]))),
            StyledSpan(title, style: CellStyle(fg: fg, bg: bg, modifiers: mods))
        ]
        return resolveView(Text(spans: spans), context: context.appending("Label"))
    }
}

// MARK: - 2. Section & Form (Grouped Settings & Inspector Containers)

/// A container view that groups related content with an optional header and footer.
/// Matches SwiftUI's `Section`.
public struct Section<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let header: String?
    public let footer: String?
    public let content: Content

    public init(
        _ header: String? = nil,
        footer: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.header = header
        self.footer = footer
        self.content = content()
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let theme = context.environment.theme
        let sectionContent = VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(EdgeInsets(top: 0, leading: 1, bottom: 0, trailing: 1))
        .border(
            .rounded,
            color: theme.border,
            title: header,
            titleColor: theme.accent,
            bottomTitle: footer
        )
        return resolveView(sectionContent, context: context.appending("Section[\(header ?? "")]"))
    }
}

/// A scrollable container for grouping controls used for data entry and settings.
/// Matches SwiftUI's `Form`.
public struct Form<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let spacing: Int
    public let content: Content

    public init(spacing: Int = 1, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let formView = ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: spacing) {
                content
            }
        }
        return resolveView(formView, context: context.appending("Form"))
    }
}

// MARK: - 3. DisclosureGroup (Expandable / Collapsible Container)

/// A view that shows or hides another content view based on the state of a disclosure control (`▸` / `▾`).
/// Matches SwiftUI's `DisclosureGroup`.
public struct DisclosureGroup<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let label: String
    public let isExpanded: Binding<Bool>?
    public let focusID: AnyHashable?
    public let content: Content

    public init(
        _ label: String,
        isExpanded: Binding<Bool>? = nil,
        id: AnyHashable? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.label = label
        self.isExpanded = isExpanded
        self.focusID = id
        self.content = content()
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let path = context.appending("DisclosureGroup[\(label)]").path
        let store = context.store
        let targetFocusID = focusID ?? AnyHashable(path)
        let isEnabled = context.environment.isEnabled
        if isEnabled {
            store.registerFocusable(targetFocusID)
        }

        let expanded: Bool
        if let binding = isExpanded {
            expanded = binding.wrappedValue
        } else {
            expanded = store.widgetState(forPath: path, default: false)
        }

        let toggleExpanded: @MainActor () -> Void = {
            if let binding = isExpanded {
                binding.wrappedValue.toggle()
                store.markDirty()
            } else {
                store.setWidgetState(!expanded, forPath: path, markDirty: true)
            }
        }

        let theme = context.environment.theme
        let titleText = label
        let headerNode = RenderNode(
            id: "\(path).header",
            flexibleAxes: [.horizontal],
            measure: { proposal in
                let w = UnicodeWidth.width(of: "▾ \(titleText)")
                return Size(width: proposal.width ?? w, height: 1)
            },
            render: { rect, buffer, interactions in
                guard !rect.isEmpty else { return }
                if isEnabled {
                    store.registerFocusableRect(rect, for: targetFocusID)
                }
                let isFocused = isEnabled && (store.activeFocusID == targetFocusID)
                let glyph = expanded ? "▾ " : "▸ "
                let fg: Color = !isEnabled ? theme.muted : (isFocused ? theme.warning : theme.accent)
                let bg: Color = isFocused ? theme.surface : context.environment.backgroundColor
                let style = CellStyle(fg: fg, bg: bg, modifiers: isFocused ? [.bold] : (isEnabled ? [] : [.dim]))

                buffer.writeString(x: rect.minX, y: rect.minY, glyph + titleText, style: style, maxWidth: rect.width)

                guard isEnabled else { return }
                interactions.registerFocusedKeyHandler(for: targetFocusID) { key in
                    switch key.key {
                    case .enter, .space:
                        toggleExpanded()
                        return true
                    case .right where !expanded:
                        toggleExpanded()
                        return true
                    case .left where expanded:
                        toggleExpanded()
                        return true
                    default:
                        return false
                    }
                }
                interactions.registerMouseTarget(rect: rect, zIndex: 5) { mouse in
                    if case .down(.left) = mouse.kind {
                        store.activeFocusID = targetFocusID
                        toggleExpanded()
                        return true
                    }
                    return false
                }
            }
        )

        if !expanded {
            return [headerNode]
        }

        let bodyNodes = resolveView(
            content.padding(.leading, 2),
            context: context.appending("DisclosureBody[\(label)]")
        )
        return [
            VStackLayoutEngine.makeNode(
                id: path,
                alignment: .leading,
                spacing: 0,
                children: [headerNode] + bodyNodes
            )
        ]
    }
}

// MARK: - 4. Menu (Button-Triggered Floating Dropdown Menu)

/// A control for presenting a menu of actions in a floating dropdown anchored beneath the button.
/// Matches SwiftUI's `Menu`.
public struct Menu: View, _PrimitiveView {
    public typealias Body = Never
    public let title: String
    public let items: [ContextMenuItem]
    public let focusID: AnyHashable?

    public init(
        _ title: String,
        id: AnyHashable? = nil,
        items: [ContextMenuItem]
    ) {
        self.title = title
        self.focusID = id
        self.items = items
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let menuPath = context.appending("Menu[\(title)]").path
        let targetFocusID = focusID ?? AnyHashable(menuPath)
        let store = context.store
        let isEnabled = context.environment.isEnabled
        if isEnabled {
            store.registerFocusable(targetFocusID)
        }

        let isOpenKey = "\(menuPath).open"
        let selKey = "\(menuPath).sel"
        let menuItems = items
        let label = "[\(title) ▾]"
        let labelW = UnicodeWidth.width(of: label)
        let theme = context.environment.theme

        return [
            RenderNode(
                id: menuPath,
                measure: { _ in
                    Size(width: labelW, height: 1)
                },
                render: { rect, buffer, interactions in
                    guard !rect.isEmpty else { return }
                    if isEnabled {
                        store.registerFocusableRect(rect, for: targetFocusID)
                    }
                    let isFocused = isEnabled && (store.activeFocusID == targetFocusID)
                    let isOpen: Bool = isEnabled && store.widgetState(forPath: isOpenKey, default: false)
                    let selIdx: Int = store.widgetState(forPath: selKey, default: 0)
                    let clampedSel = menuItems.isEmpty ? 0 : max(0, min(menuItems.count - 1, selIdx))

                    let fg: Color = !isEnabled ? theme.muted : (isFocused || isOpen ? .black : theme.accent)
                    let bg: Color = (isFocused || isOpen) ? theme.accent : context.environment.backgroundColor
                    let style = CellStyle(fg: fg, bg: bg, modifiers: (isFocused || isOpen) ? [.bold] : (isEnabled ? [] : [.dim]))
                    buffer.writeString(x: rect.minX, y: rect.minY, label, style: style, maxWidth: rect.width)

                    guard isEnabled else { return }

                    interactions.registerFocusedKeyHandler(for: targetFocusID) { key in
                        if !isOpen && (key.key == .enter || key.key == .space || key.key == .down) {
                            store.setWidgetState(0, forPath: selKey, markDirty: false)
                            store.setWidgetState(true, forPath: isOpenKey, markDirty: true)
                            return true
                        }
                        return false
                    }

                    interactions.registerMouseTarget(rect: Rect(x: rect.minX, y: rect.minY, width: min(rect.width, labelW), height: 1), zIndex: 5) { mouse in
                        if case .down(.left) = mouse.kind {
                            store.activeFocusID = targetFocusID
                            store.setWidgetState(0, forPath: selKey, markDirty: false)
                            store.setWidgetState(!isOpen, forPath: isOpenKey, markDirty: true)
                            return true
                        }
                        return false
                    }

                    guard isOpen, !menuItems.isEmpty else { return }

                    interactions.registerPriorityKeyInterceptor(zIndex: 235) { key in
                        switch key.key {
                        case .escape:
                            store.setWidgetState(false, forPath: isOpenKey, markDirty: true)
                            return true
                        case .up,
                             .char("k") where key.modifiers.isEmpty:
                            let prev = (clampedSel - 1 + menuItems.count) % menuItems.count
                            store.setWidgetState(prev, forPath: selKey, markDirty: true)
                            return true
                        case .down,
                             .char("j") where key.modifiers.isEmpty,
                             .tab:
                            let next = (clampedSel + 1) % menuItems.count
                            store.setWidgetState(next, forPath: selKey, markDirty: true)
                            return true
                        case .enter, .space:
                            let chosen = menuItems[clampedSel]
                            store.setWidgetState(false, forPath: isOpenKey, markDirty: false)
                            chosen.action()
                            store.markDirty()
                            return true
                        default:
                            return false
                        }
                    }

                    buffer.addOverlay(zIndex: 235) { overlayBuf in
                        let maxW = menuItems.map {
                            UnicodeWidth.width(of: $0.label) + ($0.shortcutHint.map { UnicodeWidth.width(of: $0) + 3 } ?? 0)
                        }.max() ?? 14
                        let menuW = min(max(16, overlayBuf.width - 2), max(20, maxW + 6))
                        let menuH = min(max(3, overlayBuf.height - 2), menuItems.count + 2)
                        let popY = (rect.maxY + menuH <= overlayBuf.height) ? rect.maxY : max(0, rect.minY - menuH)
                        let popX = max(0, min(overlayBuf.width - menuW, rect.minX))
                        let menuRect = Rect(x: popX, y: popY, width: menuW, height: menuH)

                        overlayBuf.clear(menuRect, style: CellStyle(fg: theme.primary, bg: theme.surface))
                        overlayBuf.drawBorder(
                            menuRect,
                            style: .rounded,
                            borderCellStyle: CellStyle(fg: theme.focusedBorder, bg: theme.surface, modifiers: [.bold])
                        )

                        for (i, item) in menuItems.enumerated() {
                            let rowY = menuRect.minY + 1 + i
                            if rowY >= menuRect.maxY - 1 { break }
                            let isHi = (i == clampedSel)
                            let fgColor: Color = item.role == .destructive ? theme.error : theme.primary
                            let rowStyle = CellStyle(
                                fg: isHi ? theme.selectionForeground : fgColor,
                                bg: isHi ? theme.selectionBackground : theme.surface,
                                modifiers: isHi ? [.bold] : []
                            )
                            let hint = item.shortcutHint.map { " \($0)" } ?? ""
                            let availLabelW = max(4, menuW - 4 - UnicodeWidth.width(of: hint))
                            let text = UnicodeWidth.fit(" " + item.label, width: availLabelW) + hint + " "
                            overlayBuf.writeString(x: menuRect.minX + 1, y: rowY, text, style: rowStyle, maxWidth: menuW - 2)

                            let rowRect = Rect(x: menuRect.minX + 1, y: rowY, width: menuW - 2, height: 1)
                            interactions.registerMouseTarget(rect: rowRect, zIndex: 238) { mouse in
                                if case .down(.left) = mouse.kind {
                                    store.setWidgetState(false, forPath: isOpenKey, markDirty: false)
                                    item.action()
                                    store.markDirty()
                                    return true
                                }
                                return false
                            }
                        }
                    }
                }
            )
        ]
    }
}

// MARK: - 5. ViewThatFits (Responsive Terminal Layout Selector)

/// A view that adapts to the available terminal space by picking the first child view whose ideal size fits
/// within the proposed dimensions (falling back to the last child if none fit).
/// Matches SwiftUI's `ViewThatFits`.
public struct ViewThatFits<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let axes: Axis.Set
    public let content: Content

    public init(in axes: Axis.Set = [.horizontal, .vertical], @ViewBuilder content: () -> Content) {
        self.axes = axes
        self.content = content()
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let candidates = resolveView(content, context: context.appending("ViewThatFits"))
        guard !candidates.isEmpty else { return [] }
        let checkAxes = axes

        func pickCandidate(for proposal: ProposedViewSize) -> RenderNode {
            for candidate in candidates {
                let ideal = candidate.sizeThatFits(ProposedViewSize(width: nil, height: nil))
                let fitsH = !checkAxes.contains(.horizontal) || proposal.width == nil || ideal.width <= (proposal.width ?? Int.max)
                let fitsV = !checkAxes.contains(.vertical) || proposal.height == nil || ideal.height <= (proposal.height ?? Int.max)
                if fitsH && fitsV {
                    return candidate
                }
            }
            return candidates.last!
        }

        return [
            RenderNode(
                id: "\(context.path).ViewThatFits",
                measure: { proposal in
                    pickCandidate(for: proposal).sizeThatFits(proposal)
                },
                render: { rect, buffer, interactions in
                    guard !rect.isEmpty else { return }
                    let chosen = pickCandidate(for: ProposedViewSize(rect.size))
                    chosen.render(in: rect, buffer: &buffer, interactions: interactions)
                }
            )
        ]
    }
}

// MARK: - 6. ContentUnavailableView (Empty-State Placeholder)

/// An interface for displaying an empty state, error, or no-results placeholder with an icon, title, and description.
/// Matches SwiftUI's `ContentUnavailableView`.
public struct ContentUnavailableView: View, _PrimitiveView {
    public typealias Body = Never
    public let title: String
    public let icon: String
    public let description: String?

    public init(_ title: String, icon: String = "∅", description: String? = nil) {
        self.title = title
        self.icon = icon
        self.description = description
    }

    public static var search: ContentUnavailableView {
        ContentUnavailableView("No Results", icon: "🔍", description: "Check the spelling or try a new search.")
    }

    public static func search(text: String) -> ContentUnavailableView {
        ContentUnavailableView("No Results for \"\(text)\"", icon: "🔍", description: "Check the spelling or try a new search.")
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let theme = context.environment.theme
        let composed = VStack(alignment: .center, spacing: 1) {
            Text(icon)
                .bold()
                .foregroundStyle(theme.muted)
            Text(title)
                .bold()
                .foregroundStyle(theme.primary)
            if let description, !description.isEmpty {
                Text(description)
                    .foregroundStyle(theme.muted)
                    .multilineTextAlignment(.center)
                    .lineLimit(nil)
            }
        }
        .padding(1)
        return resolveView(composed, context: context.appending("ContentUnavailable"))
    }
}
