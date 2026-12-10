import Foundation

// MARK: - Live Debug Inspector HUD Overlay

/// Renders a compact floating developer HUD overlay in the top-right corner showing live terminal dimensions,
/// active focus ID, registered keybinding count, mouse target count, and active color scheme.
public struct _DebugInspectorModifier<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let content: Content
    public let isPresented: Bool

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let children = resolveView(content, context: context.appending("DebugInspector"))
        let show = isPresented
        let store = context.store
        let theme = context.environment.theme
        let scheme = context.environment.colorScheme

        return children.map { node in
            RenderNode(
                id: "\(node.id).debugInspector",
                layoutPriority: node.layoutPriority,
                isSpacer: node.isSpacer,
                minSpacerLength: node.minSpacerLength,
                flexibleAxes: node.flexibleAxes,
                measure: { node.sizeThatFits($0) },
                render: { rect, buffer, interactions in
                    node.render(in: rect, buffer: &buffer, interactions: interactions)
                    guard show, rect.width >= 28, rect.height >= 7 else { return }

                    let focusStr = store.activeFocusID.map { String(describing: $0) } ?? "none"
                    let bindingsCount = interactions.registeredKeyBindings.count
                    let mouseCount = interactions.mouseTargets.count
                    let focusRingCount = interactions.focusedKeyHandlers.count
                    let hudW = min(36, rect.width - 2)
                    let hudH = 7
                    let hudRect = Rect(x: rect.maxX - hudW - 1, y: rect.minY + 1, width: hudW, height: hudH)

                    buffer.addOverlay(zIndex: 999) { buf in
                        buf.fill(hudRect, symbol: " ", style: CellStyle(fg: theme.primary, bg: theme.surface))
                        buf.drawBorder(
                            hudRect,
                            style: .rounded,
                            borderCellStyle: CellStyle(fg: theme.warning, bg: theme.surface),
                            title: " Inspector ",
                            titleStyle: CellStyle(fg: theme.warning, bg: theme.surface, modifiers: [.bold])
                        )
                        let rows = [
                            "Size: \(buf.width)x\(buf.height) (\(buf.width * buf.height) cells)",
                            "Theme: \(theme.name) (\(scheme == .dark ? "dark" : "light"))",
                            "Focus: \(focusStr)",
                            "Ring: \(focusRingCount)  Keys: \(bindingsCount)",
                            "Mouse targets: \(mouseCount)"
                        ]
                        let innerW = max(1, hudW - 4)
                        for (i, line) in rows.enumerated() where i + 1 < hudH - 1 {
                            buf.writeString(
                                x: hudRect.minX + 2,
                                y: hudRect.minY + 1 + i,
                                line,
                                style: CellStyle(fg: theme.primary, bg: theme.surface),
                                maxWidth: innerW
                            )
                        }
                    }
                }
            )
        }
    }
}

extension View {
    /// Displays a floating developer inspector overlay showing live buffer dimensions, focus ID, theme, and interaction counts.
    public func debugInspector(isPresented: Bool) -> some View {
        _DebugInspectorModifier(content: self, isPresented: isPresented)
    }
}
