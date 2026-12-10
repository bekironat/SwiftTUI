import Foundation

// MARK: - 1. KeyChord & Declarative Keybinding Registry

/// Represents either a single key combination (e.g. `Ctrl+P`) or a multi-key chord sequence (e.g. `g g`, `Ctrl+K Ctrl+C`).
public struct KeyChord: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let sequence: [KeyEvent]

    public init(_ key: KeyCode, modifiers: KeyModifiers = []) {
        self.sequence = [KeyEvent(key, modifiers: modifiers)]
    }

    public init(sequence: [KeyEvent]) {
        self.sequence = sequence.isEmpty ? [KeyEvent(.null)] : sequence
    }

    /// Convenience for a character chord (e.g. `KeyChord.char("q")`).
    public static func char(_ ch: Character, modifiers: KeyModifiers = []) -> KeyChord {
        KeyChord(.char(ch), modifiers: modifiers)
    }

    /// Convenience for a `Ctrl+<char>` chord.
    public static func ctrl(_ ch: Character) -> KeyChord {
        KeyChord(.char(Character(ch.lowercased())), modifiers: [.control])
    }

    /// Convenience for a multi-character chord sequence (e.g. `KeyChord.sequence("g", "g")`).
    public static func sequence(_ chars: Character...) -> KeyChord {
        KeyChord(sequence: chars.map { KeyEvent(.char($0)) })
    }

    /// Chains another key onto this chord (e.g. `KeyChord.ctrl("k").then(.ctrl("c"))`).
    public func then(_ next: KeyEvent) -> KeyChord {
        KeyChord(sequence: sequence + [next])
    }

    /// Human-readable display label for `ShortcutBar` / `Footer` (e.g. `"Ctrl+K Ctrl+C"` or `"g g"`).
    public var description: String {
        sequence.map(\.description).joined(separator: " ")
    }
}

/// Discoverable keybinding entry registered by `.keyBinding(_:label:action:)`.
@MainActor
public struct KeyBindingEntry {
    public let chord: KeyChord
    public let label: String
    public let action: @MainActor () -> Void

    public init(chord: KeyChord, label: String, action: @escaping @MainActor () -> Void) {
        self.chord = chord
        self.label = label
        self.action = action
    }
}

/// Stateful matcher for multi-key chord sequences (e.g. `g g`, `Ctrl+K Ctrl+C`) with timeout reset.
@MainActor
public final class KeyChordMatcher {
    public enum MatchResult {
        case none
        case pendingPrefix(String)
        case matched(KeyBindingEntry)
    }

    public var chordTimeout: TimeInterval = 1.0
    public private(set) var pendingKeys: [KeyEvent] = []
    private var lastKeyTime: TimeInterval = 0

    public init() {}

    /// Display string of the currently buffered chord prefix (e.g. `"Ctrl+K ..."`), or `nil` if idle.
    public var pendingDescription: String? {
        guard !pendingKeys.isEmpty else { return nil }
        return pendingKeys.map(\.description).joined(separator: " ") + " …"
    }

    public func reset() {
        pendingKeys.removeAll(keepingCapacity: true)
    }

    /// Evaluates `event` against `bindings`, advancing or completing any multi-key chord prefix.
    public func process(
        _ event: KeyEvent,
        against bindings: [KeyBindingEntry],
        now: TimeInterval = Date().timeIntervalSinceReferenceDate
    ) -> MatchResult {
        guard !bindings.isEmpty else {
            reset()
            return .none
        }

        if !pendingKeys.isEmpty && (now - lastKeyTime) > chordTimeout {
            pendingKeys.removeAll(keepingCapacity: true)
        }

        let candidate = pendingKeys + [event]

        // Exact match check (reverse order so innermost views take precedence)
        for entry in bindings.reversed() {
            if sequencesMatch(candidate, entry.chord.sequence) {
                reset()
                return .matched(entry)
            }
        }

        // Prefix check for multi-key chords
        let hasPrefix = bindings.contains { entry in
            entry.chord.sequence.count > candidate.count &&
            sequencesMatch(candidate, Array(entry.chord.sequence.prefix(candidate.count)))
        }
        if hasPrefix {
            pendingKeys = candidate
            lastKeyTime = now
            return .pendingPrefix(pendingDescription ?? "")
        }

        // If a pending chord failed to complete, retry `event` as a fresh 1-key chord
        if !pendingKeys.isEmpty {
            pendingKeys.removeAll(keepingCapacity: true)
            for entry in bindings.reversed() where entry.chord.sequence.count == 1 {
                if sequencesMatch([event], entry.chord.sequence) {
                    return .matched(entry)
                }
            }
        }

        return .none
    }

