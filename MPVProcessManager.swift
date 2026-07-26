import Foundation
import AppKit
import Darwin

struct MPVLaunchFailure: Error, Equatable, Sendable {
    let title: String
    let message: String
    let details: String?
}

@MainActor
final class MPVLaunchSession {
    private enum Phase {
        case initialized
        case observing
        case succeeded
        case failed
        case cancelled

        var isTerminal: Bool {
            switch self {
            case .succeeded, .failed, .cancelled:
                return true
            case .initialized, .observing:
                return false
            }
        }
    }

    private enum IPCRequestID {
        static let fileFormatProbe = 1
        static let idleStateProbe = 2
    }

    private enum IPCProtocol {
        // MPV's normal JSON messages are only a few kilobytes. One mebibyte
        // leaves ample room for future fields while preventing an unterminated
        // or corrupt message from growing memory without bound.
        static let maximumMessageSize = 1_048_576
    }

    private enum IPCEvent: Sendable {
        case fileLoaded
        case idleBeforeLoad
        case loadFailed(String?)
        case monitoringFailed(String)
    }

    private let process: Process
    private let ipcDirectoryURL: URL
    private let ipcURL: URL
    private let targetDescription: String
    private let onReady: @MainActor @Sendable () -> Void
    private let onFailure: @MainActor @Sendable (MPVLaunchFailure) -> Void

    private var phase = Phase.initialized
    private var didLoadFile = false
    private var didSeeWindow = false
    private var didConnectToIPC = false
    private var ipcFailureReason: String?
    private var activeIPCDescriptor: Int32?
    private var ipcTask: Task<Void, Never>?
    private var windowTask: Task<Void, Never>?
    private var readinessFallbackTask: Task<Void, Never>?
    private var ipcStartupTimeoutTask: Task<Void, Never>?

    var processIdentifier: Int32 {
        process.processIdentifier
    }

    init(
        executableURL: URL,
        target: String,
        environment: [String: String],
        onReady: @MainActor @escaping @Sendable () -> Void,
        onFailure: @MainActor @escaping @Sendable (MPVLaunchFailure) -> Void
    ) throws {
        self.targetDescription = target
        self.onReady = onReady
        self.onFailure = onFailure

        let ipcURLs = try Self.createPrivateIPCURLs()
        ipcDirectoryURL = ipcURLs.directory
        ipcURL = ipcURLs.socket

        process = Process()
        process.executableURL = executableURL
        process.arguments = [
            "--input-ipc-server=\(ipcURL.path)",
            "--",
            target
        ]
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }

    private nonisolated static func createPrivateIPCURLs() throws -> (
        directory: URL,
        socket: URL
    ) {
        let directoryPath = "/tmp/mpvl-\(geteuid())-\(UUID().uuidString)"
        guard Darwin.mkdir(directoryPath, mode_t(0o700)) == 0 else {
            throw ipcSetupError(
                code: errno,
                description: "The launcher could not create its private MPV control directory."
            )
        }

        guard Darwin.chmod(directoryPath, mode_t(0o700)) == 0 else {
            let errorCode = errno
            Darwin.rmdir(directoryPath)
            throw ipcSetupError(
                code: errorCode,
                description: "The launcher could not secure its private MPV control directory."
            )
        }

        var directoryInfo = stat()
        guard Darwin.lstat(directoryPath, &directoryInfo) == 0 else {
            let errorCode = errno
            Darwin.rmdir(directoryPath)
            throw ipcSetupError(
                code: errorCode,
                description: "The launcher could not verify its private MPV control directory."
            )
        }
        guard directoryInfo.st_uid == geteuid(),
              (directoryInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              (directoryInfo.st_mode & mode_t(0o077)) == 0 else {
            Darwin.rmdir(directoryPath)
            throw ipcSetupError(
                code: EACCES,
                description: "The launcher could not verify its private MPV control directory."
            )
        }

        let socketPath = "\(directoryPath)/ipc.sock"
        let socketAddress = sockaddr_un()
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: socketAddress.sun_path) else {
            Darwin.rmdir(directoryPath)
            throw ipcSetupError(
                code: ENAMETOOLONG,
                description: "The private MPV control socket path is too long."
            )
        }

        return (
            URL(fileURLWithPath: directoryPath, isDirectory: true),
            URL(fileURLWithPath: socketPath)
        )
    }

