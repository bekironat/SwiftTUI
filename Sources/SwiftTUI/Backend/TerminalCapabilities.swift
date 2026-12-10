import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

// MARK: - Color Capability & Automatic Color Degradation

/// Detected or configured color depth of the host terminal emulator.
public enum ColorCapability: Int, Equatable, Hashable, Comparable, Sendable {
    /// No ANSI color codes emitted (e.g. `NO_COLOR` is set or `TERM=dumb`).
    case none = 0
    /// Standard 16 ANSI colors (`30-37`, `90-97`).
    case ansi16 = 1
    /// 256-color xterm indexed palette (`38;5;n`).
    case ansi256 = 2
    /// Full 24-bit TrueColor RGB (`38;2;r;g;b`).
    case trueColor = 3

    public static func < (lhs: ColorCapability, rhs: ColorCapability) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Hardware terminal cursor shape (`DECSCUSR` — `CSI <Ps> SP q`).
public enum CursorShape: Int, Equatable, Hashable, Sendable {
    case `default` = 0
    case blinkingBlock = 1
    case steadyBlock = 2
    case blinkingUnderline = 3
    case steadyUnderline = 4
    case blinkingBar = 5
    case steadyBar = 6

    /// Returns the ANSI `DECSCUSR` escape sequence for this cursor shape.
    public var ansiSequence: String {
        "\u{1B}[\(rawValue) q"
    }
}

/// Terminal taskbar/tab progress indicator state (`OSC 9;4` — supported by Windows Terminal, Ghostty, iTerm2, ConEmu, VTE).
public enum TerminalProgressState: Equatable, Hashable, Sendable {
    /// Hide / clear the progress bar (`OSC 9;4;0;0`).
    case hidden
    /// Normal progress percentage (`0...100`).
    case normal(Int)
    /// Error progress percentage (`0...100`).
    case error(Int)
    /// Indeterminate / pulsing progress indicator.
    case indeterminate
    /// Paused / warning progress percentage (`0...100`).
    case paused(Int)

    /// Returns the `OSC 9;4` escape sequence (`\e]9;4;<st>;<pr>\a`).
    public var ansiSequence: String {
        switch self {
        case .hidden:
            return "\u{1B}]9;4;0;0\u{07}"
        case .normal(let pct):
            return "\u{1B}]9;4;1;\(max(0, min(100, pct)))\u{07}"
        case .error(let pct):
            return "\u{1B}]9;4;2;\(max(0, min(100, pct)))\u{07}"
        case .indeterminate:
            return "\u{1B}]9;4;3;0\u{07}"
        case .paused(let pct):
            return "\u{1B}]9;4;4;\(max(0, min(100, pct)))\u{07}"
        }
    }
}

/// Terminal viewport rendering mode (full alternate screen vs. inline scrollback-preserving viewport).
public enum ViewportMode: Equatable, Hashable, Sendable {
    /// Standard full-screen alternate buffer (`CSI ? 1049 h`).
    case alternateScreen
    /// Fixed-height inline viewport of `height` rows rendered directly in the terminal's normal scrollback buffer.
    case inline(height: Int)
    /// Dynamically growing inline viewport that expands smoothly up to `maxHeight` rows as content grows.
    case inlineAuto(maxHeight: Int)

