import Foundation

// MARK: - FlowLayout (Wrapping Flexbox-Style Container)

/// A wrapping horizontal layout container (analogous to CSS Flexbox `flex-wrap: wrap`)
/// that places child views left-to-right and wraps to the next row when a child exceeds the available width.
public struct FlowLayout<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let horizontalSpacing: Int
    public let verticalSpacing: Int
    public let alignment: HorizontalAlignment
    public let content: Content

    public init(
        horizontalSpacing: Int = 1,
        verticalSpacing: Int = 0,
        alignment: HorizontalAlignment = .leading,
        @ViewBuilder content: () -> Content
    ) {
        self.horizontalSpacing = max(0, horizontalSpacing)
        self.verticalSpacing = max(0, verticalSpacing)
        self.alignment = alignment
        self.content = content()
    }

    private struct PlacedRow {
        var indices: [Int]
        var sizes: [Size]
        var width: Int
        var height: Int
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let children = resolveView(content, context: context.appending("FlowLayout"))
        let hSpacing = horizontalSpacing
        let vSpacing = verticalSpacing
        let align = alignment

        func layoutRows(maxWidth: Int) -> [PlacedRow] {
            var rows: [PlacedRow] = []
            var curIndices: [Int] = []
            var curSizes: [Size] = []
            var curW = 0
            var curH = 0

            for (idx, child) in children.enumerated() {
                let sz = child.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
                let childW = min(maxWidth, max(0, sz.width))
                let childH = max(0, sz.height)
                let neededW = curIndices.isEmpty ? childW : (curW + hSpacing + childW)

                if !curIndices.isEmpty && neededW > maxWidth {
                    rows.append(PlacedRow(indices: curIndices, sizes: curSizes, width: curW, height: curH))
                    curIndices = [idx]
                    curSizes = [Size(width: childW, height: childH)]
                    curW = childW
                    curH = childH
                } else {
                    curIndices.append(idx)
                    curSizes.append(Size(width: childW, height: childH))
                    curW = neededW
                    curH = max(curH, childH)
                }
            }
            if !curIndices.isEmpty {
                rows.append(PlacedRow(indices: curIndices, sizes: curSizes, width: curW, height: curH))
            }
            return rows
        }

        return [
            RenderNode(
                id: "\(context.path).FlowLayout",
                flexibleAxes: [.horizontal],
                measure: { proposal in
                    guard !children.isEmpty else { return .zero }
                    let maxW = max(1, proposal.width ?? 80)
                    let rows = layoutRows(maxWidth: maxW)
                    let totalH = rows.reduce(0) { $0 + $1.height } + max(0, rows.count - 1) * vSpacing
                    let widest = rows.map(\.width).max() ?? 0
                    return Size(width: proposal.width ?? widest, height: totalH)
                },
                render: { rect, buffer, interactions in
                    guard !children.isEmpty, !rect.isEmpty else { return }
                    let rows = layoutRows(maxWidth: rect.width)
                    var curY = rect.minY
                    for row in rows {
                        if curY >= rect.maxY { break }
                        let startX: Int
                        switch align {
                        case .leading:
                            startX = rect.minX
                        case .center:
                            startX = rect.minX + max(0, (rect.width - row.width) / 2)
                        case .trailing:
                            startX = rect.maxX - row.width
                        }
                        var curX = startX
                        for (i, childIdx) in row.indices.enumerated() {
                            let sz = row.sizes[i]
                            let availW = max(0, min(sz.width, rect.maxX - curX))
                            let availH = max(0, min(sz.height, rect.maxY - curY))
                            let childRect = Rect(x: curX, y: curY, width: availW, height: availH)
                            if !childRect.isEmpty {
                                children[childIdx].render(in: childRect, buffer: &buffer, interactions: interactions)
                            }
                            curX += sz.width + hSpacing
                        }
                        curY += row.height + vSpacing
                    }
                }
            )
        ]
    }
}
