import Foundation
import Darwin

/// The launcher's end of mpv's control connection, plus a pipe that wakes a
/// reader blocked waiting for it. mpv quits when the connection closes, so it
/// also holds a copy of this end; the launcher can exit without stopping it.
/// Never shut the socket down: that would close mpv's copy too.
final class MPVControlChannel: @unchecked Sendable {
    static let childDescriptorNumber: Int32 = 3

    let descriptor: Int32
    let childDescriptor: Int32
    private let wakeReader: Int32
    private let wakeWriter: Int32
    private let lock = NSLock()
    private var childCopyIsOpen = true
    private let blockingQueue = DispatchQueue(label: "MPVLauncher.control-connection")

    /// Runs a call that can wait on the connection on this channel's own
    /// thread. Swift's cooperative pool has about one thread per CPU core, so
    /// a waiting reader there can stall every other task on a small machine.
    func performBlocking<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            blockingQueue.async { continuation.resume(returning: body()) }
        }
    }

    init() throws {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw Self.setupError(errno) }
        var wake: [Int32] = [-1, -1]
        guard pipe(&wake) == 0 else {
            let code = errno
            pair.forEach { Darwin.close($0) }
            throw Self.setupError(code)
        }
        var noSignal: Int32 = 1
        let configured = (pair + wake).allSatisfy { fcntl($0, F_SETFD, FD_CLOEXEC) == 0 }
            && fcntl(wake[1], F_SETFL, O_NONBLOCK) == 0
            && setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                          socklen_t(MemoryLayout.size(ofValue: noSignal))) == 0
        guard configured else {
            let code = errno
            (pair + wake).forEach { Darwin.close($0) }
            throw Self.setupError(code)
        }
        descriptor = pair[0]
        childDescriptor = pair[1]
        wakeReader = wake[0]
        wakeWriter = wake[1]
    }

    deinit {
        closeChildCopy()
        [descriptor, wakeReader, wakeWriter].forEach { Darwin.close($0) }
    }

    /// The parent's copy of mpv's end must close after spawning, or mpv's exit
    /// would never reach the reader as end-of-file.
    func closeChildCopy() {
        lock.lock()
        defer { lock.unlock() }
        guard childCopyIsOpen else { return }
        childCopyIsOpen = false
        Darwin.close(childDescriptor)
    }

    /// Ends any current or later wait. The wake stays pending once sent.
    func wake() {
        var byte: UInt8 = 1
        _ = Darwin.write(wakeWriter, &byte, 1)
    }

    /// Waits for data. Returns nil once woken or on error, and no bytes at
    /// end-of-file. Call it only through performBlocking.
    func receive(maximumCount: Int) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: maximumCount)
        while waitUntilReady(events: Int16(POLLIN)) {
            let count = buffer.withUnsafeMutableBytes {
                Darwin.recv(descriptor, $0.baseAddress, $0.count, MSG_DONTWAIT)
            }
            if count >= 0 { return Array(buffer.prefix(count)) }
            guard errno == EINTR || errno == EAGAIN else { return nil }
        }
        return nil
    }

    /// Writes all of `data`, unless the connection fails or a wake arrives.
    /// Call it only through performBlocking.
    func send(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return true }
            var sent = 0
            while sent < bytes.count {
                guard waitUntilReady(events: Int16(POLLOUT)) else { return false }
                let result = Darwin.send(descriptor, base + sent, bytes.count - sent, MSG_DONTWAIT)
                if result > 0 { sent += result; continue }
                if result < 0, errno == EINTR || errno == EAGAIN { continue }
                return false
            }
            return true
        }
    }

    /// Writes what fits now. Used on the main actor, which must never block.
    func sendWithoutWaiting(_ data: Data) {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            _ = Darwin.send(descriptor, base, bytes.count, MSG_DONTWAIT)
        }
    }

    private func waitUntilReady(events: Int16) -> Bool {
        var descriptors = [
            pollfd(fd: descriptor, events: events, revents: 0),
            pollfd(fd: wakeReader, events: Int16(POLLIN), revents: 0)
        ]
        while true {
            let result = poll(&descriptors, 2, -1)
            if result < 0, errno == EINTR { continue }
            guard result > 0, descriptors[1].revents == 0 else { return false }
            // A hang-up still lets recv report end-of-file.
            return descriptors[0].revents & Int16(POLLNVAL) == 0
        }
    }

    private static func setupError(_ code: Int32) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: "mpv Launcher couldn’t prepare its connection to mpv."]
        )
    }
}
