import Foundation

// MARK: - 1. .id(_:) Explicit Identity Modifier

public struct _IDModifier<Content: View, ID: Hashable>: View, _PrimitiveView {
    public typealias Body = Never
    public let content: Content
    public let id: ID

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        resolveView(content, context: context.appending("id[\(id)]"))
    }
}

// MARK: - 2. .clipped() Modifier

public struct _ClippedModifier<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let content: Content

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let children = resolveView(content, context: context.appending("Clip"))
        return children.map { child in
            RenderNode(
                id: "\(child.id).clip",
                layoutPriority: child.layoutPriority,
                isSpacer: child.isSpacer,
                minSpacerLength: child.minSpacerLength,
                flexibleAxes: child.flexibleAxes,
                measure: child.measureClosure,
                render: { rect, buffer, interactions in
                    guard !rect.isEmpty else { return }
                    buffer.withClip(rect) { buf in
                        child.render(in: rect, buffer: &buf, interactions: interactions)
                    }
                }
            )
        }
    }
}

// MARK: - 3. .hidden() Modifier

public struct _HiddenModifier<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let content: Content

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let children = resolveView(content, context: context.appending("Hidden"))
        return children.map { child in
            RenderNode(
                id: "\(child.id).hidden",
                layoutPriority: child.layoutPriority,
                isSpacer: child.isSpacer,
                minSpacerLength: child.minSpacerLength,
                flexibleAxes: child.flexibleAxes,
                measure: child.measureClosure,
                render: { _, _, _ in } // Preserves layout space without drawing or registering interactions
            )
        }
    }
}

// MARK: - 4. .fixedSize(horizontal:vertical:) Modifier

public struct _FixedSizeModifier<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let content: Content
    public let horizontal: Bool
    public let vertical: Bool

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let children = resolveView(content, context: context.appending("FixedSize"))
        let fixH = horizontal
        let fixV = vertical
        return children.map { child in
            var flex = child.flexibleAxes
            if fixH { flex.remove(.horizontal) }
            if fixV { flex.remove(.vertical) }
            return RenderNode(
                id: "\(child.id).fixedSize",
                layoutPriority: child.layoutPriority,
                isSpacer: child.isSpacer,
                minSpacerLength: child.minSpacerLength,
                flexibleAxes: flex,
                measure: { proposal in
                    let idealProposal = ProposedViewSize(
                        width: fixH ? nil : proposal.width,
                        height: fixV ? nil : proposal.height
                    )
                    return child.sizeThatFits(idealProposal)
                },
                render: child.renderClosure
            )
        }
    }
}

// MARK: - 5. .overlay(alignment:content:) & .background(alignment:content:) View Modifiers

