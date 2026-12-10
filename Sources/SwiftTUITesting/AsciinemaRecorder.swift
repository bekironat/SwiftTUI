import Foundation
import SwiftTUI

// MARK: - Asciinema v2 (.cast) Session Recorder

/// Records `SwiftTUI` `Buffer` frames into a standard **Asciinema v2** (`.cast`) NDJSON recording
/// for deterministic demos, CI artifacts, and documentation playback.
public final class AsciinemaRecorder {
    public let width: Int
    public let height: Int
    public let title: String?
    public private(set) var events: [(time: Double, data: String)] = []

    private let diffRenderer: DiffRenderer
    private var previousBuffer: Buffer?
    private var currentTime: Double = 0

    public init(
        width: Int,
        height: Int,
        title: String? = nil,
        colorCapability: ColorCapability = .trueColor
    ) {
        self.width = max(1, width)
        self.height = max(1, height)
        self.title = title
        self.diffRenderer = DiffRenderer(
            useSynchronizedOutput: false,
            colorCapability: colorCapability,
            useScrollRegionOptimization: false
        )
    }

    /// Captures a rendered `Buffer` at `elapsedSeconds` (or advances by `delay` seconds from the previous frame).
    public func record(buffer: Buffer, delay: Double = 0.0) {
        currentTime += max(0.0, delay)
        let ansi = diffRenderer.render(previous: previousBuffer, current: buffer)
        previousBuffer = buffer
        if !ansi.isEmpty {
            events.append((time: currentTime, data: ansi))
        }
    }

    /// Exports the recorded session as an Asciinema v2 (`.cast`) NDJSON string.
    public func exportCastV2() -> String {
        var headerParts = [
            "\"version\": 2",
            "\"width\": \(width)",
            "\"height\": \(height)",
            "\"timestamp\": \(Int(Date().timeIntervalSince1970))"
        ]
        if let title {
            headerParts.append("\"title\": \(jsonEscape(title))")
        }
        var lines: [String] = ["{\(headerParts.joined(separator: ", "))}"]
        for ev in events {
            let tStr = String(format: "%.6f", ev.time)
            lines.append("[\(tStr), \"o\", \(jsonEscape(ev.data))]")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Writes the Asciinema v2 `.cast` recording to `url`.
    public func write(to url: URL) throws {
        try exportCastV2().write(to: url, atomically: true, encoding: .utf8)
    }

    private func jsonEscape(_ s: String) -> String {
        var out = "\""
        out.reserveCapacity(s.utf8.count + 16)
        for scalar in s.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x00..<0x20:
                out.append(String(format: "\\u%04x", scalar.value))
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
        return out
    }
}