    /// Returns `true` for any inline scrollback-preserving viewport mode.
    public var isInline: Bool {
        switch self {
        case .alternateScreen: return false
        case .inline, .inlineAuto: return true
        }
    }
}

/// Desktop notification escape sequence protocol supported by modern terminal emulators.
public enum TerminalNotificationProtocol: String, Equatable, Hashable, Sendable {
    /// iTerm2 / ConEmu / Ghostty simple notification (`\e]9;<body>\a`).
    case osc9
    /// Kitty Desktop Notification Protocol (`\e]99;i=1:d=0:p=title;<title>\e\\\e]99;i=1:d=1:p=body;<body>\e\\`).
    case osc99
    /// rxvt-unicode / VTE / WezTerm / Ghostty notification (`\e]777;notify;<title>;<body>\a`).
    case osc777
    /// Automatically selects the best protocol for the host terminal.
    case auto
}

/// Shell integration semantic prompt markers (`OSC 133` — FinalTerm / iTerm2 / Ghostty / WezTerm / VS Code).
public enum ShellIntegrationMarker: Equatable, Hashable, Sendable {
    /// Prompt start (`OSC 133;A`).
    case promptStart
    /// Command input start (`OSC 133;B`).
    case commandStart
    /// Command execution start (`OSC 133;C`).
    case commandExecuted
    /// Command finished with optional exit status (`OSC 133;D;<exitCode>`).
    case commandFinished(exitCode: Int?)

    public var ansiSequence: String {
        switch self {
        case .promptStart:
            return "\u{1B}]133;A\u{07}"
        case .commandStart:
            return "\u{1B}]133;B\u{07}"
        case .commandExecuted:
            return "\u{1B}]133;C\u{07}"
        case .commandFinished(let code):
            if let code {
                return "\u{1B}]133;D;\(code)\u{07}"
            }
            return "\u{1B}]133;D\u{07}"
        }
    }
}

/// Thread-safe queue for emitting desktop notifications (`OSC 9` / `OSC 99` / `OSC 777`) on the next rendered frame.
public final class TerminalNotificationCenter: @unchecked Sendable {
    public static let shared = TerminalNotificationCenter()

    private let lock = NSLock()
    private var _pendingSequence: String?
    private var _lastNotification: (title: String, body: String)?

    public init() {}

    /// Most recent notification posted, useful for headless unit tests.
    public var lastNotification: (title: String, body: String)? {
        lock.lock()
        defer { lock.unlock() }
        return _lastNotification
    }

    /// Queues a desktop notification to be emitted on the next frame flush.
    public func post(
        title: String,
        body: String,
        protocol proto: TerminalNotificationProtocol = .auto,
        capabilities: TerminalCapabilities = .detect()
    ) {
        let resolved = (proto == .auto) ? capabilities.preferredNotificationProtocol : proto
        let seq = TerminalCapabilities.encodeNotificationSequence(title: title, body: body, protocol: resolved)
        lock.lock()
        _lastNotification = (title, body)
        _pendingSequence = seq
        lock.unlock()
    }

    /// Atomically drains any pending notification escape sequence for `DiffRenderer`.
    public func drainPendingSequence() -> String? {
        lock.lock()
        defer { lock.unlock() }
        let seq = _pendingSequence
        _pendingSequence = nil
        return seq
    }
}

/// Detected terminal emulator capabilities derived from standard environment variables (`NO_COLOR`, `COLORTERM`, `TERM`, `TERM_PROGRAM`, `KITTY_WINDOW_ID`, `WT_SESSION`).
public struct TerminalCapabilities: Equatable, Hashable, Sendable {
    public var colorCapability: ColorCapability
    public var supportsSynchronizedOutput: Bool
    public var supportsKittyKeyboard: Bool
    public var supportsOSC8Hyperlinks: Bool
    public var supportsOSC52Clipboard: Bool
    public var supportsStyledUnderlines: Bool
    public var preferredImageProtocol: TerminalImageProtocol
    public var supportsColorSchemeNotifications: Bool
    public var supportsGraphemeClustering: Bool
    public var supportsTextSizing: Bool
    public var preferredNotificationProtocol: TerminalNotificationProtocol