    private nonisolated static func ipcSetupError(
        code: Int32,
        description: String
    ) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }

    func start() throws {
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            Task { @MainActor [weak self] in
                self?.processDidTerminate(status: status)
            }
        }

        do {
            try process.run()
        } catch {
            cleanupIPCFile()
            throw error
        }

        phase = .observing
        watchIPCEvents()
        scheduleIPCStartupTimeout()
    }

    func cancel() {
        guard !phase.isTerminal else { return }
        phase = .cancelled
        stopObserving()
        if process.isRunning {
            process.terminate()
        }
        cleanupIPCFile()
    }

    private func watchForMPVWindow() {
        guard windowTask == nil else { return }
        windowTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.phase == .observing else { return }
                if self.hasVisibleWindow(processIdentifier: self.process.processIdentifier) {
                    self.recordWindowSeen()
                    return
                }
                do {
                    try await Task.sleep(nanoseconds: 100_000_000)
                } catch {
                    return
                }
            }
        }
    }

    private func watchIPCEvents() {
        let ipcPath = ipcURL.path
        ipcTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await Self.runIPCWatcher(for: self, ipcPath: ipcPath)
        }
    }

    private nonisolated static func runIPCWatcher(
        for session: MPVLaunchSession,
        ipcPath: String
    ) async {
        while !Task.isCancelled, await session.shouldContinueWatching {
            guard Darwin.access(ipcPath, F_OK) == 0,
                  let descriptor = connectToIPCSocket(at: ipcPath) else {
                guard await pauseBeforeIPCRetry() else { return }
                continue
            }

            guard await session.registerIPCDescriptor(descriptor) else {
                Darwin.close(descriptor)
                return
            }

            guard sendMonitoringRequests(to: descriptor) else {
                await session.unregisterIPCDescriptor(descriptor)
                Darwin.close(descriptor)
                guard await pauseBeforeIPCRetry() else { return }
                continue
            }

            await session.recordIPCConnected()
            await readIPCEvents(from: descriptor, session: session)
            await session.unregisterIPCDescriptor(descriptor)
            Darwin.close(descriptor)
        }
    }

    private nonisolated static func pauseBeforeIPCRetry() async -> Bool {
        do {
            try await Task.sleep(nanoseconds: 10_000_000)
            return true
        } catch {
            return false
        }
    }

    private func registerIPCDescriptor(_ descriptor: Int32) -> Bool {
        guard phase == .observing else { return false }
        activeIPCDescriptor = descriptor
        return true
    }

    private func unregisterIPCDescriptor(_ descriptor: Int32) {
        if activeIPCDescriptor == descriptor {
            activeIPCDescriptor = nil
        }
    }

    private func recordIPCConnected() {
        guard phase == .observing else { return }
        didConnectToIPC = true
        ipcStartupTimeoutTask?.cancel()
        ipcStartupTimeoutTask = nil
    }

    private nonisolated static func sendMonitoringRequests(
        to descriptor: Int32
    ) -> Bool {
        // The target is passed directly to MPV. These probes recover the current
        // state if a very fast load or failure completed before IPC connected.
        let requests: [[String: Any]] = [
            [
                "command": ["get_property", "file-format"],
                "request_id": IPCRequestID.fileFormatProbe
            ],
            [
                "command": ["get_property", "idle-active"],
                "request_id": IPCRequestID.idleStateProbe
            ]
        ]

        for request in requests {
            guard sendIPCMessage(request, to: descriptor) else {
                return false
            }
        }

        return true
    }

    private nonisolated static func sendIPCMessage(
        _ message: [String: Any],
        to descriptor: Int32
    ) -> Bool {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else {
            return false
        }
        data.append(0x0A)

        return data.withUnsafeBytes { bytes -> Bool in
            guard let baseAddress = bytes.baseAddress else { return false }
            var sent = 0
            while sent < bytes.count {
                let result = Darwin.write(
                    descriptor,
                    baseAddress.advanced(by: sent),
                    bytes.count - sent
                )
                if result < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                guard result > 0 else { return false }
                sent += result
            }
            return true
        }
    }

    private func scheduleIPCStartupTimeout() {
        ipcStartupTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch {
                return
            }
            guard let self,
                  self.phase == .observing,
                  !self.didConnectToIPC else {
                return
            }
            self.recordIPCFailure(
                "MPV did not create its control socket, so the launcher could not observe the target opening."
            )
        }
    }

    private var shouldContinueWatching: Bool {
        phase == .observing && process.isRunning
    }

    private nonisolated static func connectToIPCSocket(
        at path: String
    ) -> Int32? {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }

        var noSignal: Int32 = 1
        guard setsockopt(
            descriptor,
            SOL_SOCKET,
            SO_NOSIGPIPE,
            &noSignal,
            socklen_t(MemoryLayout.size(ofValue: noSignal))
        ) == 0 else {
            Darwin.close(descriptor)
            return nil
        }

        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)

        let maximumPathLength = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < maximumPathLength else {
            Darwin.close(descriptor)
            return nil
        }

        path.withCString { source in
            withUnsafeMutableBytes(of: &address.sun_path) { destination in
                destination.initializeMemory(as: UInt8.self, repeating: 0)
                destination.baseAddress?.copyMemory(
                    from: source,
                    byteCount: path.utf8.count
                )
            }
        }

        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(
                    descriptor,
                    $0,
                    socklen_t(MemoryLayout<sockaddr_un>.size)
                )
            }
        }

        guard result == 0 else {
            Darwin.close(descriptor)
            return nil
        }
        return descriptor
    }

    private nonisolated static func readIPCEvents(
        from descriptor: Int32,
        session: MPVLaunchSession
    ) async {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)

        while !Task.isCancelled, await session.shouldContinueWatching {
            let byteCount = buffer.withUnsafeMutableBytes {
                Darwin.read(descriptor, $0.baseAddress, $0.count)
            }
            if byteCount < 0, errno == EINTR {
                continue
            }
            guard byteCount > 0 else { return }
            pending.append(buffer, count: byteCount)

            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending.prefix(upTo: newline)
                guard line.count <= IPCProtocol.maximumMessageSize else {
                    await session.handleIPCEvent(.monitoringFailed(
                        "MPV’s control socket sent an oversized message."
                    ))
                    return
                }
                pending.removeSubrange(...newline)
                if let event = parseIPCEvent(Data(line)) {
                    await session.handleIPCEvent(event)
                }
            }

            guard pending.count <= IPCProtocol.maximumMessageSize else {
                await session.handleIPCEvent(.monitoringFailed(
                    "MPV’s control socket sent an oversized unterminated message."
                ))
                return
            }
        }
    }

    private nonisolated static func parseIPCEvent(_ data: Data) -> IPCEvent? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data),
            let event = object as? [String: Any]
        else {
            return nil
        }

        if event["request_id"] as? Int == IPCRequestID.fileFormatProbe {
            if event["error"] as? String == "success" {
                return .fileLoaded
            }
            return nil
        }

        if event["request_id"] as? Int == IPCRequestID.idleStateProbe {
            if event["error"] as? String == "success",
               event["data"] as? Bool == true {
                return .idleBeforeLoad
            }
            return nil
        }

        if event["event"] as? String == "file-loaded" {
            return .fileLoaded
        } else if event["event"] as? String == "end-file",
                  event["reason"] as? String == "error" {
            return .loadFailed(event["file_error"] as? String)
        }
        return nil
    }

    private func handleIPCEvent(_ event: IPCEvent) {
        guard phase == .observing else { return }
        switch event {
        case .fileLoaded:
            recordFileLoaded()
        case .idleBeforeLoad:
            recordIdleBeforeLoad()
        case .loadFailed(let reason):
            recordIPCFailure(reason)
        case .monitoringFailed(let reason):
            recordIPCFailure(reason)
        }
    }

    private func recordIdleBeforeLoad() {
        if phase == .observing, !didLoadFile, ipcFailureReason == nil {
            recordIPCFailure("MPV returned to idle before it finished loading the target.")
        }
    }

    private func recordIPCFailure(_ reason: String?) {
        guard phase == .observing, ipcFailureReason == nil else { return }
        ipcFailureReason = reason ?? "MPV reported an error while loading the target."

        // Configurations using idle=yes can keep MPV alive after a failed load.
        // Terminating here guarantees the user sees the error instead of an
        // indefinite loading screen.
        if process.isRunning {
            process.terminate()
        }
    }

    private func recordFileLoaded() {
        guard phase == .observing else { return }
        didLoadFile = true
        if didSeeWindow {
            finishSuccessfully()
            return
        }

        // Window enumeration inspects the system-wide on-screen window list.
        // Delay it until MPV confirms the file loaded so slow targets do not
        // trigger needless polling throughout their entire load.
        watchForMPVWindow()

        // Audio-only targets and user configurations using --force-window=no may
        // never create a window. A file-loaded event is still definitive proof
        // that MPV accepted the target, so do not leave the launcher stuck.
        guard readinessFallbackTask == nil else { return }
        readinessFallbackTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 750_000_000)
            } catch {
                return
            }
            self?.finishSuccessfully()
        }
    }

    private func recordWindowSeen() {
        guard phase == .observing else { return }
        didSeeWindow = true
        if didLoadFile {
            finishSuccessfully()
        }
    }

    private func finishSuccessfully() {
        guard phase == .observing else { return }
        phase = .succeeded
        stopObserving()
        cleanupIPCFile()
        onReady()
    }

    private func processDidTerminate(status: Int32) {
        guard !phase.isTerminal else { return }
        phase = .failed
        let eventFailureReason = ipcFailureReason
        stopObserving()
        cleanupIPCFile()

        let failureMessage: String
        if eventFailureReason != nil {
            failureMessage = "MPV reported that it could not load “\(targetDescription)”."
        } else if status == 0 {
            failureMessage = "MPV closed before it finished opening “\(targetDescription)”."
        } else {
            failureMessage = "MPV rejected “\(targetDescription)” and exited with status \(status)."
        }
        let failure = MPVLaunchFailure(
            title: "MPV Couldn’t Open This Target",
            message: failureMessage,
            details: eventFailureReason
        )
        onFailure(failure)
    }

    private func stopObserving() {
        windowTask?.cancel()
        windowTask = nil
        readinessFallbackTask?.cancel()
        readinessFallbackTask = nil
        ipcStartupTimeoutTask?.cancel()
        ipcStartupTimeoutTask = nil
        ipcTask?.cancel()
        ipcTask = nil

        if let descriptor = activeIPCDescriptor {
            activeIPCDescriptor = nil
            Darwin.shutdown(descriptor, SHUT_RDWR)
        }
    }

    private func cleanupIPCFile() {
        Darwin.unlink(ipcURL.path)
        Darwin.rmdir(ipcDirectoryURL.path)
    }

    private func hasVisibleWindow(processIdentifier: Int32) -> Bool {
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }

        return windows.contains { window in
            guard
                let ownerPID = window[kCGWindowOwnerPID as String] as? Int,
                ownerPID == Int(processIdentifier),
                let layer = window[kCGWindowLayer as String] as? Int,
                layer == 0,
                let bounds = window[kCGWindowBounds as String] as? [String: Any],
                let width = bounds["Width"] as? Double,
                let height = bounds["Height"] as? Double
            else {
                return false
            }
            return width > 1 && height > 1
        }
    }

}

