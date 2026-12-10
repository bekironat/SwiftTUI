import Foundation

// MARK: - Text Selection Mode & Environment

/// Controls whether in-app mouse drag-to-select text is enabled for a view hierarchy.
public enum TextSelectionMode: Equatable, Hashable, Sendable {
    case enabled
    case disabled
}

private struct TextSelectionEnabledKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    /// Whether framework-level mouse text selection is enabled.
    public var textSelectionEnabled: Bool {
        get { self[TextSelectionEnabledKey.self] }
        set { self[TextSelectionEnabledKey.self] = newValue }
    }
}

extension View {
    /// Controls whether text in this view hierarchy can be selected with mouse drag and copied via OSC-52.
    public func textSelection(_ mode: TextSelectionMode) -> some View {
        environment(\.textSelectionEnabled, mode == .enabled)
    }
}

// MARK: - CellSelectionRange

/// A 2D terminal cell selection range defined by an `anchor` and `cursor` point in 0-indexed coordinates.
public struct CellSelectionRange: Equatable, Hashable, Sendable {
    public var anchor: Point
    public var cursor: Point

    public init(anchor: Point, cursor: Point) {
        self.anchor = anchor
        self.cursor = cursor
    }

    /// Returns `(start, end)` ordered top-to-bottom, left-to-right.
    public var normalized: (start: Point, end: Point) {
        if anchor.y < cursor.y || (anchor.y == cursor.y && anchor.x <= cursor.x) {
            return (anchor, cursor)
        }
        return (cursor, anchor)
    }

    /// Returns `true` if cell `(x, y)` lies within the inclusive selection range.
    public func contains(x: Int, y: Int) -> Bool {
        let (s, e) = normalized
        if y < s.y || y > e.y { return false }
        if s.y == e.y {
            return x >= s.x && x <= e.x
        }
        if y == s.y { return x >= s.x }
        if y == e.y { return x <= e.x }
        return true
    }
}

// MARK: - TextSelectionController

/// Manages framework-level mouse drag text selection, double-click word selection,
/// triple-click line selection, visual highlighting, and OSC-52 clipboard extraction.
@MainActor
public final class TextSelectionController {
    public var selection: CellSelectionRange?
    public private(set) var isDragging: Bool = false

    private var lastClickTime: TimeInterval = 0
    private var lastClickPoint: Point = .zero
    private var clickStreak: Int = 0

    public init() {}

    /// Clears any active selection.
    public func clear() {
        selection = nil
        isDragging = false
    }

    /// Handles a mouse event that was not consumed by an interactive control.
    /// Returns `true` if selection state changed and a redraw is needed.
    @discardableResult
    public func handleMouse(_ event: MouseEvent, in buffer: Buffer, now: TimeInterval = Date().timeIntervalSinceReferenceDate) -> Bool {
        let clamped = Point(
            x: max(0, min(max(0, buffer.width - 1), event.x)),
            y: max(0, min(max(0, buffer.height - 1), event.y))
        )

        switch event.kind {
        case .down(.left):
            let isRepeat = (now - lastClickTime) < 0.45 && lastClickPoint == clamped
            clickStreak = isRepeat ? ((clickStreak % 3) + 1) : 1
            lastClickTime = now
            lastClickPoint = clamped

            if clickStreak == 2 {
                // Double-click: select contiguous word on this row
                selection = selectWord(at: clamped, in: buffer)
                isDragging = false
                return true
            } else if clickStreak == 3 {
                // Triple-click: select entire row
                selection = CellSelectionRange(
                    anchor: Point(x: 0, y: clamped.y),
                    cursor: Point(x: max(0, buffer.width - 1), y: clamped.y)
                )
                isDragging = false
                return true
            } else {
                selection = CellSelectionRange(anchor: clamped, cursor: clamped)
                isDragging = true
                return true
            }

        case .drag(.left):
            guard isDragging, var sel = selection else { return false }
            if sel.cursor != clamped {
                sel.cursor = clamped
                selection = sel
                return true
            }
            return false

        case .up(.left):
            if isDragging {
                isDragging = false
                if let sel = selection, sel.anchor == sel.cursor {
                    // Single click without drag clears selection
                    selection = nil
                }
                return true
            }
            return false

        default:
            return false
        }
    }