public struct _ViewOverlayModifier<Content: View, OverlayContent: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let content: Content
    public let alignment: Alignment
    public let overlay: OverlayContent
    public let isBackground: Bool

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let baseNodes = resolveView(content, context: context.appending("Base"))
        let overlayNodes = resolveView(overlay, context: context.appending(isBackground ? "BgView" : "OverlayView"))

        let baseNode = baseNodes.count == 1
            ? baseNodes[0]
            : VStackLayoutEngine.makeNode(id: "\(context.path).baseStack", alignment: .leading, spacing: 0, children: baseNodes)
        let secondaryNode = overlayNodes.count == 1
            ? overlayNodes[0]
            : VStackLayoutEngine.makeNode(id: "\(context.path).secStack", alignment: .leading, spacing: 0, children: overlayNodes)

        let align = alignment
        let drawBehind = isBackground

        return [
            RenderNode(
                id: "\(baseNode.id).\(drawBehind ? "bgView" : "overlay")",
                layoutPriority: baseNode.layoutPriority,
                flexibleAxes: baseNode.flexibleAxes,
                measure: baseNode.measureClosure,
                render: { rect, buffer, interactions in
                    guard !rect.isEmpty else { return }

                    let secSize = secondaryNode.sizeThatFits(ProposedViewSize(rect.size))
                    let w = secondaryNode.flexibleAxes.contains(.horizontal) ? rect.width : min(rect.width, secSize.width)
                    let h = secondaryNode.flexibleAxes.contains(.vertical) ? rect.height : min(rect.height, secSize.height)

                    let x: Int
                    switch align.horizontal {
                    case .leading:  x = rect.minX
                    case .center:   x = rect.minX + max(0, (rect.width - w) / 2)
                    case .trailing: x = rect.maxX - w
                    }
                    let y: Int
                    switch align.vertical {
                    case .top:    y = rect.minY
                    case .center: y = rect.minY + max(0, (rect.height - h) / 2)
                    case .bottom: y = rect.maxY - h
                    }
                    let secRect = Rect(x: x, y: y, width: w, height: h)

                    if drawBehind {
                        if !secRect.isEmpty {
                            secondaryNode.render(in: secRect, buffer: &buffer, interactions: interactions)
                        }
                        baseNode.render(in: rect, buffer: &buffer, interactions: interactions)
                    } else {
                        baseNode.render(in: rect, buffer: &buffer, interactions: interactions)
                        if !secRect.isEmpty {
                            secondaryNode.render(in: secRect, buffer: &buffer, interactions: interactions)
                        }
                    }
                }
            )
        ]
    }
}

// MARK: - 6. .popover(isPresented:content:) Anchored Floating Popover

public struct _PopoverModifier<Content: View, PopoverContent: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let content: Content
    public let isPresented: Binding<Bool>
    public let title: String?
    public let popoverWidth: Int?
    public let popoverHeight: Int?
    public let popoverContent: @MainActor () -> PopoverContent

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let baseNodes = resolveView(content, context: context)
        guard isPresented.wrappedValue else { return baseNodes }

        let store = context.store
        let binding = isPresented
        let popContext = context.appending("Popover").withEnvironment { env in
            env.dismiss = DismissAction {
                Task { @MainActor in
                    binding.wrappedValue = false
                }
            }
        }
        let popNodes = resolveView(popoverContent(), context: popContext)
        let popNode = popNodes.count == 1
            ? popNodes[0]
            : VStackLayoutEngine.makeNode(id: "\(popContext.path).stack", alignment: .leading, spacing: 0, children: popNodes)

        let popTitle = title
        let reqW = popoverWidth
        let reqH = popoverHeight
        let theme = context.environment.theme

        return baseNodes.map { base in
            RenderNode(
                id: "\(base.id).popoverHost",
                layoutPriority: base.layoutPriority,
                flexibleAxes: base.flexibleAxes,
                measure: base.measureClosure,
                render: { rect, buffer, interactions in
                    base.render(in: rect, buffer: &buffer, interactions: interactions)

                    interactions.registerPriorityKeyInterceptor(zIndex: 210) { key in
                        if key.key == .escape {
                            binding.wrappedValue = false
                            store.markDirty()
                            return true
                        }
                        return false
                    }

                    buffer.addOverlay(zIndex: 210) { overlayBuf in
                        let bounds = overlayBuf.bounds
                        let natural = popNode.sizeThatFits(ProposedViewSize(width: max(16, bounds.width - 6), height: max(4, bounds.height - 4)))
                        let w = min(max(12, bounds.width - 2), reqW ?? max(22, natural.width + 4))
                        let h = min(max(4, bounds.height - 2), reqH ?? max(4, natural.height + 2))

                        // Anchor below source rect if space permits, else flip above
                        let spaceBelow = bounds.height - rect.maxY
                        let popY: Int
                        if spaceBelow >= h || rect.minY < h {
                            popY = min(max(0, bounds.height - h), rect.maxY)
                        } else {
                            popY = max(0, rect.minY - h)
                        }
                        let popX = max(0, min(bounds.width - w, rect.minX))
                        let popRect = Rect(x: popX, y: popY, width: w, height: h)

                        let bgStyle = CellStyle(fg: theme.primary, bg: theme.surface)
                        overlayBuf.clear(popRect, style: bgStyle)
                        overlayBuf.drawBorder(
                            popRect,
                            style: .rounded,
                            borderCellStyle: CellStyle(fg: theme.focusedBorder, bg: theme.surface, modifiers: [.bold]),
                            title: popTitle
                        )
                        let inner = popRect.inset(dx: 1, dy: 1)
                        if !inner.isEmpty {
                            overlayBuf.withClip(inner) { clipped in
                                popNode.render(in: inner, buffer: &clipped, interactions: interactions)
                            }
                        }
                    }
                }
            )
        }
    }
}

