import Foundation

// MARK: - Zero-Dependency VT100 / ANSI Terminal Screen Emulator

/// Maintains a 2D terminal cell grid + scrollback ring buffer for interactive PTY subprocesses
/// embedded in `TerminalView`. Supports cursor positioning (`H`/`f`/`A`/`B`/`C`/`D`/`G`),
/// erase (`J`/`K`), carriage return (`\r` overwrite for progress bars), SGR 16/256/TrueColor,
/// and alternate screen buffer switching (`CSI ? 1049 h/l`).
public final class VT100Emulator {
    public private(set) var cols: Int
    public private(set) var rows: Int
    public private(set) var grid: [Cell]
    public private(set) var cursorX: Int = 0
    public private(set) var cursorY: Int = 0
    public private(set) var isAlternateScreen: Bool = false
    public private(set) var scrollback: [[Cell]] = []
    public let maxScrollbackRows: Int

    private var savedMainGrid: [Cell]?
    private var savedMainCursor: (x: Int, y: Int)?
    private var currentStyle: CellStyle = .default
    private var parserState: ParserState = .ground
    private var csiParams: String = ""

    private enum ParserState {
        case ground
        case escape
        case csi
        case osc
        case oscEscape
    }

    public init(cols: Int = 80, rows: Int = 24, maxScrollbackRows: Int = 1_000) {
        self.cols = max(1, cols)
        self.rows = max(1, rows)
        self.maxScrollbackRows = max(0, maxScrollbackRows)
        self.grid = Array(repeating: .empty, count: self.cols * self.rows)
    }

    /// Resizes the VT100 grid, preserving existing cell contents within the overlapping region.
    public func resize(cols newCols: Int, rows newRows: Int) {
        let c = max(1, newCols)
        let r = max(1, newRows)
        guard c != cols || r != rows else { return }
        var nextGrid = Array(repeating: Cell.empty, count: c * r)
        let copyRows = min(rows, r)
        let copyCols = min(cols, c)
        for y in 0..<copyRows {
            for x in 0..<copyCols {
                nextGrid[y * c + x] = grid[y * cols + x]
            }
        }
        cols = c
        rows = r
        grid = nextGrid
        cursorX = min(cursorX, cols - 1)
        cursorY = min(cursorY, rows - 1)
    }

    /// Clears the screen grid and resets cursor to `(0, 0)`.
    public func reset() {
        grid = Array(repeating: .empty, count: cols * rows)
        cursorX = 0
        cursorY = 0
        currentStyle = .default
        parserState = .ground
        csiParams = ""
        isAlternateScreen = false
        savedMainGrid = nil
        scrollback.removeAll(keepingCapacity: true)
    }

    /// Feeds raw UTF-8 terminal output bytes/text into the VT100 state machine.
    public func feed(_ chunk: String) {
        for scalar in chunk.unicodeScalars {
            let v = scalar.value
            switch parserState {
            case .ground:
                if v == 0x1B {
                    parserState = .escape
                } else if v == 0x0A { // LF
                    lineFeed()
                } else if v == 0x0D { // CR
                    cursorX = 0
                } else if v == 0x08 { // BS
                    cursorX = max(0, cursorX - 1)
                } else if v == 0x09 { // TAB
                    let nextTab = ((cursorX / 8) + 1) * 8
                    cursorX = min(cols - 1, nextTab)
                } else if v >= 0x20 && v != 0x7F {
                    putCharacter(String(scalar))
                }

            case .escape:
                if v == 0x5B { // '['
                    csiParams = ""
                    parserState = .csi
                } else if v == 0x5D { // ']'
                    parserState = .osc
                } else {
                    parserState = .ground
                }

            case .csi:
                if v >= 0x40 && v <= 0x7E {
                    executeCSI(params: csiParams, finalByte: UInt8(v))
                    parserState = .ground
                } else if csiParams.count < 64 {
                    csiParams.unicodeScalars.append(scalar)
                }

            case .osc:
                if v == 0x07 {
                    parserState = .ground
                } else if v == 0x1B {
                    parserState = .oscEscape
                }

            case .oscEscape:
                parserState = .ground
            }
        }
    }

    /// Returns the trimmed plain text of row `y` (`0..<rows`).
    public func plainTextRow(_ y: Int) -> String {
        guard y >= 0, y < rows else { return "" }
        let base = y * cols
        var s = ""
        for x in 0..<cols {
            let cell = grid[base + x]
            if !cell.isContinuation {
                s.append(cell.symbol)
            }
        }
        while s.last == " " { s.removeLast() }
        return s
    }