    public init(
        colorCapability: ColorCapability = .trueColor,
        supportsSynchronizedOutput: Bool = true,
        supportsKittyKeyboard: Bool = false,
        supportsOSC8Hyperlinks: Bool = true,
        supportsOSC52Clipboard: Bool = true,
        supportsStyledUnderlines: Bool = true,
        preferredImageProtocol: TerminalImageProtocol = .halfBlocks,
        supportsColorSchemeNotifications: Bool = false,
        supportsGraphemeClustering: Bool = false,
        supportsTextSizing: Bool = false,
        preferredNotificationProtocol: TerminalNotificationProtocol = .osc777
    ) {
        self.colorCapability = colorCapability
        self.supportsSynchronizedOutput = supportsSynchronizedOutput
        self.supportsKittyKeyboard = supportsKittyKeyboard
        self.supportsOSC8Hyperlinks = supportsOSC8Hyperlinks
        self.supportsOSC52Clipboard = supportsOSC52Clipboard
        self.supportsStyledUnderlines = supportsStyledUnderlines
        self.preferredImageProtocol = preferredImageProtocol
        self.supportsColorSchemeNotifications = supportsColorSchemeNotifications
        self.supportsGraphemeClustering = supportsGraphemeClustering
        self.supportsTextSizing = supportsTextSizing
        self.preferredNotificationProtocol = preferredNotificationProtocol
    }