// MARK: - 7. .badge(_:) Trailing Pill Badge Modifier

public struct _BadgeModifier<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let content: Content
    public let label: String?
    public let color: Color?

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        guard let label, !label.isEmpty else {
            return resolveView(content, context: context)
        }
        let theme = context.environment.theme
        let badgeColor = color ?? theme.accent
        let pill = Text(" \(label) ")
            .bold()
            .foregroundStyle(.black)
            .background(badgeColor)
        let composed = HStack(alignment: .center, spacing: 1) {
            content
            Spacer(minLength: 1)
            pill
        }
        return resolveView(composed, context: context.appending("Badge"))
    }
}

// MARK: - Public View Extension API

extension View {
    /// Disables user interaction and dims controls in this view subtree when `disabled` is `true`.
    public func disabled(_ disabled: Bool) -> some View {
        _EnvironmentModifier(content: self) { env in
            if disabled {
                env.isEnabled = false
            }
        }
    }

    /// Assigns an explicit structural identity to this view (resets retained `@State` when `id` changes).
    public func id<ID: Hashable>(_ id: ID) -> some View {
        _IDModifier(content: self, id: id)
    }

    /// Clips this view to its allocated rectangular bounds.
    public func clipped() -> some View {
        _ClippedModifier(content: self)
    }

    /// Hides this view from rendering while preserving its layout footprint.
    public func hidden() -> some View {
        _HiddenModifier(content: self)
    }

    /// Fixes this view at its ideal size along the specified axes.
    public func fixedSize(horizontal: Bool = true, vertical: Bool = true) -> some View {
        _FixedSizeModifier(content: self, horizontal: horizontal, vertical: vertical)
    }

    /// Layers a secondary view in front of this view.
    public func overlay<OverlayContent: View>(
        alignment: Alignment = .center,
        @ViewBuilder content: () -> OverlayContent
    ) -> some View {
        _ViewOverlayModifier(content: self, alignment: alignment, overlay: content(), isBackground: false)
    }

    /// Layers a secondary view behind this view.
    public func background<BackgroundContent: View>(
        alignment: Alignment = .center,
        @ViewBuilder content: () -> BackgroundContent
    ) -> some View {
        _ViewOverlayModifier(content: self, alignment: alignment, overlay: content(), isBackground: true)
    }

    /// Presents a floating popover anchored directly to this view's screen rectangle when `isPresented` is `true`.
    public func popover<PopoverContent: View>(
        isPresented: Binding<Bool>,
        title: String? = nil,
        width: Int? = nil,
        height: Int? = nil,
        @ViewBuilder content: @escaping @MainActor () -> PopoverContent
    ) -> some View {
        _PopoverModifier(
            content: self,
            isPresented: isPresented,
            title: title,
            popoverWidth: width,
            popoverHeight: height,
            popoverContent: content
        )
    }

    /// Attaches a trailing badge label to this view (e.g. unread count or status pill).
    public func badge(_ label: String?, color: Color? = nil) -> some View {
        _BadgeModifier(content: self, label: label, color: color)
    }

    /// Attaches a trailing integer count badge to this view (hidden when `count <= 0`).
    public func badge(_ count: Int, color: Color? = nil) -> some View {
        _BadgeModifier(content: self, label: count > 0 ? "\(count)" : nil, color: color)
    }
}