@MainActor
enum MPVProcessManager {
    private static let lastTargetKey = "lastMPVLaunchTarget"

    static var canReopenLastLaunch: Bool {
        guard let target = UserDefaults.standard.string(forKey: lastTargetKey) else {
            return false
        }
        return !target.isEmpty
    }

    static var lastLaunchTarget: String? {
        guard let target = UserDefaults.standard.string(forKey: lastTargetKey),
              !target.isEmpty else {
            return nil
        }
        return target
    }

    static func findMPVURL() -> URL? {
        let fileManager = FileManager.default
        let candidates = [
            "/opt/homebrew/bin/mpv",
            "/usr/local/bin/mpv",
            "/usr/bin/mpv",
            NSString(string: "~/.homebrew/bin/mpv").expandingTildeInPath
        ]

        let pathCandidates = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { String($0) + "/mpv" }

        return (candidates + pathCandidates).first { path in
            fileManager.isExecutableFile(atPath: path)
        }.map(URL.init(fileURLWithPath:))
    }

    static func resolveTarget(_ target: String) -> String {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("file://"), let fileURL = URL(string: trimmed) {
            return resolveTarget(fileURL.path)
        }
        if trimmed.lowercased().hasSuffix(".webloc") {
            let fileURL = URL(fileURLWithPath: trimmed)
            if let plist = NSDictionary(contentsOf: fileURL),
               let actualURL = plist["URL"] as? String {
                return actualURL.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return trimmed
    }

    static func validatedTarget(_ target: String) -> Result<String, MPVLaunchFailure> {
        var resolved = resolveTarget(target)
        guard !resolved.isEmpty else {
            return .failure(MPVLaunchFailure(
                title: "Nothing to Open",
                message: "Enter a URL or choose a media file.",
                details: nil
            ))
        }

        if resolved.hasPrefix("~/") {
            resolved = NSString(string: resolved).expandingTildeInPath
        }

        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: resolved) {
            guard fileManager.isReadableFile(atPath: resolved) else {
                return .failure(MPVLaunchFailure(
                    title: "File Isn’t Readable",
                    message: "MPV Launcher doesn’t have permission to read “\(resolved)”.",
                    details: "Check the file’s permissions and try again."
                ))
            }
            return .success(resolved)
        }

        if resolved.hasPrefix("/") || resolved.hasPrefix("./") || resolved.hasPrefix("../") {
            return .failure(MPVLaunchFailure(
                title: "File Not Found",
                message: "The selected file no longer exists.",
                details: resolved
            ))
        }

        guard let components = URLComponents(string: resolved),
              let scheme = components.scheme,
              !scheme.isEmpty else {
            return .failure(MPVLaunchFailure(
                title: "Invalid URL",
                message: "“\(resolved)” isn’t a complete URL.",
                details: "Include a scheme, such as https://."
            ))
        }

        let schemesRequiringHost = ["http", "https", "ftp", "ftps", "rtmp", "rtsp"]
        if schemesRequiringHost.contains(scheme.lowercased()),
           components.host?.isEmpty != false {
            return .failure(MPVLaunchFailure(
                title: "Invalid URL",
                message: "The URL is missing a valid host name.",
                details: resolved
            ))
        }

        guard URL(string: resolved) != nil else {
            return .failure(MPVLaunchFailure(
                title: "Invalid URL",
                message: "The URL contains characters that aren’t valid in a URL.",
                details: resolved
            ))
        }

        return .success(resolved)
    }

    static func launch(
        target: String,
        remember: Bool = true,
        onReady: @MainActor @escaping @Sendable () -> Void,
        onFailure: @MainActor @escaping @Sendable (MPVLaunchFailure) -> Void
    ) -> MPVLaunchSession? {
        let resolved: String
        switch validatedTarget(target) {
        case .success(let target):
            resolved = target
        case .failure(let failure):
            onFailure(failure)
            return nil
        }

        guard let mpvURL = findMPVURL() else {
            onFailure(MPVLaunchFailure(
                title: "MPV Not Found",
                message: "MPV Launcher couldn’t find the mpv executable.",
                details: "Install mpv in /opt/homebrew/bin or /usr/local/bin, or add it to PATH."
            ))
            return nil
        }

        var environment = ProcessInfo.processInfo.environment
        let currentPath = environment["PATH"] ?? ""
        environment["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:\(currentPath)"

        do {
            let session = try MPVLaunchSession(
                executableURL: mpvURL,
                target: resolved,
                environment: environment,
                onReady: {
                    if remember {
                        UserDefaults.standard.set(resolved, forKey: lastTargetKey)
                    }
                    onReady()
                },
                onFailure: onFailure
            )
            try session.start()
            return session
        } catch {
            onFailure(MPVLaunchFailure(
                title: "MPV Couldn’t Start",
                message: "The mpv process could not be launched.",
                details: error.localizedDescription
            ))
            return nil
        }
    }
}
