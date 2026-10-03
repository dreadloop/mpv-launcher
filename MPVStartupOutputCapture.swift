import Foundation
import Darwin

/// Best-effort startup output capture with no disk storage and no reader lifetime
/// requirement. The child's socket is nonblocking and suppresses SIGPIPE:
/// excess output can be dropped, and writes after handoff fail harmlessly.
final class MPVStartupOutputCapture: @unchecked Sendable {
    static let tailByteLimit = 16_384
    private static let socketBufferSize: Int32 = 65_536
    private static let drainByteLimit = 262_144

    let writer: FileHandle
    private let reader: Int32
    private let queue = DispatchQueue(label: "MPVLauncher.startup-output")
    private let queueKey = DispatchSpecificKey<Bool>()
    // Accessed only on queue. Cancellation closes reader on that same queue.
    private var source: DispatchSourceRead?
    private var tail = Data()
    private var stopped = false

    init() throws {
        var descriptors: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &descriptors) == 0 else {
            throw Self.setupError()
        }
        do {
            for descriptor in descriptors {
                let flags = fcntl(descriptor, F_GETFL)
                guard flags >= 0,
                      fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0,
                      fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0 else {
                    throw Self.setupError()
                }
            }
            var enabled: Int32 = 1
            guard setsockopt(
                descriptors[1], SOL_SOCKET, SO_NOSIGPIPE,
                &enabled, socklen_t(MemoryLayout.size(ofValue: enabled))
            ) == 0 else { throw Self.setupError() }
            var bufferSize = Self.socketBufferSize
            guard setsockopt(
                descriptors[1], SOL_SOCKET, SO_SNDBUF,
                &bufferSize, socklen_t(MemoryLayout.size(ofValue: bufferSize))
            ) == 0 else { throw Self.setupError() }
        } catch {
            descriptors.forEach { Darwin.close($0) }
            throw error
        }
        reader = descriptors[0]
        writer = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true)
        let source = DispatchSource.makeReadSource(fileDescriptor: reader, queue: queue)
        self.source = source
        source.setEventHandler { [weak self] in self?.drain() }
        let reader = reader
        source.setCancelHandler { Darwin.close(reader) }
        queue.setSpecific(key: queueKey, value: true)
        source.resume()
    }

    deinit { stop() }

    /// The child has its own descriptor after Process.run. Drop the parent's
    /// copy so child exit produces EOF, even while its session is retained.
    func closeParentWriter() {
        try? writer.close()
    }

    func snapshot() -> String? {
        queue.sync {
            if !stopped { drain() }
            return Self.displayText(tail)
        }
    }

    func stop() {
        if DispatchQueue.getSpecific(key: queueKey) == true {
            stopOnQueue()
        } else {
            queue.sync { stopOnQueue() }
        }
        closeParentWriter()
    }

    private func stopOnQueue() {
        stopped = true
        source?.cancel()
        source = nil
        tail.removeAll()
    }

    private func drain() {
        guard !stopped else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        var remaining = Self.drainByteLimit
        // Bound each turn even if a child continuously floods the socket.
        while remaining > 0 {
            let count = Darwin.read(reader, &buffer, min(buffer.count, remaining))
            if count < 0, errno == EINTR { continue }
            if count == 0 {
                source?.cancel()
                source = nil
                stopped = true
                return
            }
            guard count > 0 else { return }
            remaining -= count
            tail.append(contentsOf: buffer.prefix(count))
            if tail.count > Self.tailByteLimit {
                tail.removeFirst(tail.count - Self.tailByteLimit)
            }
        }
    }

    static func displayText(_ data: Data) -> String? {
        var bytes = data.suffix(tailByteLimit)
        while let first = bytes.first, first & 0xC0 == 0x80 {
            bytes = bytes.dropFirst()
        }
        var text = String(decoding: bytes, as: UTF8.self)
        while let last = text.last, last == "\u{FFFD}" || last.isWhitespace {
            text.removeLast()
        }
        // Invalid input bytes can expand to three-byte replacement scalars.
        // Keep the rendered UTF-8 text within the same bound as the byte tail.
        if text.utf8.count > tailByteLimit {
            var suffix = text.utf8.suffix(tailByteLimit)
            while let first = suffix.first, first & 0xC0 == 0x80 {
                suffix = suffix.dropFirst()
            }
            text = String(decoding: suffix, as: UTF8.self)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil : text
    }

    private static func setupError() -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(errno),
            userInfo: [NSLocalizedDescriptionKey:
                "The launcher could not prepare mpv’s bounded startup output capture."]
        )
    }
}