    /// Automatically detects host terminal capabilities from environment variables.
    public static func detect(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> TerminalCapabilities {
        let term = (environment["TERM"] ?? "").lowercased()
        let colorTerm = (environment["COLORTERM"] ?? "").lowercased()
        let termProgram = environment["TERM_PROGRAM"] ?? ""
        let noColor = environment["NO_COLOR"]

        // 1. Color capability detection (respects https://no-color.org)
        let colorCap: ColorCapability
        if let noColor, !noColor.isEmpty {
            colorCap = .none
        } else if term == "dumb" {
            colorCap = .none
        } else if colorTerm == "truecolor" || colorTerm == "24bit" ||
                  environment["KITTY_WINDOW_ID"] != nil ||
                  environment["WT_SESSION"] != nil ||
                  termProgram == "iTerm.app" ||
                  termProgram == "WezTerm" ||
                  termProgram == "ghostty" ||
                  termProgram == "Alacritty" ||
                  termProgram == "vscode" ||
                  termProgram == "Hyper" ||
                  term == "xterm-kitty" ||
                  term == "xterm-ghostty" {
            colorCap = .trueColor
        } else if termProgram == "Apple_Terminal" || term.contains("256color") {
            colorCap = .ansi256
        } else {
            colorCap = .ansi16
        }

        // 2. Kitty keyboard protocol support
        let kittyKeyboard = (
            environment["KITTY_WINDOW_ID"] != nil ||
            term == "xterm-kitty" ||
            term == "xterm-ghostty" ||
            termProgram == "ghostty" ||
            termProgram == "WezTerm" ||
            termProgram == "Alacritty" ||
            termProgram == "iTerm.app"
        )

        // 3. Synchronized output (DECSET 2026)
        let syncOut = (term != "dumb" && termProgram != "Apple_Terminal")

        // 4. Styled/colored underlines (4:3, 58;...)
        let styledUnderlines = (
            colorCap == .trueColor &&
            termProgram != "Apple_Terminal"
        )

        // 5. Preferred graphics protocol
        let imgProto = Image.detectTerminalProtocol(environment: environment)

        // 6. Modern DEC/OSC protocols (CSI ? 2031 live theme, Mode 2027 grapheme clustering, OSC 66 text sizing, notifications)
        let isKitty = (environment["KITTY_WINDOW_ID"] != nil || term == "xterm-kitty")
        let isGhostty = (term == "xterm-ghostty" || termProgram == "ghostty")
        let isWezTerm = (termProgram == "WezTerm")
        let isITerm = (termProgram == "iTerm.app")
        let colorSchemeNotif = isKitty || isGhostty || isWezTerm || isITerm
        let graphemeMode = isKitty || isGhostty || isWezTerm
        let textSizing = isKitty || isGhostty
        let notifProto: TerminalNotificationProtocol = isKitty ? .osc99 : (isITerm ? .osc9 : .osc777)

        return TerminalCapabilities(
            colorCapability: colorCap,
            supportsSynchronizedOutput: syncOut,
            supportsKittyKeyboard: kittyKeyboard,
            supportsOSC8Hyperlinks: term != "dumb",
            supportsOSC52Clipboard: term != "dumb",
            supportsStyledUnderlines: styledUnderlines,
            preferredImageProtocol: imgProto,
            supportsColorSchemeNotifications: colorSchemeNotif,
            supportsGraphemeClustering: graphemeMode,
            supportsTextSizing: textSizing,
            preferredNotificationProtocol: notifProto
        )
    }

    /// Encodes a sanitized desktop notification sequence (`OSC 9`, `OSC 99`, or `OSC 777`).
    public static func encodeNotificationSequence(
        title: String,
        body: String,
        protocol proto: TerminalNotificationProtocol = .osc777
    ) -> String {
        let safeTitle = Cell.sanitizeURL(title).replacingOccurrences(of: ";", with: ":")
        let safeBody = Cell.sanitizeURL(body)
        switch proto {
        case .osc9:
            let msg = safeTitle.isEmpty ? safeBody : "\(safeTitle): \(safeBody)"
            return "\u{1B}]9;\(msg)\u{07}"
        case .osc99:
            if safeTitle.isEmpty {
                return "\u{1B}]99;i=1:d=1;\(safeBody)\u{1B}\\"
            }
            return "\u{1B}]99;i=1:d=0:p=title;\(safeTitle)\u{1B}\\\u{1B}]99;i=1:d=1:p=body;\(safeBody)\u{1B}\\"
        case .osc777, .auto:
            return "\u{1B}]777;notify;\(safeTitle);\(safeBody)\u{07}"
        }
    }

    /// Encodes a Kitty Text Sizing (`OSC 66`) escape sequence (`\e]66;s=<scale>;<text>\a`) for scaled headings on Kitty/Ghostty.
    /// `scale` is clamped to `1...7`.
    public static func encodeOSC66TextSizing(text: String, scale: Int = 2) -> String {
        let clampedScale = max(1, min(7, scale))
        let safeText = Cell.sanitizeURL(text)
        return "\u{1B}]66;s=\(clampedScale);\(safeText)\u{07}"
    }

    /// Encodes a sanitized OSC 2 terminal window title sequence (`\e]2;<title>\a`).
    public static func encodeWindowTitleSequence(_ title: String) -> String {
        let safe = Cell.sanitizeURL(title)
        return "\u{1B}]2;\(safe)\u{07}"
    }

    /// Parses an `OSC 11` terminal background color response (e.g. `\e]11;rgb:1e1e/1e1e/2e2e\e\\` or `\e]11;rgb:ffff/ffff/ffff\a`)
    /// into a `.light` or `.dark` `ColorScheme` using relative luminance (ITU-R BT.709).
    public static func parseOSC11ColorScheme(_ response: String) -> ColorScheme? {
        guard let rgbRange = response.range(of: "rgb:") else { return nil }
        let afterRGB = response[rgbRange.upperBound...]
        let cleaned = afterRGB.prefix { ch in
            ch.isHexDigit || ch == "/"
        }
        let parts = cleaned.split(separator: "/")
        guard parts.count == 3 else { return nil }

        func parseChannel(_ hex: Substring) -> Double? {
            guard !hex.isEmpty, let val = UInt32(hex, radix: 16) else { return nil }
            let maxVal: Double = pow(16.0, Double(hex.count)) - 1.0
            return maxVal > 0 ? (Double(val) / maxVal) : 0.0
        }

        guard let r = parseChannel(parts[0]),
              let g = parseChannel(parts[1]),
              let b = parseChannel(parts[2]) else {
            return nil
        }

        // Relative luminance (BT.709): >= 0.5 indicates a light terminal background
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return luminance >= 0.5 ? .light : .dark
    }

    /// Probes the host terminal's background color via `OSC 11;?` (`\e]11;?\a`) with a short non-blocking timeout
    /// to auto-detect `.light` vs. `.dark` mode. Falls back to `COLORFGBG` environment variable if unavailable.
    public static func detectColorScheme(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> ColorScheme {
        // Check COLORFGBG convention (e.g. "15;0" -> dark, "0;15" -> light)
        if let fgbg = environment["COLORFGBG"] {
            let parts = fgbg.split(separator: ";").compactMap { Int($0) }
            if let bg = parts.last {
                return (bg >= 7 && bg != 8) ? .light : .dark
            }
        }
        return .dark
    }

    /// Parses a Primary Device Attributes (`DA1`) response (e.g. `\e[?62;4;22c`) and returns `true` if Sixel graphics (`;4`) is supported.
    public static func parseDA1SupportsSixel(_ response: String) -> Bool {
        guard let start = response.range(of: "\u{1B}[?") else { return false }
        let tail = response[start.upperBound...]
        guard let endIdx = tail.firstIndex(of: "c") else { return false }
        let params = tail[..<endIdx].split(separator: ";").compactMap { Int($0) }
        return params.contains(4)
    }

    /// Parses an `XTVERSION` response (`\eP>|TerminalName 1.2.3\e\\`) and returns the terminal emulator name/version string.
    public static func parseXTVERSION(_ response: String) -> String? {
        guard let start = response.range(of: "\u{1B}P>|") else { return nil }
        let tail = response[start.upperBound...]
        if let st = tail.range(of: "\u{1B}\\") {
            return String(tail[..<st.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let bel = tail.firstIndex(of: "\u{07}") {
            return String(tail[..<bel]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    /// Parses an `OSC 10` (foreground) or `OSC 11` (background) `rgb:RRRR/GGGG/BBBB` response into a 24-bit `Color`.
    public static func parseOSCColor(_ response: String, oscCode: Int) -> Color? {
        let marker = "]\(oscCode);"
        guard let markerRange = response.range(of: marker) else { return nil }
        let afterMarker = response[markerRange.upperBound...]
        guard let rgbRange = afterMarker.range(of: "rgb:") else { return nil }
        let cleaned = afterMarker[rgbRange.upperBound...].prefix { $0.isHexDigit || $0 == "/" }
        let parts = cleaned.split(separator: "/")
        guard parts.count == 3 else { return nil }

        func toByte(_ hex: Substring) -> UInt8? {
            guard !hex.isEmpty, let val = UInt32(hex, radix: 16) else { return nil }
            let maxVal = pow(16.0, Double(hex.count)) - 1.0
            guard maxVal > 0 else { return nil }
            return UInt8(clamping: Int((Double(val) / maxVal * 255.0).rounded()))
        }

        guard let r = toByte(parts[0]), let g = toByte(parts[1]), let b = toByte(parts[2]) else { return nil }
        return .rgb(r, g, b)
    }

    /// Result of an active TTY capability probe (`OSC 10`, `OSC 11`, `DA1`, `XTVERSION`).
    public struct ProbeResult: Equatable, Sendable {
        public var colorScheme: ColorScheme
        public var foregroundColor: Color?
        public var backgroundColor: Color?
        public var supportsSixel: Bool
        public var terminalVersion: String?

        public init(
            colorScheme: ColorScheme = .dark,
            foregroundColor: Color? = nil,
            backgroundColor: Color? = nil,
            supportsSixel: Bool = false,
            terminalVersion: String? = nil
        ) {
            self.colorScheme = colorScheme
            self.foregroundColor = foregroundColor
            self.backgroundColor = backgroundColor
            self.supportsSixel = supportsSixel
            self.terminalVersion = terminalVersion
        }
    }

    /// Actively probes the connected TTY using `OSC 10;?`, `OSC 11;?`, `XTVERSION` (`CSI > 0 q`), and `DA1` (`CSI c`)
    /// with a short non-blocking timeout. Safe to call in non-TTY / CI environments (returns env-based defaults immediately).
    public static func probeTTY(timeoutMs: Int = 60) -> ProbeResult {
        var result = ProbeResult(colorScheme: detectColorScheme())
        #if canImport(Darwin) || canImport(Glibc)
        guard isatty(STDIN_FILENO) != 0 && isatty(STDOUT_FILENO) != 0 else {
            return result
        }
        var orig = termios()
        guard tcgetattr(STDIN_FILENO, &orig) == 0 else { return result }
        var raw = orig
        cfmakeraw(&raw)
        tcsetattr(STDIN_FILENO, TCSANOW, &raw)
        defer {
            tcsetattr(STDIN_FILENO, TCSANOW, &orig)
        }

        let query = "\u{1B}]10;?\u{07}\u{1B}]11;?\u{07}\u{1B}[>0q\u{1B}[c"
        _ = query.withCString { ptr in
            write(STDOUT_FILENO, ptr, strlen(ptr))
        }

        var collected: [UInt8] = []
        let deadline = Date().timeIntervalSinceReferenceDate + Double(max(10, timeoutMs)) / 1000.0
        while Date().timeIntervalSinceReferenceDate < deadline {
            let remainingMs = max(1, Int((deadline - Date().timeIntervalSinceReferenceDate) * 1000.0))
            var pfd = pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, Int32(remainingMs))
            if ready > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                var buf = [UInt8](repeating: 0, count: 1024)
                let n = read(STDIN_FILENO, &buf, buf.count)
                if n > 0 {
                    collected.append(contentsOf: buf[0..<n])
                    let str = String(decoding: collected, as: UTF8.self)
                    if str.contains("c") && str.contains("\u{1B}[?") {
                        break // DA1 was sent last; response complete
                    }
                }
            } else {
                break
            }
        }

        let response = String(decoding: collected, as: UTF8.self)
        if let scheme = parseOSC11ColorScheme(response) {
            result.colorScheme = scheme
        }
        result.foregroundColor = parseOSCColor(response, oscCode: 10)
        result.backgroundColor = parseOSCColor(response, oscCode: 11)
        result.supportsSixel = parseDA1SupportsSixel(response)
        result.terminalVersion = parseXTVERSION(response)
        #endif
        return result
    }
}

// MARK: - Color Degradation Helpers

extension Color {
    /// Quantizes this color to fit within `capability` (`.trueColor`, `.ansi256`, `.ansi16`, or `.none`).
    public func degraded(to capability: ColorCapability) -> Color {
        switch capability {
        case .none:
            return .default
        case .trueColor:
            return self
        case .ansi256:
            switch self {
            case .rgb(let r, let g, let b):
                return .indexed(Self.nearestANSI256Index(r: r, g: g, b: b))
            default:
                return self
            }
        case .ansi16:
            switch self {
            case .rgb(let r, let g, let b):
                return Self.nearestANSI16Color(r: r, g: g, b: b)
            case .indexed(let idx):
                let rgb = Self.rgbFromANSI256(idx)
                return Self.nearestANSI16Color(r: rgb.r, g: rgb.g, b: rgb.b)
            default:
                return self
            }
        }
    }

    /// Maps an xterm 256-color index (`0...255`) to its approximate 24-bit RGB components.
    public static func rgbFromANSI256(_ index: UInt8) -> (r: UInt8, g: UInt8, b: UInt8) {
        let i = Int(index)
        if i < 16 {
            let ansi16Palette: [(UInt8, UInt8, UInt8)] = [
                (0, 0, 0), (128, 0, 0), (0, 128, 0), (128, 128, 0),
                (0, 0, 128), (128, 0, 128), (0, 128, 128), (192, 192, 192),
                (128, 128, 128), (255, 0, 0), (0, 255, 0), (255, 255, 0),
                (0, 0, 255), (255, 0, 255), (0, 255, 255), (255, 255, 255)
            ]
            return ansi16Palette[i]
        } else if i < 232 {
            let cube = i - 16
            let rIdx = cube / 36
            let gIdx = (cube % 36) / 6
            let bIdx = cube % 6
            let levels: [UInt8] = [0, 95, 135, 175, 215, 255]
            return (levels[rIdx], levels[gIdx], levels[bIdx])
        } else {
            let gray = UInt8(8 + (i - 232) * 10)
            return (gray, gray, gray)
        }
    }

    /// Maps a 24-bit RGB triplet to the closest xterm-256 color index (comparing the 6x6x6 cube and 24-step grayscale ramp).
    public static func nearestANSI256Index(r: UInt8, g: UInt8, b: UInt8) -> UInt8 {
        let levels: [Int] = [0, 95, 135, 175, 215, 255]

        func nearestCubeLevel(_ v: UInt8) -> Int {
            let iv = Int(v)
            var bestIdx = 0
            var bestDist = Int.max
            for (idx, lv) in levels.enumerated() {
                let d = abs(iv - lv)
                if d < bestDist {
                    bestDist = d
                    bestIdx = idx
                }
            }
            return bestIdx
        }

        let rIdx = nearestCubeLevel(r)
        let gIdx = nearestCubeLevel(g)
        let bIdx = nearestCubeLevel(b)
        let cubeIndex = UInt8(16 + 36 * rIdx + 6 * gIdx + bIdx)

        let cr = levels[rIdx]
        let cg = levels[gIdx]
        let cb = levels[bIdx]
        let cubeDist = (Int(r) - cr) * (Int(r) - cr) + (Int(g) - cg) * (Int(g) - cg) + (Int(b) - cb) * (Int(b) - cb)

        // Compare with grayscale ramp (232...255 -> 8, 18, ..., 238)
        let avg = (Int(r) + Int(g) + Int(b)) / 3
        let grayStep = max(0, min(23, (avg - 8 + 5) / 10))
        let grayVal = 8 + grayStep * 10
        let grayDist = (Int(r) - grayVal) * (Int(r) - grayVal) + (Int(g) - grayVal) * (Int(g) - grayVal) + (Int(b) - grayVal) * (Int(b) - grayVal)

        return grayDist < cubeDist ? UInt8(232 + grayStep) : cubeIndex
    }

    /// Maps a 24-bit RGB triplet to the closest standard ANSI 16 color.
    public static func nearestANSI16Color(r: UInt8, g: UInt8, b: UInt8) -> Color {
        let candidates: [(Color, Int, Int, Int)] = [
            (.black, 0, 0, 0),
            (.red, 170, 0, 0),
            (.green, 0, 170, 0),
            (.yellow, 170, 170, 0),
            (.blue, 0, 0, 170),
            (.magenta, 170, 0, 170),
            (.cyan, 0, 170, 170),
            (.white, 170, 170, 170),
            (.brightBlack, 85, 85, 85),
            (.brightRed, 255, 85, 85),
            (.brightGreen, 85, 255, 85),
            (.brightYellow, 255, 255, 85),
            (.brightBlue, 85, 85, 255),
            (.brightMagenta, 255, 85, 255),
            (.brightCyan, 85, 255, 255),
            (.brightWhite, 255, 255, 255)
        ]

        var bestColor: Color = .white
        var bestDist = Int.max
        let ir = Int(r), ig = Int(g), ib = Int(b)
        for (color, cr, cg, cb) in candidates {
            let dr = ir - cr
            let dg = ig - cg
            let db = ib - cb
            let dist = dr * dr + dg * dg + db * db
            if dist < bestDist {
                bestDist = dist
                bestColor = color
            }
        }
        return bestColor
    }
}