    private func sequencesMatch(_ a: [KeyEvent], _ b: [KeyEvent]) -> Bool {
        guard a.count == b.count else { return false }
        for (lhs, rhs) in zip(a, b) {
            if lhs.modifiers != rhs.modifiers { return false }
            switch (lhs.key, rhs.key) {
            case (.char(let lc), .char(let rc)):
                if lhs.modifiers.contains(.control) || lhs.modifiers.contains(.alt) || lhs.modifiers.contains(.command) {
                    if lc.lowercased() != rc.lowercased() { return false }
                } else if lc != rc {
                    return false
                }
            default:
                if lhs.key != rhs.key { return false }
            }
        }
        return true
    }
}

// MARK: - 2. .keyBinding Modifier

public struct _KeyBindingModifier<Content: View>: View, _PrimitiveView {
    public typealias Body = Never
    public let content: Content
    public let chord: KeyChord
    public let label: String
    public let action: @MainActor () -> Void

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let childNodes = resolveView(content, context: context.appending("KeyBinding[\(chord.description)]"))
        let entry = KeyBindingEntry(chord: chord, label: label, action: action)
        return childNodes.map { node in
            RenderNode(
                id: "\(node.id).kb",
                layoutPriority: node.layoutPriority,
                isSpacer: node.isSpacer,
                minSpacerLength: node.minSpacerLength,
                flexibleAxes: node.flexibleAxes,
                measure: { node.sizeThatFits($0) },
                render: { rect, buffer, interactions in
                    interactions.registerKeyBinding(entry)
                    node.render(in: rect, buffer: &buffer, interactions: interactions)
                }
            )
        }
    }
}

extension View {
    /// Registers a discoverable single-key or multi-key chord binding that automatically appears in `ShortcutBar` / `Footer`.
    public func keyBinding(
        _ chord: KeyChord,
        label: String,
        action: @escaping @MainActor () -> Void
    ) -> some View {
        _KeyBindingModifier(content: self, chord: chord, label: label, action: action)
    }
}

// MARK: - 3. Contextual ShortcutBar / Footer Widget

/// Auto-generated bottom key-hint bar (analogous to Textual's `Footer` and Bubble Tea's `bubbles/help`)
/// displaying all registered `.keyBinding(...)` entries plus optional static hints, with mouse-click activation.
public struct ShortcutBar: View, _PrimitiveView {
    public typealias Body = Never
    public let extraItems: [(key: String, label: String)]

    public init(extraItems: [(key: String, label: String)] = []) {
        self.extraItems = extraItems
    }

