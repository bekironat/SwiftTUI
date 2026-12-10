import Foundation

/// Computes the minimal ANSI/VT escape sequence stream to transition a terminal from `previous` buffer to `current` buffer.
public struct DiffRenderer: Sendable {
    public var useSynchronizedOutput: Bool
    public var colorCapability: ColorCapability
    /// Enables hardware terminal scroll-region optimization (`DECSTBM` `CSI top;bottom r` + `CSI n S`/`T`)
    /// when a contiguous block of rows scrolls vertically, dramatically reducing SSH bandwidth.
    public var useScrollRegionOptimization: Bool
    /// When `true`, renders relative to the inline viewport origin without `CSI 2J` or absolute row positioning,
    /// preserving terminal scrollback above the viewport.
    public var inlineMode: Bool

    public init(
        useSynchronizedOutput: Bool = true,
        colorCapability: ColorCapability = .trueColor,
        useScrollRegionOptimization: Bool = true,
        inlineMode: Bool = false
    ) {
        self.useSynchronizedOutput = useSynchronizedOutput
        self.colorCapability = colorCapability
        self.useScrollRegionOptimization = useScrollRegionOptimization
        self.inlineMode = inlineMode
    }

    /// Generates the ANSI escape sequence string required to update the terminal screen.
    public func render(previous: Buffer?, current: Buffer) -> String {
        let sizeChanged = previous == nil || previous?.width != current.width || previous?.height != current.height
        let pendingOSC52 = TerminalClipboard.shared.drainPendingOSC52Sequence()
        let pendingNotification = TerminalNotificationCenter.shared.drainPendingSequence()

        // Fast no-op exit: emit 0 bytes when nothing changed between frames (prevents unnecessary I/O and flicker)
        if !sizeChanged,
           let prev = previous,
           pendingOSC52 == nil,
           pendingNotification == nil,
           current.graphicsPlacements == prev.graphicsPlacements,
           current.windowTitle == prev.windowTitle,
           current.terminalProgress == prev.terminalProgress,
           current.cursorPosition == prev.cursorPosition,
           current.cursorShape == prev.cursorShape,
           prev.cells == current.cells {
            return ""
        }

        var out = ""
        let initialCap = sizeChanged ? (current.width * current.height) : min(4096, current.width * current.height)
        out.reserveCapacity(initialCap)

        if useSynchronizedOutput {
            out.append("\u{1B}[?2026h")
        }

        // Hide cursor while drawing cells to avoid flicker
        out.append("\u{1B}[?25l")

        var trackedX: Int = -1
        var trackedY: Int = -1

        if inlineMode {
            // Return to inline origin (0, 0) from wherever the previous frame left the cursor
            let prevRow = previous?.cursorPosition?.y ?? 0
            if prevRow > 0 {
                out.append("\u{1B}[\(prevRow)A")
            }
            out.append("\r")
            trackedX = 0
            trackedY = 0
            if sizeChanged {
                out.append("\u{1B}[0m\u{1B}[J")
            }
        } else if sizeChanged {
            out.append("\u{1B}[0m\u{1B}[2J")
        }

        func appendCursorMove(toX x: Int, y: Int) {
            if inlineMode {
                let dy = y - trackedY
                if dy > 0 {
                    out.append("\u{1B}[\(dy)B")
                } else if dy < 0 {
                    out.append("\u{1B}[\(-dy)A")
                }
                if x == 0 {
                    out.append("\r")
                } else {
                    out.append("\u{1B}[\(x + 1)G")
                }
            } else {
                out.append("\u{1B}[\(y + 1);\(x + 1)H")
            }
            trackedX = x
            trackedY = y
        }

        var activeStyle: CellStyle? = nil
        var activeHyperlink: String? = nil

        let w = current.width
        let h = current.height
        let curCells = current.cells
        var prevCells = previous?.cells

        // Hardware DECSTBM scroll-region optimization: detect full-width vertical row shifts (alternate screen only)
        if !inlineMode, useScrollRegionOptimization, !sizeChanged, var shiftedPrev = prevCells, h >= 6, w > 0 {
            if let scrollOp = Self.detectVerticalScrollRegion(previous: shiftedPrev, current: curCells, width: w, height: h) {
                // Reset SGR before scrolling so blanked rows inherit default attributes
                out.append("\u{1B}[0m")
                // Set scrolling region (1-indexed inclusive)
                out.append("\u{1B}[\(scrollOp.top + 1);\(scrollOp.bottom + 1)r")
                if scrollOp.delta > 0 {
                    // Content scrolled UP by `delta` rows (CSI <n> S)
                    out.append("\u{1B}[\(scrollOp.top + 1);1H\u{1B}[\(scrollOp.delta)S")
                    for y in scrollOp.top...(scrollOp.bottom - scrollOp.delta) {
                        let dst = y * w
                        let src = (y + scrollOp.delta) * w
                        shiftedPrev[dst..<(dst + w)] = shiftedPrev[src..<(src + w)]
                    }
                    for y in (scrollOp.bottom - scrollOp.delta + 1)...scrollOp.bottom {
                        let dst = y * w
                        for x in 0..<w { shiftedPrev[dst + x] = .empty }
                    }
                } else {
                    // Content scrolled DOWN by `-delta` rows (CSI <n> T)
                    let shift = -scrollOp.delta
                    out.append("\u{1B}[\(scrollOp.top + 1);1H\u{1B}[\(shift)T")
                    for y in stride(from: scrollOp.bottom, through: scrollOp.top + shift, by: -1) {
                        let dst = y * w
                        let src = (y - shift) * w
                        shiftedPrev[dst..<(dst + w)] = shiftedPrev[src..<(src + w)]
                    }
                    for y in scrollOp.top..<(scrollOp.top + shift) {
                        let dst = y * w
                        for x in 0..<w { shiftedPrev[dst + x] = .empty }
                    }
                }
                // Reset scroll region to full screen
                out.append("\u{1B}[r")
                prevCells = shiftedPrev
                trackedX = -1
                trackedY = -1
            }
        }

        for y in 0..<h {
            let rowBase = y * w
            for x in 0..<w {
                let idx = rowBase + x
                let cell = curCells[idx]

                // Continuation cells are already covered by the 2-column glyph emitted at (x - 1, y)
                if cell.isContinuation {
                    continue
                }

                if !sizeChanged, let prevCells, prevCells[idx] == cell {
                    continue
                }

                // Move cursor if not already at (x, y)
                if trackedX != x || trackedY != y {
                    appendCursorMove(toX: x, y: y)
                }

                // Update OSC-8 hyperlink state if changed
                if activeHyperlink != cell.hyperlink {
                    if let url = cell.hyperlink, !url.isEmpty {
                        out.append("\u{1B}]8;;\(url)\u{1B}\\")
                    } else {
                        out.append("\u{1B}]8;;\u{1B}\\")
                    }
                    activeHyperlink = cell.hyperlink
                }

                // Update SGR style if changed (direct append without temporary String allocation)
                var sgrStyle = cell.style
                sgrStyle.hyperlink = nil
                if colorCapability != .trueColor {
                    sgrStyle.fg = sgrStyle.fg.degraded(to: colorCapability)
                    sgrStyle.bg = sgrStyle.bg.degraded(to: colorCapability)
                    if let uColor = sgrStyle.underlineColor {
                        sgrStyle.underlineColor = uColor.degraded(to: colorCapability)
                    }
                }
                if activeStyle != sgrStyle {
                    Self.appendSGRSequence(from: activeStyle, to: sgrStyle, into: &out)
                    activeStyle = sgrStyle
                }

                out.append(cell.symbol)

                let isWide = (x + 1 < w && curCells[idx + 1].isContinuation)
                if isWide || Self.requiresCursorReanchor(cell.symbol) {
                    // Force an explicit cursor reposition after any wide emoji, symbol, or multi-scalar grapheme
                    // so terminal-specific glyph width differences can never shift subsequent text or borders on the same row.
                    trackedX = -1
                    if !inlineMode {
                        trackedY = -1
                    }
                } else {
                    trackedX = x + 1
                    trackedY = y
                }
            }
        }

        // Close any active OSC-8 hyperlink at the end of the frame
        if activeHyperlink != nil {
            out.append("\u{1B}]8;;\u{1B}\\")
        }

        // Reset SGR attributes at the end of the frame
        if activeStyle != nil {
            out.append("\u{1B}[0m")
        }

        // Emit native terminal graphics placements with Kitty ID caching and deletion of unmounted images
        let prevPlacements = previous?.graphicsPlacements ?? []
        let currentKittyIDs = Set(current.graphicsPlacements.compactMap(\.kittyImageID))
        let prevKittyIDs = Set(prevPlacements.compactMap(\.kittyImageID))

        // Delete Kitty images that were visible in the previous frame but are no longer present
        for removedID in prevKittyIDs.subtracting(currentKittyIDs) {
            let wasTmux = prevPlacements.first(where: { $0.kittyImageID == removedID })?.isTmux ?? false
            out.append(PixelBitmap.encodeKittyDeleteSequence(imageID: removedID, isTmux: wasTmux))
        }

        let prevPlacementSet = Set(prevPlacements)
        for placement in current.graphicsPlacements {
            if !sizeChanged && prevPlacementSet.contains(placement) {
                continue // Identical placement already on screen; skip redundant transmission
            }
            if placement.origin.x >= 0, placement.origin.x < current.width,
               placement.origin.y >= 0, placement.origin.y < current.height {
                appendCursorMove(toX: placement.origin.x, y: placement.origin.y)
                if !sizeChanged,
                   let id = placement.kittyImageID,
                   prevKittyIDs.contains(id),
                   let placeSeq = placement.kittyPlaceSequence {
                    // Reuse already-transmitted Kitty image ID with lightweight placement command
                    out.append(placeSeq)
                } else {
                    out.append(placement.sequence)
                }
                if !inlineMode {
                    trackedX = -1
                    trackedY = -1
                } else {
                    trackedX = -1
                }
            }
        }

        // Emit optional OSC 2 terminal window title if changed
        if let title = current.windowTitle, title != previous?.windowTitle {
            out.append(TerminalCapabilities.encodeWindowTitleSequence(title))
        }

        // Emit optional OSC 9;4 terminal progress state if changed
        if let progress = current.terminalProgress, progress != previous?.terminalProgress {
            out.append(progress.ansiSequence)
        }

        // Emit any queued OSC-52 clipboard write/read sequence
        if let osc52 = pendingOSC52 {
            out.append(osc52)
        }

        // Emit any queued desktop notification (OSC 9 / OSC 99 / OSC 777)
        if let notif = pendingNotification {
            out.append(notif)
        }

        // Position and show hardware cursor if an active input requested one
        if let cursor = current.cursorPosition,
           cursor.x >= 0, cursor.x < current.width,
           cursor.y >= 0, cursor.y < current.height {
            if let shape = current.cursorShape, shape != previous?.cursorShape {
                out.append(shape.ansiSequence)
            }
            appendCursorMove(toX: cursor.x, y: cursor.y)
            out.append("\u{1B}[?25h")
        } else if inlineMode {
            // Always return cursor to inline origin (0, 0) when hidden so the next frame has a known anchor
            appendCursorMove(toX: 0, y: 0)
        }

        if useSynchronizedOutput {
            out.append("\u{1B}[?2026l")
        }

        return out
    }