    /// Copies the currently selected text from `buffer` to `TerminalClipboard.shared` and returns the extracted string.
    @discardableResult
    public func copySelection(from buffer: Buffer) -> String? {
        guard let text = extractSelectedText(from: buffer), !text.isEmpty else { return nil }
        TerminalClipboard.shared.copy(text)
        return text
    }

    /// Extracts plain text from `buffer` for the active `selection`, skipping wide continuation cells and trimming trailing spaces per row.
    public func extractSelectedText(from buffer: Buffer) -> String? {
        guard let sel = selection, buffer.width > 0, buffer.height > 0 else { return nil }
        let (start, end) = sel.normalized
        let minY = max(0, min(buffer.height - 1, start.y))
        let maxY = max(0, min(buffer.height - 1, end.y))

        var lines: [String] = []
        for y in minY...maxY {
            let rowStart = (y == minY) ? max(0, start.x) : 0
            let rowEnd = (y == maxY) ? min(buffer.width - 1, end.x) : (buffer.width - 1)
            guard rowStart <= rowEnd else {
                lines.append("")
                continue
            }
            var rowStr = ""
            for x in rowStart...rowEnd {
                guard let cell = buffer.cell(atX: x, y: y) else { continue }
                if cell.isContinuation { continue }
                rowStr.append(cell.symbol)
            }
            // Trim trailing spaces on each line
            while rowStr.last == " " {
                rowStr.removeLast()
            }
            lines.append(rowStr)
        }
        return lines.joined(separator: "\n")
    }

    /// Applies selection highlight colors to all cells covered by the active selection.
    public func applyHighlight(to buffer: inout Buffer, theme: Theme = .dark) {
        guard let sel = selection, buffer.width > 0, buffer.height > 0 else { return }
        let (start, end) = sel.normalized
        let minY = max(0, min(buffer.height - 1, start.y))
        let maxY = max(0, min(buffer.height - 1, end.y))

        for y in minY...maxY {
            let rowStart = (y == minY) ? max(0, start.x) : 0
            let rowEnd = (y == maxY) ? min(buffer.width - 1, end.x) : (buffer.width - 1)
            guard rowStart <= rowEnd else { continue }
            for x in rowStart...rowEnd {
                guard var cell = buffer.cell(atX: x, y: y) else { continue }
                if cell.isContinuation { continue }
                cell.bg = theme.selectionBackground
                cell.fg = theme.selectionForeground
                buffer.setCell(x: x, y: y, symbol: cell.symbol, style: cell.style)
            }
        }
    }

    private func selectWord(at point: Point, in buffer: Buffer) -> CellSelectionRange {
        func isWordChar(_ sym: String) -> Bool {
            guard let scalar = sym.unicodeScalars.first else { return false }
            return CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-"
        }
        let y = point.y
        var left = point.x
        var right = point.x
        let clicked = buffer.cell(atX: point.x, y: y)?.symbol ?? " "
        let matchWord = isWordChar(clicked)
        while left > 0 {
            let sym = buffer.cell(atX: left - 1, y: y)?.symbol ?? " "
            if isWordChar(sym) == matchWord && sym != " " {
                left -= 1
            } else {
                break
            }
        }
        while right + 1 < buffer.width {
            let sym = buffer.cell(atX: right + 1, y: y)?.symbol ?? " "
            if isWordChar(sym) == matchWord && sym != " " {
                right += 1
            } else {
                break
            }
        }
        return CellSelectionRange(anchor: Point(x: left, y: y), cursor: Point(x: right, y: y))
    }
}