    internal func _buildNodes(context: BuildContext) -> [RenderNode] {
        let theme = context.environment.theme
        let extras = extraItems
        let barPath = context.appending("ShortcutBar").path

        return [
            RenderNode(
                id: barPath,
                flexibleAxes: [.horizontal],
                measure: { proposal in
                    Size(width: proposal.width ?? 80, height: 1)
                },
                render: { rect, buffer, interactions in
                    guard !rect.isEmpty else { return }
                    // Defer rendering so bindings registered by sibling views earlier/later in the frame are all visible
                    buffer.addOverlay(zIndex: 10) { buf in
                        let bg = theme.surface
                        buf.fill(rect, symbol: " ", style: CellStyle(fg: theme.primary, bg: bg))
                        var curX = rect.minX + 1

                        if let pending = interactions.chordMatcher.pendingDescription {
                            let badge = " \(pending) "
                            buf.writeString(
                                x: curX,
                                y: rect.minY,
                                badge,
                                style: CellStyle(fg: .black, bg: theme.warning, modifiers: [.bold]),
                                maxWidth: max(0, rect.maxX - curX)
                            )
                            curX += UnicodeWidth.width(of: badge) + 1
                        }

                        var seenKeys: Set<String> = []
                        for binding in interactions.registeredKeyBindings {
                            let keyStr = binding.chord.description
                            guard seenKeys.insert(keyStr).inserted else { continue }
                            let keyBadge = " \(keyStr) "
                            let labelStr = " \(binding.label) "
                            let totalW = UnicodeWidth.width(of: keyBadge) + UnicodeWidth.width(of: labelStr)
                            if curX + totalW > rect.maxX { break }

                            let keyW = UnicodeWidth.width(of: keyBadge)
                            buf.writeString(
                                x: curX,
                                y: rect.minY,
                                keyBadge,
                                style: CellStyle(fg: .black, bg: theme.accent, modifiers: [.bold]),
                                maxWidth: keyW
                            )
                            buf.writeString(
                                x: curX + keyW,
                                y: rect.minY,
                                labelStr,
                                style: CellStyle(fg: theme.primary, bg: bg),
                                maxWidth: UnicodeWidth.width(of: labelStr)
                            )
                            let hitRect = Rect(x: curX, y: rect.minY, width: totalW, height: 1)
                            let action = binding.action
                            interactions.registerMouseTarget(rect: hitRect, zIndex: 12) { mouse in
                                if case .down(.left) = mouse.kind {
                                    action()
                                    return true
                                }
                                return false
                            }
                            curX += totalW + 1
                        }

                        for item in extras {
                            guard seenKeys.insert(item.key).inserted else { continue }
                            let keyBadge = " \(item.key) "
                            let labelStr = " \(item.label) "
                            let totalW = UnicodeWidth.width(of: keyBadge) + UnicodeWidth.width(of: labelStr)
                            if curX + totalW > rect.maxX { break }

                            let keyW = UnicodeWidth.width(of: keyBadge)
                            buf.writeString(
                                x: curX,
                                y: rect.minY,
                                keyBadge,
                                style: CellStyle(fg: .black, bg: theme.muted, modifiers: [.bold]),
                                maxWidth: keyW
                            )
                            buf.writeString(
                                x: curX + keyW,
                                y: rect.minY,
                                labelStr,
                                style: CellStyle(fg: theme.secondary, bg: bg),
                                maxWidth: UnicodeWidth.width(of: labelStr)
                            )
                            curX += totalW + 1
                        }
                    }
                }
            )
        ]
    }
}

/// Alias matching Textual's `Footer` naming.
public typealias Footer = ShortcutBar

// MARK: - 4. Optional Vim Modal Editing Engine

/// Text editing keybinding mode for `TextEditor`.
public enum EditorInputMode: Equatable, Hashable, Sendable {
    case standard
    case vim
}

/// Active Vim modal state.
public enum VimMode: String, Equatable, Hashable, Sendable {
    case normal = "NORMAL"
    case insert = "INSERT"
    case visual = "VISUAL"
}

private struct EditorInputModeKey: EnvironmentKey {
    static let defaultValue: EditorInputMode = .standard
}

extension EnvironmentValues {
    /// Active text editing keybinding mode (`.standard` or `.vim`).
    public var editorInputMode: EditorInputMode {
        get { self[EditorInputModeKey.self] }
        set { self[EditorInputModeKey.self] = newValue }
    }
}