    private struct ScrollRegionOp {
        let top: Int
        let bottom: Int
        let delta: Int // > 0 means content moved UP (CSI S), < 0 means content moved DOWN (CSI T)
    }

    /// Detects if a contiguous full-width vertical band shifted up or down by `delta` rows between frames.
    private static func detectVerticalScrollRegion(
        previous: [Cell],
        current: [Cell],
        width w: Int,
        height h: Int
    ) -> ScrollRegionOp? {
        // Compute quick per-row hashes to compare rows in O(1)
        func rowMatches(_ prevRow: Int, _ curRow: Int) -> Bool {
            let pBase = prevRow * w
            let cBase = curRow * w
            for x in 0..<w {
                if previous[pBase + x] != current[cBase + x] { return false }
            }
            return true
        }

        // Find first and last rows that changed
        var firstChanged = -1
        var lastChanged = -1
        for y in 0..<h {
            if !rowMatches(y, y) {
                if firstChanged == -1 { firstChanged = y }
                lastChanged = y
            }
        }

        let bandHeight = lastChanged - firstChanged + 1
        guard firstChanged >= 0, bandHeight >= 5 else { return nil }

        let maxDelta = min(bandHeight / 2, 12)
        var bestOp: ScrollRegionOp? = nil
        var bestMatches = 0

        for shift in 1...maxDelta {
            // Check scroll UP (current[y] == previous[y + shift])
            var upMatches = 0
            for y in firstChanged...(lastChanged - shift) {
                if rowMatches(y + shift, y) { upMatches += 1 }
            }
            if upMatches > bestMatches {
                bestMatches = upMatches
                bestOp = ScrollRegionOp(top: firstChanged, bottom: lastChanged, delta: shift)
            }

            // Check scroll DOWN (current[y] == previous[y - shift])
            var downMatches = 0
            for y in (firstChanged + shift)...lastChanged {
                if rowMatches(y - shift, y) { downMatches += 1 }
            }
            if downMatches > bestMatches {
                bestMatches = downMatches
                bestOp = ScrollRegionOp(top: firstChanged, bottom: lastChanged, delta: -shift)
            }
        }

        // Require at least 4 matching shifted rows and >= 55% of the movable band
        guard let op = bestOp, bestMatches >= 4 else { return nil }
        let movableRows = bandHeight - abs(op.delta)
        guard movableRows > 0, bestMatches * 100 >= movableRows * 55 else { return nil }
        return op
    }

