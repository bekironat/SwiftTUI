import Foundation

// MARK: - StreamTerminalBackend (Zero-Dependency Adapter for SSH, WebSocket/xterm.js, and Custom Streams)

/// Generic byte-stream `TerminalBackend` that decouples SwiftTUI from local POSIX TTYs,
/// allowing apps to be served over **SSH** (e.g. `swift-nio-ssh`), **WebSockets / xterm.js**, or custom I/O channels.
public final class StreamTerminalBackend: TerminalBackend, @unchecked Sendable {
    private let lock = NSLock()
    private let writeHandler: @Sendable ([UInt8]) -> Void
    private let inputParser = ANSIInputParser()
    private let diffRenderer: DiffRenderer
    private let enableMouse: Bool
    public let viewportMode: ViewportMode
    public let capabilities: TerminalCapabilities

    private var currentSize: Size
    private var previousBuffer: Buffer?
    private var pendingEvents: [TerminalEvent] = []
    private let semaphore = DispatchSemaphore(value: 0)

    public init(
        initialSize: Size = Size(width: 80, height: 24),
        enableMouse: Bool = true,
        viewportMode: ViewportMode = .alternateScreen,
        capabilities: TerminalCapabilities = TerminalCapabilities(),
        writeHandler: @escaping @Sendable ([UInt8]) -> Void
    ) {
        self.currentSize = initialSize
        self.enableMouse = enableMouse
        self.viewportMode = viewportMode
        self.capabilities = capabilities
        self.writeHandler = writeHandler
        self.diffRenderer = DiffRenderer(
            useSynchronizedOutput: capabilities.supportsSynchronizedOutput,
            colorCapability: capabilities.colorCapability,
            inlineMode: viewportMode.isInline
        )
    }

    public func setup() throws {
        var initSeq = viewportMode.isInline
            ? "\u{1B}[?25l\u{1B}[?2004h\u{1B}[?1004h"
            : "\u{1B}[?1049h\u{1B}[?25l\u{1B}[?2004h\u{1B}[?1004h\u{1B}[2J\u{1B}[H"
        if enableMouse {
            initSeq += "\u{1B}[?1000h\u{1B}[?1002h\u{1B}[?1006h"
        }
        writeHandler(Array(initSeq.utf8))
    }

    public func teardown() {
        let resetSeq = viewportMode.isInline
            ? "\u{1B}[0m\u{1B}[?2004l\u{1B}[?1004l\u{1B}[?1006l\u{1B}[?1002l\u{1B}[?1000l\u{1B}[?25h\n"
            : "\u{1B}[0m\u{1B}[?2004l\u{1B}[?1004l\u{1B}[?1006l\u{1B}[?1002l\u{1B}[?1000l\u{1B}[?25h\u{1B}[?1049l"
        writeHandler(Array(resetSeq.utf8))
        lock.lock()
        previousBuffer = nil
        lock.unlock()
    }

    public func size() -> Size {
        lock.lock()
        defer { lock.unlock() }
        return currentSize
    }

    public func flush(_ buffer: Buffer) {
        lock.lock()
        let prev = previousBuffer
        previousBuffer = buffer
        lock.unlock()

        let ansi = diffRenderer.render(previous: prev, current: buffer)
        if !ansi.isEmpty {
            writeHandler(Array(ansi.utf8))
        }
    }

    public func writeAboveViewport(_ text: String) {
        guard viewportMode.isInline else { return }
        let normalized = text.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n"
        writeHandler(Array(normalized.utf8))
        lock.lock()
        previousBuffer = nil
        lock.unlock()
    }

    public func wakeUp() {
        semaphore.signal()
    }

    /// Feeds raw VT/ANSI input bytes received from the remote SSH/WebSocket peer into the event queue.
    public func pushInput(_ bytes: [UInt8]) {
        let parsed = inputParser.parse(bytes)
        guard !parsed.isEmpty else { return }
        lock.lock()
        pendingEvents.append(contentsOf: parsed)
        lock.unlock()
        semaphore.signal()
    }

    /// Notifies the backend that the remote client resized its terminal (e.g. SSH `window-change` or xterm.js `resize`).
    public func notifyResize(width: Int, height: Int) {
        let newSz = Size(width: max(1, width), height: max(1, height))
        lock.lock()
        currentSize = newSz
        previousBuffer = nil
        pendingEvents.append(.resize(width: newSz.width, height: newSz.height))
        lock.unlock()
        semaphore.signal()
    }

    public func pollEvents(timeoutMs: Int) -> [TerminalEvent] {
        lock.lock()
        if !pendingEvents.isEmpty {
            let evs = pendingEvents
            pendingEvents.removeAll(keepingCapacity: true)
            lock.unlock()
            return evs
        }
        lock.unlock()

        if timeoutMs > 0 {
            _ = semaphore.wait(timeout: .now() + .milliseconds(timeoutMs))
        }

        lock.lock()
        let evs = pendingEvents
        pendingEvents.removeAll(keepingCapacity: true)
        lock.unlock()
        return evs
    }
}
