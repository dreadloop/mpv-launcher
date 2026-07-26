import Foundation
import AppKit
import Darwin

struct MPVLaunchFailure: Error, Equatable {
    let title: String
    let message: String
    let details: String?
}

final class MPVLaunchSession: @unchecked Sendable {
    private enum IPCRequestID {
        static let fileFormatProbe = 1
        static let idleStateProbe = 2
    }

    private let process: Process
    private let ipcURL: URL
    private let targetDescription: String
    private let onReady: () -> Void
    private let onFailure: (MPVLaunchFailure) -> Void

    private let lock = NSLock()
    private var isFinished = false
    private var isCancelled = false
    private var didLoadFile = false
    private var didSeeWindow = false
    private var didConnectToIPC = false
    private var ipcFailureReason: String?
    private var ipcFileDescriptor: Int32 = -1
    private var windowTimer: DispatchSourceTimer?
    private var readinessFallback: DispatchWorkItem?
    private var ipcStartupTimeout: DispatchWorkItem?

    var processIdentifier: Int32 {
        process.processIdentifier
    }

    init(
        executableURL: URL,
        target: String,
        environment: [String: String],
        onReady: @escaping () -> Void,
        onFailure: @escaping (MPVLaunchFailure) -> Void
    ) throws {
        self.targetDescription = target
        self.onReady = onReady
        self.onFailure = onFailure

        let sessionID = UUID().uuidString
        // sockaddr_un paths are limited to roughly 104 bytes on macOS. The
        // per-user temporary directory is often already long enough that adding
        // a UUID makes MPV reject the socket before launch observation begins.
        let shortSessionID = sessionID.prefix(12)
        ipcURL = URL(fileURLWithPath: "/tmp/mpvl-\(shortSessionID).sock")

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

    func start() throws {
        process.terminationHandler = { [weak self] process in
            self?.processDidTerminate(status: process.terminationStatus)
        }

        do {
            try process.run()
        } catch {
            cleanupIPCFile()
            throw error
        }

        watchForMPVWindow()
        watchIPCEvents()
        scheduleIPCStartupTimeout()
    }

    func cancel() {
        let descriptor: Int32
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        isCancelled = true
        descriptor = ipcFileDescriptor
        ipcFileDescriptor = -1
        lock.unlock()

        windowTimer?.cancel()
        readinessFallback?.cancel()
        ipcStartupTimeout?.cancel()
        if descriptor >= 0 {
            Darwin.shutdown(descriptor, SHUT_RDWR)
        }
        if process.isRunning {
            process.terminate()
        }
        cleanupIPCFile()
    }

    private func watchForMPVWindow() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            if self.hasVisibleWindow(processIdentifier: self.process.processIdentifier) {
                self.recordWindowSeen()
            }
        }
        windowTimer = timer
        timer.resume()
    }

    private func watchIPCEvents() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }

            while self.shouldContinueWatching {
                guard FileManager.default.fileExists(atPath: self.ipcURL.path),
                      let descriptor = self.connectToIPCSocket() else {
                    usleep(10_000)
                    continue
                }

                self.lock.lock()
                if self.isFinished {
                    self.lock.unlock()
                    Darwin.close(descriptor)
                    return
                }
                self.ipcFileDescriptor = descriptor
                self.lock.unlock()

                guard self.sendMonitoringRequests(to: descriptor) else {
                    self.closeIPCDescriptor(descriptor)
                    usleep(10_000)
                    continue
                }

                self.readIPCEvents(from: descriptor)
                self.closeIPCDescriptor(descriptor)
            }
        }
    }

    private func sendMonitoringRequests(to descriptor: Int32) -> Bool {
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

        lock.lock()
        didConnectToIPC = true
        lock.unlock()
        ipcStartupTimeout?.cancel()
        return true
    }

    private func sendIPCMessage(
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
        let timeout = DispatchWorkItem { [weak self] in
            guard let self else { return }

            self.lock.lock()
            let didConnect = self.didConnectToIPC
            let alreadyFinished = self.isFinished
            self.lock.unlock()

            guard !didConnect, !alreadyFinished else { return }
            self.recordIPCFailure(
                "MPV did not create its control socket, so the launcher could not observe the target opening."
            )
        }
        ipcStartupTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
    }

    private var shouldContinueWatching: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !isFinished && process.isRunning
    }

    private func connectToIPCSocket() -> Int32? {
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

        let path = ipcURL.path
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

    private func closeIPCDescriptor(_ descriptor: Int32) {
        lock.lock()
        if ipcFileDescriptor == descriptor {
            ipcFileDescriptor = -1
        }
        lock.unlock()
        Darwin.close(descriptor)
    }

    private func readIPCEvents(from descriptor: Int32) {
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)

        while shouldContinueWatching {
            let byteCount = buffer.withUnsafeMutableBytes {
                Darwin.read(descriptor, $0.baseAddress, $0.count)
            }
            guard byteCount > 0 else { return }
            pending.append(buffer, count: byteCount)

            while let newline = pending.firstIndex(of: 0x0A) {
                let line = pending.prefix(upTo: newline)
                pending.removeSubrange(...newline)
                handleIPCEvent(Data(line))
            }
        }
    }

    private func handleIPCEvent(_ data: Data) {
        guard
            let object = try? JSONSerialization.jsonObject(with: data),
            let event = object as? [String: Any]
        else {
            return
        }

        if event["request_id"] as? Int == IPCRequestID.fileFormatProbe {
            if event["error"] as? String == "success" {
                recordFileLoaded()
            }
            return
        }

        if event["request_id"] as? Int == IPCRequestID.idleStateProbe {
            if event["error"] as? String == "success",
               event["data"] as? Bool == true {
                recordIdleBeforeLoad()
            }
            return
        }

        if event["event"] as? String == "file-loaded" {
            recordFileLoaded()
        } else if event["event"] as? String == "end-file",
                  event["reason"] as? String == "error" {
            recordIPCFailure(event["file_error"] as? String)
        }
    }

    private func recordIdleBeforeLoad() {
        lock.lock()
        let shouldFail = !isFinished && !didLoadFile && ipcFailureReason == nil
        lock.unlock()

        if shouldFail {
            recordIPCFailure("MPV returned to idle before it finished loading the target.")
        }
    }

    private func recordIPCFailure(_ reason: String?) {
        lock.lock()
        guard !isFinished, ipcFailureReason == nil else {
            lock.unlock()
            return
        }
        ipcFailureReason = reason ?? "MPV reported an error while loading the target."
        lock.unlock()

        // Configurations using idle=yes can keep MPV alive after a failed load.
        // Terminating here guarantees the user sees the error instead of an
        // indefinite loading screen.
        if process.isRunning {
            process.terminate()
        }
    }

    private func recordFileLoaded() {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        didLoadFile = true
        let windowIsReady = didSeeWindow
        lock.unlock()

        if windowIsReady {
            finishSuccessfully()
            return
        }

        // Audio-only targets and user configurations using --force-window=no may
        // never create a window. A file-loaded event is still definitive proof
        // that MPV accepted the target, so do not leave the launcher stuck.
        let fallback = DispatchWorkItem { [weak self] in
            self?.finishSuccessfully()
        }
        readinessFallback = fallback
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(750), execute: fallback)
    }

    private func recordWindowSeen() {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        didSeeWindow = true
        let fileIsReady = didLoadFile
        lock.unlock()

        if fileIsReady {
            finishSuccessfully()
        }
    }

    private func finishSuccessfully() {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let descriptor = ipcFileDescriptor
        ipcFileDescriptor = -1
        lock.unlock()

        windowTimer?.cancel()
        readinessFallback?.cancel()
        ipcStartupTimeout?.cancel()
        if descriptor >= 0 {
            Darwin.shutdown(descriptor, SHUT_RDWR)
        }
        cleanupIPCFile()
        DispatchQueue.main.async(execute: onReady)
    }

    private func processDidTerminate(status: Int32) {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let wasCancelled = isCancelled
        let eventFailureReason = ipcFailureReason
        let descriptor = ipcFileDescriptor
        ipcFileDescriptor = -1
        lock.unlock()

        windowTimer?.cancel()
        readinessFallback?.cancel()
        ipcStartupTimeout?.cancel()
        if descriptor >= 0 {
            Darwin.shutdown(descriptor, SHUT_RDWR)
        }

        cleanupIPCFile()

        guard !wasCancelled else { return }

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
        DispatchQueue.main.async {
            self.onFailure(failure)
        }
    }

    private func cleanupIPCFile() {
        try? FileManager.default.removeItem(at: ipcURL)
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
        onReady: @escaping () -> Void,
        onFailure: @escaping (MPVLaunchFailure) -> Void
    ) -> MPVLaunchSession? {
        let resolved: String
        switch validatedTarget(target) {
        case .success(let target):
            resolved = target
        case .failure(let failure):
            DispatchQueue.main.async {
                onFailure(failure)
            }
            return nil
        }

        guard let mpvURL = findMPVURL() else {
            DispatchQueue.main.async {
                onFailure(MPVLaunchFailure(
                    title: "MPV Not Found",
                    message: "MPV Launcher couldn’t find the mpv executable.",
                    details: "Install mpv in /opt/homebrew/bin or /usr/local/bin, or add it to PATH."
                ))
            }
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
            DispatchQueue.main.async {
                onFailure(MPVLaunchFailure(
                    title: "MPV Couldn’t Start",
                    message: "The mpv process could not be launched.",
                    details: error.localizedDescription
                ))
            }
            return nil
        }
    }
}