extension View {
    /// Configures the text editing mode (`.standard` or `.vim`) for editors in this subtree.
    public func editorInputMode(_ mode: EditorInputMode) -> some View {
        environment(\.editorInputMode, mode)
    }
}

/// Stateful Vim Normal/Insert/Visual key interpreter operating on multi-line text and `(line, col)` cursors.
public struct VimModalController: Sendable {
    public var mode: VimMode = .normal
    public var yankRegister: String = ""
    private var pendingOperator: Character? = nil

    public init(mode: VimMode = .normal) {
        self.mode = mode
    }

    /// Processes a `KeyEvent` in Vim mode. Returns `true` if handled (suppressing standard character insertion).
    public mutating func handle(
        _ event: KeyEvent,
        lines: inout [String],
        cursorLine: inout Int,
        cursorCol: inout Int
    ) -> Bool {
        if lines.isEmpty { lines = [""] }
        cursorLine = max(0, min(lines.count - 1, cursorLine))
        cursorCol = max(0, min(lines[cursorLine].count, cursorCol))

        if mode == .insert {
            if event.key == .escape {
                mode = .normal
                pendingOperator = nil
                cursorCol = max(0, cursorCol - 1)
                return true
            }
            return false // Let standard TextEditor insert characters
        }

        // Normal & Visual modes
        guard event.modifiers.isEmpty else { return false }
        if event.key == .escape {
            mode = .normal
            pendingOperator = nil
            return true
        }

        guard case .char(let ch) = event.key else { return false }

        // Handle two-key operators: dd, yy, gg
        if let pending = pendingOperator {
            pendingOperator = nil
            if pending == "d" && ch == "d" {
                yankRegister = lines[cursorLine]
                if lines.count > 1 {
                    lines.remove(at: cursorLine)
                    cursorLine = min(cursorLine, lines.count - 1)
                } else {
                    lines[0] = ""
                }
                cursorCol = min(cursorCol, max(0, lines[cursorLine].count - 1))
                return true
            }
            if pending == "y" && ch == "y" {
                yankRegister = lines[cursorLine]
                return true
            }
            if pending == "g" && ch == "g" {
                cursorLine = 0
                cursorCol = 0
                return true
            }
            return true
        }

        switch ch {
        case "i":
            mode = .insert
            return true
        case "a":
            mode = .insert
            cursorCol = min(lines[cursorLine].count, cursorCol + 1)
            return true
        case "o":
            lines.insert("", at: cursorLine + 1)
            cursorLine += 1
            cursorCol = 0
            mode = .insert
            return true
        case "v":
            mode = (mode == .visual) ? .normal : .visual
            return true
        case "h":
            cursorCol = max(0, cursorCol - 1)
            return true
        case "l":
            cursorCol = min(max(0, lines[cursorLine].count - 1), cursorCol + 1)
            return true
        case "j":
            cursorLine = min(lines.count - 1, cursorLine + 1)
            cursorCol = min(cursorCol, max(0, lines[cursorLine].count - 1))
            return true
        case "k":
            cursorLine = max(0, cursorLine - 1)
            cursorCol = min(cursorCol, max(0, lines[cursorLine].count - 1))
            return true
        case "0":
            cursorCol = 0
            return true
        case "$":
            cursorCol = max(0, lines[cursorLine].count - 1)
            return true
        case "G":
            cursorLine = lines.count - 1
            cursorCol = 0
            return true
        case "x":
            var chars = Array(lines[cursorLine])
            if cursorCol < chars.count {
                chars.remove(at: cursorCol)
                lines[cursorLine] = String(chars)
                cursorCol = min(cursorCol, max(0, chars.count - 1))
            }
            return true
        case "p":
            if !yankRegister.isEmpty {
                lines.insert(yankRegister, at: cursorLine + 1)
                cursorLine += 1
                cursorCol = 0
            }
            return true
        case "d", "y", "g":
            pendingOperator = ch
            return true
        default:
            return true
        }
    }
}