    /// Returns `true` if `symbol` is a non-ASCII symbol or multi-scalar sequence outside standard 1-column Box Drawing / Block / Braille ranges.
    @inline(__always)
    private static func requiresCursorReanchor(_ symbol: String) -> Bool {
        if symbol.utf8.count == 1 { return false }
        let scalars = symbol.unicodeScalars
        if scalars.count > 1 { return true }
        guard let v = scalars.first?.value else { return false }
        // Standard 1-column Box Drawing (0x2500..0x257F), Block Elements (0x2580..0x259F), and Braille (0x2800..0x28FF)
        if (v >= 0x2500 && v <= 0x259F) || (v >= 0x2800 && v <= 0x28FF) {
            return false
        }
        return v >= 0x2000
    }

    /// Generates a minimal SGR escape sequence transitioning from `previous` to `target` style.
    public static func sgrSequence(from previous: CellStyle?, to target: CellStyle) -> String {
        var seq = ""
        seq.reserveCapacity(24)
        appendSGRSequence(from: previous, to: target, into: &seq)
        return seq
    }

    /// Appends a minimal SGR escape sequence transitioning from `previous` to `target` directly into `out`.
    public static func appendSGRSequence(from previous: CellStyle?, to target: CellStyle, into out: inout String) {
        // Fast delta path: if previous style had the exact same modifiers & underline styling and only fg/bg changed
        if let prev = previous,
           prev.modifiers == target.modifiers,
           prev.underlineStyle == target.underlineStyle,
           prev.underlineColor == target.underlineColor {
            let fgChanged = (prev.fg != target.fg)
            let bgChanged = (prev.bg != target.bg)
            if fgChanged || bgChanged {
                out.append("\u{1B}[")
                if fgChanged {
                    out.append(target.fg.ansiSGRCode(isBackground: false))
                }
                if bgChanged {
                    if fgChanged { out.append(";") }
                    out.append(target.bg.ansiSGRCode(isBackground: true))
                }
                out.append("m")
                return
            }
        }

        out.append("\u{1B}[0")
        let mods = target.modifiers
        if !mods.isEmpty || target.underlineStyle != nil {
            if mods.contains(.bold)          { out.append(";1") }
            if mods.contains(.dim)           { out.append(";2") }
            if mods.contains(.italic)        { out.append(";3") }
            if let uStyle = target.underlineStyle {
                out.append(";")
                out.append(uStyle.ansiSGRCode)
            } else if mods.contains(.underlined) {
                out.append(";4")
            }
            if mods.contains(.slowBlink)     { out.append(";5") }
            if mods.contains(.rapidBlink)    { out.append(";6") }
            if mods.contains(.reversed)      { out.append(";7") }
            if mods.contains(.hidden)        { out.append(";8") }
            if mods.contains(.strikethrough) { out.append(";9") }
        }

        if let uColor = target.underlineColor {
            out.append(";")
            out.append(uColor.ansiUnderlineColorSGRCode())
        }

        if target.fg != .default {
            out.append(";")
            out.append(target.fg.ansiSGRCode(isBackground: false))
        }
        if target.bg != .default {
            out.append(";")
            out.append(target.bg.ansiSGRCode(isBackground: true))
        }
        out.append("m")
    }
}