    /// Renders the active VT100 grid into `buffer` clipped to `rect`.
    public func render(into buffer: inout Buffer, rect: Rect) {
        let drawRows = min(rows, rect.height)
        let drawCols = min(cols, rect.width)
        for y in 0..<drawRows {
            let base = y * cols
            for x in 0..<drawCols {
                let cell = grid[base + x]
                if cell.isContinuation { continue }
                buffer.setCell(x: rect.minX + x, y: rect.minY + y, symbol: cell.symbol, style: cell.style)
            }
        }
    }

    // MARK: - Internal Grid Operations

    private func putCharacter(_ ch: String) {
        if cursorX >= cols {
            cursorX = 0
            lineFeed()
        }
        let idx = cursorY * cols + cursorX
        if idx >= 0 && idx < grid.count {
            grid[idx] = Cell(symbol: ch, style: currentStyle)
        }
        cursorX += 1
    }

    private func lineFeed() {
        if cursorY + 1 < rows {
            cursorY += 1
        } else {
            scrollUpOneRow()
        }
    }

    private func scrollUpOneRow() {
        if !isAlternateScreen && maxScrollbackRows > 0 {
            let topRow = Array(grid[0..<cols])
            scrollback.append(topRow)
            if scrollback.count > maxScrollbackRows {
                scrollback.removeFirst(scrollback.count - maxScrollbackRows)
            }
        }
        if rows > 1 {
            grid.replaceSubrange(0..<((rows - 1) * cols), with: grid[cols..<(rows * cols)])
        }
        let lastBase = (rows - 1) * cols
        for x in 0..<cols {
            grid[lastBase + x] = .empty
        }
    }

    private func executeCSI(params: String, finalByte: UInt8) {
        if params.hasPrefix("?") {
            let modeStr = String(params.dropFirst())
            if modeStr == "1049" {
                if finalByte == UInt8(ascii: "h") && !isAlternateScreen {
                    savedMainGrid = grid
                    savedMainCursor = (cursorX, cursorY)
                    grid = Array(repeating: .empty, count: cols * rows)
                    cursorX = 0
                    cursorY = 0
                    isAlternateScreen = true
                } else if finalByte == UInt8(ascii: "l") && isAlternateScreen {
                    if let saved = savedMainGrid, saved.count == cols * rows {
                        grid = saved
                    } else {
                        grid = Array(repeating: .empty, count: cols * rows)
                    }
                    if let cur = savedMainCursor {
                        cursorX = min(cols - 1, cur.x)
                        cursorY = min(rows - 1, cur.y)
                    }
                    savedMainGrid = nil
                    isAlternateScreen = false
                }
            }
            return
        }

        let nums = params.isEmpty ? [] : params.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        let p1 = nums.first ?? 0

        switch finalByte {
        case UInt8(ascii: "H"), UInt8(ascii: "f"):
            let row = max(1, nums.count >= 1 ? (nums[0] == 0 ? 1 : nums[0]) : 1)
            let col = max(1, nums.count >= 2 ? (nums[1] == 0 ? 1 : nums[1]) : 1)
            cursorY = max(0, min(rows - 1, row - 1))
            cursorX = max(0, min(cols - 1, col - 1))

        case UInt8(ascii: "A"):
            cursorY = max(0, cursorY - max(1, p1))
        case UInt8(ascii: "B"):
            cursorY = min(rows - 1, cursorY + max(1, p1))
        case UInt8(ascii: "C"):
            cursorX = min(cols - 1, cursorX + max(1, p1))
        case UInt8(ascii: "D"):
            cursorX = max(0, cursorX - max(1, p1))
        case UInt8(ascii: "G"):
            cursorX = max(0, min(cols - 1, max(1, p1) - 1))

        case UInt8(ascii: "J"):
            if p1 == 2 || p1 == 3 {
                grid = Array(repeating: .empty, count: cols * rows)
            } else if p1 == 0 {
                let start = cursorY * cols + cursorX
                for i in start..<grid.count { grid[i] = .empty }
            } else if p1 == 1 {
                let end = min(grid.count, cursorY * cols + cursorX + 1)
                for i in 0..<end { grid[i] = .empty }
            }

        case UInt8(ascii: "K"):
            let rowBase = cursorY * cols
            if p1 == 0 {
                for x in cursorX..<cols { grid[rowBase + x] = .empty }
            } else if p1 == 1 {
                for x in 0...min(cols - 1, cursorX) { grid[rowBase + x] = .empty }
            } else if p1 == 2 {
                for x in 0..<cols { grid[rowBase + x] = .empty }
            }

        case UInt8(ascii: "m"):
            let spans = ANSISGRParser.parse("\u{1B}[\(params)mX", defaultStyle: currentStyle)
            if let st = spans.first?.style {
                currentStyle = st
            }

        default:
            break
        }
    }
}
