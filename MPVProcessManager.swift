import Foundation
import AppKit
import Darwin

struct MPVLaunchFailure: Error, Equatable, Sendable {
    let title: String
    let message: String
    let details: String?
}

struct MPVTemporaryResourceReaper {
    struct Metadata: Equatable, Sendable {
        let owner: uid_t
        let mode: mode_t
        let modificationDate: Date
    }

    struct Entry: Equatable, Sendable {
        let name: String
        let metadata: Metadata
    }

    static let defaultRootURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
    static let defaultMinimumAge: TimeInterval = 24 * 60 * 60

    nonisolated static func reapStaleResources(
        rootURL: URL = defaultRootURL,
        effectiveUserID: uid_t = geteuid(),
        now: Date = Date(),
        minimumAge: TimeInterval = defaultMinimumAge
    ) {
        let rootDescriptor = Darwin.open(
            rootURL.path,
            O_RDONLY | O_DIRECTORY | O_CLOEXEC
        )
        guard rootDescriptor >= 0 else { return }
        defer { Darwin.close(rootDescriptor) }

        guard let names = directoryEntryNames(descriptor: rootDescriptor) else {
            return
        }

        for name in names where isCandidateName(name, userID: effectiveUserID) {
            reapCandidate(
                named: name,
                in: rootDescriptor,
                effectiveUserID: effectiveUserID,
                now: now,
                minimumAge: minimumAge
            )
        }
    }

    nonisolated static func isEligible(
        directoryName: String,
        directoryMetadata: Metadata,
        entries: [Entry],
        effectiveUserID: uid_t,
        now: Date,
        minimumAge: TimeInterval
    ) -> Bool {
        guard isCandidateName(directoryName, userID: effectiveUserID),
              isOwnedPrivateDirectory(
                directoryMetadata,
                effectiveUserID: effectiveUserID
              ) else {
            return false
        }

        var seenNames = Set<String>()
        var newestModificationDate = directoryMetadata.modificationDate
        for entry in entries {
            guard seenNames.insert(entry.name).inserted,
                  entry.metadata.owner == effectiveUserID else {
                return false
            }

            guard entry.name == "ipc.sock",
                  fileType(entry.metadata.mode) == mode_t(S_IFSOCK) else {
                return false
            }
            newestModificationDate = max(
                newestModificationDate,
                entry.metadata.modificationDate
            )
        }

        return now.timeIntervalSince(newestModificationDate) > minimumAge
    }

    private nonisolated static func reapCandidate(
        named name: String,
        in rootDescriptor: Int32,
        effectiveUserID: uid_t,
        now: Date,
        minimumAge: TimeInterval
    ) {
        var pathMetadata = stat()
        guard Darwin.fstatat(
            rootDescriptor,
            name,
            &pathMetadata,
            AT_SYMLINK_NOFOLLOW
        ) == 0 else { return }

        let directoryDescriptor = Darwin.openat(
            rootDescriptor,
            name,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard directoryDescriptor >= 0 else { return }
        defer { Darwin.close(directoryDescriptor) }

        var openedMetadata = stat()
        guard Darwin.fstat(directoryDescriptor, &openedMetadata) == 0,
              pathMetadata.st_dev == openedMetadata.st_dev,
              pathMetadata.st_ino == openedMetadata.st_ino,
              let entryNames = directoryEntryNames(
                descriptor: directoryDescriptor
              ) else {
            return
        }

        var entries: [Entry] = []
        for entryName in entryNames {
            var entryMetadata = stat()
            guard Darwin.fstatat(
                directoryDescriptor,
                entryName,
                &entryMetadata,
                AT_SYMLINK_NOFOLLOW
            ) == 0 else {
                return
            }
            entries.append(Entry(
                name: entryName,
                metadata: metadata(from: entryMetadata)
            ))
        }

        guard isEligible(
            directoryName: name,
            directoryMetadata: metadata(from: openedMetadata),
            entries: entries,
            effectiveUserID: effectiveUserID,
            now: now,
            minimumAge: minimumAge
        ) else { return }

        for entry in entries {
            guard Darwin.unlinkat(
                directoryDescriptor,
                entry.name,
                0
            ) == 0 || errno == ENOENT else {
                return
            }
        }
        _ = Darwin.unlinkat(rootDescriptor, name, AT_REMOVEDIR)
    }

    private nonisolated static func directoryEntryNames(
        descriptor: Int32
    ) -> [String]? {
        let duplicatedDescriptor = Darwin.dup(descriptor)
        guard duplicatedDescriptor >= 0,
              let directory = Darwin.fdopendir(duplicatedDescriptor) else {
            if duplicatedDescriptor >= 0 {
                Darwin.close(duplicatedDescriptor)
            }
            return nil
        }
        defer { Darwin.closedir(directory) }

        var names: [String] = []
        errno = 0
        while let entry = Darwin.readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                    String(cString: $0)
                }
            }
            if name != "." && name != ".." {
                names.append(name)
            }
            errno = 0
        }
        return errno == 0 ? names : nil
    }

    private nonisolated static func isCandidateName(
        _ name: String,
        userID: uid_t
    ) -> Bool {
        let prefix = "mpvl-\(userID)-"
        guard name.hasPrefix(prefix) else { return false }
        return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    private nonisolated static func isOwnedPrivateDirectory(
        _ metadata: Metadata,
        effectiveUserID: uid_t
    ) -> Bool {
        metadata.owner == effectiveUserID
            && fileType(metadata.mode) == mode_t(S_IFDIR)
            && (metadata.mode & mode_t(0o077)) == 0
    }

    private nonisolated static func fileType(_ mode: mode_t) -> mode_t {
        mode & mode_t(S_IFMT)
    }

    private nonisolated static func metadata(from value: stat) -> Metadata {
        let timestamp = value.st_mtimespec
        return Metadata(
            owner: value.st_uid,
            mode: value.st_mode,
            modificationDate: Date(
                timeIntervalSince1970: Double(timestamp.tv_sec)
                    + Double(timestamp.tv_nsec) / 1_000_000_000
            )
        )
    }
}

struct MPVDiagnosticLogBuffer: Sendable {
    private let maximumLineCount: Int
    private let maximumByteCount: Int
    private var lines: [String] = []
    private var renderedByteCount = 0

    init(
        maximumLineCount: Int = 50,
        maximumByteCount: Int = 65_536
    ) {
        self.maximumLineCount = max(1, maximumLineCount)
        self.maximumByteCount = max(1, maximumByteCount)
    }

    var renderedText: String? {
        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: "\n")
    }

    mutating func append(
        prefix: String?,
        level: String?,
        text: String
    ) {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else {
                continue
            }

            var labels: [String] = []
            if let level, !level.isEmpty {
                labels.append("[\(level)]")
            }
            if let prefix, !prefix.isEmpty {
                labels.append("\(prefix):")
            }

            let label = labels.joined(separator: " ")
            let renderedLine = label.isEmpty ? line : "\(label) \(line)"
            renderedByteCount += renderedLine.utf8.count + (lines.isEmpty ? 0 : 1)
            lines.append(renderedLine)
            trimToBounds()
        }
    }

    mutating func removeAll() {
        lines.removeAll(keepingCapacity: false)
        renderedByteCount = 0
    }

    private mutating func trimToBounds() {
        var removedCount = 0
        while lines.count - removedCount > maximumLineCount
                || (lines.count - removedCount > 1 && renderedByteCount > maximumByteCount) {
            renderedByteCount -= lines[removedCount].utf8.count + 1
            removedCount += 1
        }
        if removedCount > 0 { lines.removeFirst(removedCount) }

        if let newestLine = lines.first,
           renderedByteCount > maximumByteCount {
            // Start on a UTF-8 scalar boundary so the suffix never expands to
            // replacement characters beyond the configured byte limit.
            var bytes = newestLine.utf8.suffix(maximumByteCount)
            while let first = bytes.first, first & 0xC0 == 0x80 {
                bytes = bytes.dropFirst()
            }
            let suffix = String(decoding: bytes, as: UTF8.self)
            lines[0] = suffix
            renderedByteCount = suffix.utf8.count
        }
    }
}

struct MPVLaunchOutcomeTracker: Sendable {
    enum TerminationOutcome: Equatable, Sendable {
        case success
        case failure(eventReason: String?)
    }

    private(set) var didLoadFile = false
    private(set) var didEncounterLoadFailure = false
    private(set) var pendingLoadFailureReason: String?
    private(set) var terminalFailureReason: String?

    mutating func recordLoadFailure(_ reason: String?) {
        didEncounterLoadFailure = true
        guard !didLoadFile, pendingLoadFailureReason == nil else { return }
        pendingLoadFailureReason =
            reason ?? "mpv reported an error while loading the item."
    }

    mutating func recordFileLoaded() {
        didLoadFile = true
        pendingLoadFailureReason = nil
    }

    var idleFailureReason: String? {
        guard !didLoadFile, terminalFailureReason == nil else { return nil }
        return pendingLoadFailureReason
            ?? "mpv returned to idle before any item loaded."
    }

    mutating func recordTerminalFailure(_ reason: String) -> Bool {
        guard terminalFailureReason == nil else { return false }
        terminalFailureReason = reason
        return true
    }

    func terminationOutcome(
        status: Int32,
        exitedNormally: Bool
    ) -> TerminationOutcome {
        let eventReason = terminalFailureReason ?? pendingLoadFailureReason
        if didLoadFile,
           eventReason == nil,
           exitedNormally,
           (status == 0 || didEncounterLoadFailure) {
            return .success
        }
        return .failure(eventReason: eventReason)
    }
}

// A process birth time survives exec, whereas an audit token identifies one
// executable image. Obtain the image token BEFORE rechecking the birth time;
// the kernel then atomically rejects exit/reuse or another intervening exec.
struct MPVChildIdentity: Sendable {
    enum SignalResult: Equatable {
        case sent
        case exitedOrReplaced
        case unavailable
        case failed(Int32)
    }

    let pid: pid_t
    let birthTime: UInt64

    static func capture(pid: pid_t) -> Self? {
        guard pid > 0, case .success(let birthTime) = processBirthTime(pid) else { return nil }
        return Self(pid: pid, birthTime: birthTime)
    }

    private typealias SignalFunction = @convention(c) (
        UnsafeMutablePointer<audit_token_t>?, Int32
    ) -> Int32

    // The SDK declaration has no availability annotation, but macOS 14.0's
    // libproc does not export this symbol. Do not create a hard dyld dependency.
    private static let signalFunction: SignalFunction? = {
        guard let symbol = dlsym(
            UnsafeMutableRawPointer(bitPattern: -2), // RTLD_DEFAULT
            "proc_signal_with_audittoken"
        ) else { return nil }
        return unsafeBitCast(symbol, to: SignalFunction.self)
    }()

    func send(_ signal: Int32) -> SignalResult {
        guard let function = Self.signalFunction else { return .unavailable }
        for _ in 0..<3 {
            guard var token = MPVLaunchSession.auditToken(for: pid) else {
                return verifiedLifetimeFailure() ?? .failed(EACCES)
            }
            if let failure = verifiedLifetimeFailure() { return failure }
            let error = function(&token, signal)
            if error == 0 { return .sent }
            // exec may race token acquisition. Retry with a new image token,
            // always checking the original process birth identity again.
            if error != ESRCH { return .failed(error) }
        }
        return .failed(ESRCH)
    }

    private func verifiedLifetimeFailure() -> SignalResult? {
        switch Self.processBirthTime(pid) {
        case .success(let current):
            return current == birthTime ? nil : .exitedOrReplaced
        case .failure(let error):
            return error.code == .ESRCH ? .exitedOrReplaced : .failed(error.code.rawValue)
        }
    }

    private static func processBirthTime(_ pid: pid_t) -> Result<UInt64, POSIXError> {
        var usage = rusage_info_v0()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        guard result == 0 else {
            return .failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
        }
        guard usage.ri_proc_start_abstime != 0 else { return .failure(POSIXError(.EIO)) }
        return .success(usage.ri_proc_start_abstime)
    }
}

@MainActor
protocol MPVLaunchSessionControlling: AnyObject {
    func cancel()
    func cancelForApplicationTermination()
}

extension MPVLaunchSessionControlling {
    func cancelForApplicationTermination() { cancel() }
}

@MainActor
final class MPVLaunchSession: MPVLaunchSessionControlling {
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
        static let videoTrackProbe = 1
        static let idleStateProbe = 2
        static let audioTrackProbe = 3
    }

    private enum IPCObserverID {
        static let idleState = 1
        static let mediaTitle = 2
        static let filename = 3
        static let firstMetadataTag = 4
        static let mediaIdentity = firstMetadataTag + MPVRecentTitle.metadataKeys.count
    }

    private enum IPCProtocol {
        // MPV's normal JSON messages are only a few kilobytes. One mebibyte
        // leaves ample room for future fields while preventing an unterminated
        // or corrupt message from growing memory without bound.
        static let maximumMessageSize = 1_048_576
    }

    /// The display fields of an mpv script's `user-data/media-identity` record.
    /// Other keys are ignored. Strings are unsanitized until stored in Sources.
    struct MediaIdentity: Equatable, Sendable {
        var fullTitle: String?
        var shortTitle: String?
        var isPending = false
    }

    /// How long a successful handoff waits for a pending identity record to
    /// settle. A lookup slower than this keeps the best names available.
    static let canonicalTitleWaitNanoseconds: UInt64 = 1_000_000_000

    /// mpv reports tags and script updates just after file-loaded. A window that
    /// already exists must not end observation before they arrive.
    static let loadedMetadataSettleNanoseconds: UInt64 = 150_000_000

    enum IPCEvent: Equatable, Sendable {
        case fileLoaded
        case fileStarted
        case mediaTitle(String?)
        case filename(String?)
        case metadataTag(key: String, value: String?)
        case mediaIdentity(MediaIdentity?)
        case idleWithoutLoadedFile
        case loadFailed(String?)
        case logMessage(prefix: String?, level: String?, text: String)
        case monitoringFailed(String)
    }

    enum Progress: Equatable, Sendable {
        case connected
        case disconnected
        case fileStarted
        case fileLoaded
    }

    typealias SignalChild = @MainActor @Sendable (MPVChildIdentity, Int32) -> MPVChildIdentity.SignalResult

    private let process: Process
    private let captureIdentity: @MainActor (pid_t) -> MPVChildIdentity?
    private let signalChild: SignalChild
    private let windowIsVisible: @MainActor (pid_t) -> Bool
    private let metadataSettleNanoseconds: UInt64
    private let connectionDeadlineNanoseconds: UInt64
    private let beginActivity: @MainActor (String) -> NSObjectProtocol
    private let endActivity: @MainActor (NSObjectProtocol) -> Void
    private let ipcDirectoryURL: URL
    private let ipcURL: URL
    private let startupOutput: MPVStartupOutputCapture
    private let targetDescription: String
    private let onProgress: @MainActor @Sendable (Progress) -> Void
    private let onReady: @MainActor @Sendable (MPVRecentTitle.Sources) -> Void
    private let onFailure: @MainActor @Sendable (MPVLaunchFailure) -> Void

    private var phase = Phase.initialized
    private var didConnectToIPC = false
    private var isIPCConnected = false
    private var isDrainingTermination = false
    private var childIdentity: MPVChildIdentity?
    private var terminationTask: Task<Void, Never>?
    private static var terminatingChildren: [UUID: @MainActor @Sendable () -> MPVChildIdentity.SignalResult] = [:]
    private var outcomeTracker = MPVLaunchOutcomeTracker()
    private var currentTitleSources = MPVRecentTitle.Sources()
    private var currentMetadataTags: [String: String] = [:]
    private var acceptedTitleSources = MPVRecentTitle.Sources()
    private var acceptedFileIsCurrent = false
    private var currentIdentity: MediaIdentity?
    private var canonicalTitleWaitTask: Task<Void, Never>?
    private var diagnosticLog = MPVDiagnosticLogBuffer()
    private var activeIPCDescriptor: Int32?
    private var ipcTask: Task<Void, Never>?
    private var windowTask: Task<Void, Never>?
    private var readinessFallbackTask: Task<Void, Never>?
    private var ipcStartupTimeoutTask: Task<Void, Never>?
    private var appNapActivity: NSObjectProtocol?

    init(
        executableURL: URL,
        targets: [String],
        environment: [String: String],
        currentDirectoryPath: String = FileManager.default.currentDirectoryPath,
        captureIdentity: @escaping @MainActor (pid_t) -> MPVChildIdentity? = { MPVChildIdentity.capture(pid: $0) },
        signalChild: @escaping SignalChild = { $0.send($1) },
        windowIsVisible: @escaping @MainActor (pid_t) -> Bool = { MPVLaunchSession.hasVisibleWindow(processIdentifier: $0) },
        metadataSettleNanoseconds: UInt64 = MPVLaunchSession.loadedMetadataSettleNanoseconds,
        connectionDeadlineNanoseconds: UInt64 = 5_000_000_000,
        beginActivity: @escaping @MainActor (String) -> NSObjectProtocol = {
            ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: $0)
        },
        endActivity: @escaping @MainActor (NSObjectProtocol) -> Void = {
            ProcessInfo.processInfo.endActivity($0)
        },
        onProgress: @MainActor @escaping @Sendable (Progress) -> Void = { _ in },
        onReady: @MainActor @escaping @Sendable (MPVRecentTitle.Sources) -> Void,
        onFailure: @MainActor @escaping @Sendable (MPVLaunchFailure) -> Void
    ) throws {
        self.captureIdentity = captureIdentity
        self.signalChild = signalChild
        self.windowIsVisible = windowIsVisible
        self.metadataSettleNanoseconds = metadataSettleNanoseconds
        self.connectionDeadlineNanoseconds = connectionDeadlineNanoseconds
        self.beginActivity = beginActivity
        self.endActivity = endActivity
        self.targetDescription = Self.describe(targets)
        self.onProgress = onProgress
        self.onReady = onReady
        self.onFailure = onFailure

        let capture = try MPVStartupOutputCapture()
        let ipcResources = try Self.createPrivateIPCResources()
        startupOutput = capture
        ipcDirectoryURL = ipcResources.directory
        ipcURL = ipcResources.socket

        process = Process()
        process.executableURL = executableURL
        process.arguments = [
            "--input-ipc-server=\(ipcURL.path)",
            "--"
        ] + targets
        var childEnvironment = environment
        // Do not pass the launcher's bundle/service hints to the player.
        // Its executable bundle path establishes the separate macOS identity.
        childEnvironment.removeValue(forKey: "__CFBundleIdentifier")
        childEnvironment.removeValue(forKey: "XPC_SERVICE_NAME")
        if let directory = Self.childWorkingDirectory(
            inherited: currentDirectoryPath, home: environment["HOME"]
        ) {
            process.currentDirectoryURL = directory
            // mpv's working-directory property prefers PWD over the real directory.
            childEnvironment["PWD"] = directory.path
        }
        process.environment = childEnvironment
        // mpv reports some startup errors on stdout (including option errors),
        // and native runtime failures may use stderr. Both share one bound.
        process.standardOutput = startupOutput.writer
        process.standardError = startupOutput.writer
    }

    deinit {
        // Also cover a prepared session that is discarded before start(). An
        // observing session is retained by its watcher until explicit cleanup.
        Darwin.unlink(ipcURL.path)
        Darwin.rmdir(ipcDirectoryURL.path)
    }

    /// LaunchServices starts apps in the read-only `/`, where mpv cannot save
    /// screenshots by default. A command-line `--screenshot-dir` would override
    /// the user's config, so move the child instead. An unusable home keeps the
    /// inherited directory because an invalid one would stop mpv from starting.
    private static func childWorkingDirectory(inherited: String, home: String?) -> URL? {
        guard inherited == "/", let home, home.hasPrefix("/"), home != "/" else { return nil }
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: home, isDirectory: &isDirectory),
              isDirectory.boolValue,
              fileManager.isExecutableFile(atPath: home)
        else { return nil }
        return URL(fileURLWithPath: home, isDirectory: true)
    }

    private static func describe(_ targets: [String]) -> String {
        // This text is prominent and easy to capture, so it uses the same
        // redacted label as Recently Opened. Details keep mpv's exact output.
        if targets.count == 1 {
            return RecentLaunchPresentation.targetLabel(targets[0])
        }
        return "\(targets.count) items"
    }

    private nonisolated static func createPrivateIPCResources() throws -> (
        directory: URL,
        socket: URL
    ) {
        let directoryPath = "/tmp/mpvl-\(geteuid())-\(UUID().uuidString)"
        guard Darwin.mkdir(directoryPath, mode_t(0o700)) == 0 else {
            throw ipcSetupError(
                code: errno,
                description: "The launcher could not create its private mpv control directory."
            )
        }

        guard Darwin.chmod(directoryPath, mode_t(0o700)) == 0 else {
            let errorCode = errno
            Darwin.rmdir(directoryPath)
            throw ipcSetupError(
                code: errorCode,
                description: "The launcher could not secure its private mpv control directory."
            )
        }

        var directoryInfo = stat()
        guard Darwin.lstat(directoryPath, &directoryInfo) == 0 else {
            let errorCode = errno
            Darwin.rmdir(directoryPath)
            throw ipcSetupError(
                code: errorCode,
                description: "The launcher could not verify its private mpv control directory."
            )
        }
        guard directoryInfo.st_uid == geteuid(),
              (directoryInfo.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              (directoryInfo.st_mode & mode_t(0o077)) == 0 else {
            Darwin.rmdir(directoryPath)
            throw ipcSetupError(
                code: EACCES,
                description: "The launcher could not verify its private mpv control directory."
            )
        }

        let socketPath = "\(directoryPath)/ipc.sock"
        let socketAddress = sockaddr_un()
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: socketAddress.sun_path) else {
            Darwin.rmdir(directoryPath)
            throw ipcSetupError(
                code: ENAMETOOLONG,
                description: "The private mpv control socket path is too long."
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

    nonisolated static func composedFailureDetails(
        reason: String?,
        diagnosticText: String?,
        startupOutputTail: String?
    ) -> String? {
        var sections: [String] = []
        if let reason = visibleContent(reason) {
            sections.append(reason)
        }
        if let diagnosticText = visibleContent(diagnosticText) {
            sections.append("mpv diagnostics:\n\(diagnosticText)")
        }
        if let startupOutputTail = visibleContent(startupOutputTail) {
            sections.append("mpv startup output:\n\(startupOutputTail)")
        }
        guard !sections.isEmpty else { return nil }
        return sections.joined(separator: "\n\n")
    }

    private nonisolated static func visibleContent(
        _ value: String?
    ) -> String? {
        guard let value,
              !value.trimmingCharacters(
                  in: .whitespacesAndNewlines
              ).isEmpty else {
            return nil
        }
        return value
    }

    func start() throws {
        process.terminationHandler = { [weak self] process in
            let status = process.terminationStatus
            let reason = process.terminationReason
            Task { @MainActor [weak self] in
                await self?.processDidTerminate(status: status, reason: reason)
            }
        }

        do {
            try process.run()
            childIdentity = captureIdentity(process.processIdentifier)
            startupOutput.closeParentWriter()
        } catch {
            cleanupIPCFile()
            throw error
        }

        phase = .observing
        appNapActivity = beginActivity("Observing mpv launch")
        watchIPCEvents()
        scheduleIPCStartupTimeout()
    }

    func cancel() {
        guard !phase.isTerminal else { return }
        phase = .cancelled
        terminateChild()
        stopObserving()
        diagnosticLog.removeAll()
        cleanupIPCFile()
    }

    func cancelForApplicationTermination() {
        guard phase != .succeeded else { return }
        cancel()
        // The app will not remain alive to run the grace-period task.
        if let identity = childIdentity {
            Self.reportSignalFailure(signalChild(identity, SIGKILL))
        }
    }

    static func terminatePendingChildren() {
        for forceStop in terminatingChildren.values {
            reportSignalFailure(forceStop())
        }
        terminatingChildren.removeAll()
    }

    private func terminateChild() {
        guard process.isRunning, terminationTask == nil else { return }
        let identity = childIdentity
        let result = identity.map { self.signalChild($0, SIGTERM) }
        if result != .sent, result != .exitedOrReplaced {
            if let result { Self.reportSignalFailure(result) }
            else { NSLog("mpv Launcher: child identity capture failed; force-stop is disabled.") }
            // Foundation owns its immediate signaling/reaping synchronization.
            // Never substitute a delayed raw-PID kill for identity-safe signaling.
            process.terminate()
        }
        let shutdownID = UUID()
        let signalChild = self.signalChild
        if let identity {
            Self.terminatingChildren[shutdownID] = { signalChild(identity, SIGKILL) }
        }
        // This task can outlive observation and the view model's session.
        // Keep cancellation awake until exit cancels it or escalation finishes.
        let terminationActivity = beginActivity("Stopping pending mpv")
        let endActivity = self.endActivity
        terminationTask = Task { @MainActor [weak self] in
            defer {
                Self.terminatingChildren.removeValue(forKey: shutdownID)
                endActivity(terminationActivity)
            }
            do { try await Task.sleep(nanoseconds: 1_000_000_000) }
            catch { return }
            // Even without an identity, bound how long a terminal failure waits.
            // Do not capture a replacement identity after the original lookup failed.
            let result = identity.map { signalChild($0, SIGKILL) }
            if let result { Self.reportSignalFailure(result) }
            if result != .sent, result != .exitedOrReplaced {
                self?.reportUnstoppedChild()
            }
        }
    }

    private static func reportSignalFailure(_ result: MPVChildIdentity.SignalResult) {
        switch result {
        case .sent, .exitedOrReplaced: break
        case .unavailable:
            NSLog("mpv Launcher: identity-safe forced termination is unavailable on this macOS version.")
        case .failed(let code):
            NSLog("mpv Launcher: child signal failed with error %d.", code)
        }
    }

    private func reportUnstoppedChild() {
        guard phase == .observing, process.isRunning else { return }
        phase = .failed
        stopObserving()
        cleanupIPCFile()
        diagnosticLog.removeAll()
        onFailure(MPVLaunchFailure(
            title: "mpv couldn’t be stopped",
            message: "mpv did not respond to the stop request. Quit mpv before trying again.",
            details: "macOS could not safely force this pending process to quit."
        ))
    }

    nonisolated static func auditToken(for pid: pid_t) -> audit_token_t? {
        var port: mach_port_name_t = 0
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var token = audit_token_t()
        var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &token) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? token : nil
    }

    var processIdentifier: Int32 {
        process.processIdentifier
    }

    var isProcessRunning: Bool {
        process.isRunning
    }

    var ipcDirectoryPath: String {
        ipcDirectoryURL.path
    }

    var executableURL: URL? { process.executableURL }

    var launchArguments: [String] {
        process.arguments ?? []
    }

    private func watchForMPVWindow() {
        guard windowTask == nil else { return }
        let settle = metadataSettleNanoseconds
        windowTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: settle) } catch { return }
            while !Task.isCancelled {
                guard let self, self.phase == .observing else { return }
                if self.process.isRunning,
                   self.windowIsVisible(self.process.processIdentifier) {
                    self.reachReadiness()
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
            isIPCConnected = false
            if phase == .observing, process.isRunning,
               !outcomeTracker.didLoadFile {
                if didConnectToIPC,
                   outcomeTracker.terminalFailureReason == nil {
                    onProgress(.disconnected)
                }
                // Each lost connection gets a new recovery interval. A live
                // connection may load indefinitely; real mpv keeps it open.
                scheduleIPCStartupTimeout()
            }
        }
    }

    private func recordIPCConnected() {
        guard phase == .observing else { return }
        didConnectToIPC = true
        isIPCConnected = true
        ipcStartupTimeoutTask?.cancel()
        ipcStartupTimeoutTask = nil
        if !outcomeTracker.didLoadFile,
           outcomeTracker.terminalFailureReason == nil {
            onProgress(.connected)
        }
    }

    private nonisolated static func sendMonitoringRequests(
        to descriptor: Int32
    ) -> Bool {
        // The target is passed directly to MPV. These probes recover the current
        // state if a very fast load or failure completed before IPC connected.
        let requests: [[String: Any]] = [
            [
                "command": ["request_log_messages", "warn"]
            ],
            [
                "command": [
                    "observe_property", IPCObserverID.mediaTitle, "media-title"
                ]
            ],
            [
                "command": ["observe_property", IPCObserverID.filename, "filename"]
            ],
            // Do not probe file-format: mpv reports it once a demuxer opens,
            // even for a file that then fails with no playable track.
            [
                "command": ["get_property", "current-tracks/video/id"],
                "request_id": IPCRequestID.videoTrackProbe
            ],
            [
                "command": ["get_property", "current-tracks/audio/id"],
                "request_id": IPCRequestID.audioTrackProbe
            ],
            [
                "command": ["get_property", "idle-active"],
                "request_id": IPCRequestID.idleStateProbe
            ],
            [
                "command": [
                    "observe_property",
                    IPCObserverID.idleState,
                    "idle-active"
                ]
            ]
        ] + MPVRecentTitle.metadataKeys.enumerated().map { index, key in
            ["command": ["observe_property", IPCObserverID.firstMetadataTag + index,
                         "metadata/by-key/\(key)"]]
        } + [
            // Published only by an optional mpv script. Without it, mpv reports
            // the property without data, which the parser treats as no record.
            ["command": ["observe_property", IPCObserverID.mediaIdentity, "user-data/media-identity"]]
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
        guard ipcStartupTimeoutTask == nil else { return }
        let deadline = connectionDeadlineNanoseconds
        ipcStartupTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: deadline)
            } catch {
                return
            }
            guard let self,
                  self.phase == .observing,
                  !self.isIPCConnected else {
                return
            }
            self.recordTerminalFailure(
                self.didConnectToIPC
                    ? "mpv’s control connection was lost and could not be restored."
                    : "mpv Launcher couldn’t establish a control connection to check whether an item loaded."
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

        while !Task.isCancelled, await session.phase == .observing {
            let byteCount = buffer.withUnsafeMutableBytes {
                Darwin.read(descriptor, $0.baseAddress, $0.count)
            }
            if byteCount < 0, errno == EINTR {
                continue
            }
            guard byteCount > 0 else { return }
            // Previously buffered bytes have already been searched. Scanning
            // them again for each read makes a long frame quadratic to parse.
            var searchStart = pending.endIndex
            pending.append(buffer, count: byteCount)

            while let newline = pending[searchStart...].firstIndex(of: 0x0A) {
                let line = pending.prefix(upTo: newline)
                guard line.count <= IPCProtocol.maximumMessageSize else {
                    await session.handleIPCEvent(.monitoringFailed(
                        "mpv’s control socket sent an oversized message."
                    ))
                    return
                }
                pending.removeSubrange(...newline)
                searchStart = pending.startIndex
                if let event = parseIPCEvent(Data(line)) {
                    await session.handleIPCEvent(event)
                }
            }

            guard pending.count <= IPCProtocol.maximumMessageSize else {
                await session.handleIPCEvent(.monitoringFailed(
                    "mpv’s control socket sent an oversized unterminated message."
                ))
                return
            }
        }
    }

    nonisolated static func parseIPCEvent(_ data: Data) -> IPCEvent? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data),
            let event = object as? [String: Any]
        else {
            return nil
        }

        if let requestID = event["request_id"] as? Int,
           requestID == IPCRequestID.videoTrackProbe || requestID == IPCRequestID.audioTrackProbe {
            return event["error"] as? String == "success" && event["data"] is NSNumber
                ? .fileLoaded : nil
        }

        // mpv leaves idle before loading a submitted playlist. Before any
        // acceptance, returning to idle means no remaining entry is loading.
        if event["request_id"] as? Int == IPCRequestID.idleStateProbe {
            if event["error"] as? String == "success",
               event["data"] as? Bool == true {
                return .idleWithoutLoadedFile
            }
            return nil
        }

        if event["event"] as? String == "property-change",
           event["id"] as? Int == IPCObserverID.idleState,
           event["name"] as? String == "idle-active",
           event["data"] as? Bool == true {
            return .idleWithoutLoadedFile
        }

        if event["event"] as? String == "property-change",
           event["id"] as? Int == IPCObserverID.mediaTitle,
           event["name"] as? String == "media-title" {
            return .mediaTitle(event["data"] as? String)
        }
        if event["event"] as? String == "property-change",
           event["id"] as? Int == IPCObserverID.filename,
           event["name"] as? String == "filename" {
            return .filename(event["data"] as? String)
        }
        if event["event"] as? String == "property-change",
           let id = event["id"] as? Int,
           id >= IPCObserverID.firstMetadataTag,
           id < IPCObserverID.firstMetadataTag + MPVRecentTitle.metadataKeys.count {
            let key = MPVRecentTitle.metadataKeys[id - IPCObserverID.firstMetadataTag]
            guard event["name"] as? String == "metadata/by-key/\(key)" else { return nil }
            return .metadataTag(key: key, value: event["data"] as? String)
        }
        if event["event"] as? String == "property-change",
           event["id"] as? Int == IPCObserverID.mediaIdentity,
           event["name"] as? String == "user-data/media-identity" {
            // Null, absent, and non-object data all mean there is no record.
            guard let record = event["data"] as? [String: Any] else { return .mediaIdentity(nil) }
            return .mediaIdentity(MediaIdentity(
                fullTitle: record["full"] as? String,
                shortTitle: record["short"] as? String,
                isPending: record["pending"] as? Bool ?? false
            ))
        }
        if event["event"] as? String == "start-file" {
            return .fileStarted
        }

        if event["event"] as? String == "file-loaded" {
            return .fileLoaded
        } else if event["event"] as? String == "end-file",
                  event["reason"] as? String == "error" {
            return .loadFailed(event["file_error"] as? String)
        } else if event["event"] as? String == "log-message",
                  let text = event["text"] as? String,
                  !text.isEmpty {
            return .logMessage(
                prefix: event["prefix"] as? String,
                level: event["level"] as? String,
                text: text
            )
        }
        return nil
    }

    private func handleIPCEvent(_ event: IPCEvent) {
        guard phase == .observing else { return }
        switch event {
        case .fileLoaded:
            recordFileLoaded()
        case .fileStarted:
            currentTitleSources = MPVRecentTitle.Sources()
            currentMetadataTags.removeAll(keepingCapacity: true)
            currentIdentity = nil
            acceptedFileIsCurrent = false
            // The accepted item's sources are now frozen; nothing can improve them.
            if canonicalTitleWaitTask != nil { finishSuccessfully() }
            if !outcomeTracker.didLoadFile,
               outcomeTracker.terminalFailureReason == nil {
                onProgress(.fileStarted)
            }
        case .mediaTitle(let title):
            currentTitleSources.mediaTitle = MPVRecentTitle.Sources(mediaTitle: title).mediaTitle
            refreshAcceptedTitleSources()
        case .filename(let filename):
            currentTitleSources.filename = MPVRecentTitle.Sources(filename: filename).filename
            refreshAcceptedTitleSources()
        case .metadataTag(let key, let value):
            // Sanitize each update before retaining it, including aliases.
            currentMetadataTags[key] = MPVRecentTitle.Sources(metadataTitle: value).metadataTitle
            let sources = MPVRecentTitle.Sources.metadata(currentMetadataTags)
            currentTitleSources.metadataTitle = sources.metadataTitle
            currentTitleSources.showName = sources.showName
            currentTitleSources.season = sources.season
            currentTitleSources.episode = sources.episode
            refreshAcceptedTitleSources()
        case .mediaIdentity(let identity):
            let previous = currentIdentity
            currentIdentity = identity
            let sources = MPVRecentTitle.Sources(
                fullTitle: identity?.fullTitle, shortTitle: identity?.shortTitle
            )
            currentTitleSources.fullTitle = sources.fullTitle
            currentTitleSources.shortTitle = sources.shortTitle
            refreshAcceptedTitleSources()
            if canonicalTitleWaitTask != nil, acceptedFileIsCurrent,
               identity?.isPending != true || identity != previous {
                finishSuccessfully()
            }
        case .idleWithoutLoadedFile:
            recordIdleWithoutLoadedFile()
        case .loadFailed(let reason):
            recordLoadFailure(reason)
        case .logMessage(let prefix, let level, let text):
            diagnosticLog.append(prefix: prefix, level: level, text: text)
        case .monitoringFailed(let reason):
            // After a load, mpv may be playing. Losing the launcher's view of it
            // ends observation and must not stop the player.
            if outcomeTracker.didLoadFile {
                finishSuccessfully()
            } else {
                recordTerminalFailure(reason)
            }
        }
    }

    private func refreshAcceptedTitleSources() {
        guard acceptedFileIsCurrent else { return }
        // Unloading can clear properties before the next start-file or exit.
        // Keep the last usable evidence; start-file freezes this snapshot.
        acceptedTitleSources = MPVRecentTitle.Sources(
            mediaTitle: currentTitleSources.mediaTitle ?? acceptedTitleSources.mediaTitle,
            filename: currentTitleSources.filename ?? acceptedTitleSources.filename,
            metadataTitle: currentTitleSources.metadataTitle ?? acceptedTitleSources.metadataTitle,
            showName: currentTitleSources.showName ?? acceptedTitleSources.showName,
            season: currentTitleSources.season ?? acceptedTitleSources.season,
            episode: currentTitleSources.episode ?? acceptedTitleSources.episode,
            fullTitle: currentTitleSources.fullTitle ?? acceptedTitleSources.fullTitle,
            shortTitle: currentTitleSources.shortTitle ?? acceptedTitleSources.shortTitle
        )
    }

    private func recordIdleWithoutLoadedFile() {
        guard phase == .observing,
              let reason = outcomeTracker.idleFailureReason else { return }
        recordTerminalFailure(reason)
    }

    private func recordLoadFailure(_ reason: String?) {
        guard phase == .observing else { return }

        // MPV normally advances to the next playlist entry after an error.
        // Retain the failure for the all-failed case, but do not interrupt that
        // normal playlist behavior.
        outcomeTracker.recordLoadFailure(reason)
    }

    private func recordTerminalFailure(_ reason: String) {
        guard phase == .observing,
              outcomeTracker.recordTerminalFailure(reason) else { return }

        windowTask?.cancel()
        windowTask = nil
        readinessFallbackTask?.cancel()
        readinessFallbackTask = nil
        canonicalTitleWaitTask?.cancel()
        canonicalTitleWaitTask = nil

        // Configurations using idle=yes keep MPV alive after every playlist
        // entry fails. Once MPV reports that it is idle, terminate it so the
        // launcher can present the retained error instead of waiting forever.
        terminateChild()
    }

    private func recordFileLoaded() {
        guard phase == .observing,
              outcomeTracker.terminalFailureReason == nil else { return }
        let isFirstLoad = !outcomeTracker.didLoadFile
        if isFirstLoad {
            acceptedFileIsCurrent = true
            acceptedTitleSources = currentTitleSources.normalized
        }
        outcomeTracker.recordFileLoaded()
        if isFirstLoad { onProgress(.fileLoaded) }

        // Window enumeration inspects the system-wide on-screen window list.
        // Delay it until MPV confirms the file loaded so slow targets do not
        // trigger needless polling throughout their entire load.
        guard !isDrainingTermination else { return }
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
            self?.reachReadiness()
        }
    }

    /// A window or the no-window fallback proved the handoff. If an mpv script
    /// is still looking up canonical names for the accepted item, give it a
    /// bounded chance to publish them. Observation, failure handling, and
    /// cancellation stay active during the wait, and history is still written
    /// only by finishSuccessfully.
    private func reachReadiness() {
        guard phase == .observing, canonicalTitleWaitTask == nil else { return }
        guard acceptedFileIsCurrent, currentIdentity?.isPending == true else {
            finishSuccessfully()
            return
        }
        windowTask?.cancel()
        windowTask = nil
        readinessFallbackTask?.cancel()
        readinessFallbackTask = nil
        canonicalTitleWaitTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: Self.canonicalTitleWaitNanoseconds) } catch { return }
            self?.finishSuccessfully()
        }
    }

    private func finishSuccessfully() {
        guard phase == .observing,
              outcomeTracker.didLoadFile,
              outcomeTracker.terminalFailureReason == nil else { return }
        phase = .succeeded
        stopObserving()
        diagnosticLog.removeAll()
        cleanupIPCFile()
        onReady(acceptedTitleSources)
    }

    private func processDidTerminate(
        status: Int32,
        reason: Process.TerminationReason
    ) async {
        terminationTask?.cancel()
        terminationTask = nil
        guard !phase.isTerminal else { return }
        isDrainingTermination = true
        windowTask?.cancel()
        readinessFallbackTask?.cancel()
        ipcStartupTimeoutTask?.cancel()
        // Clear the wait so events drained below cannot finish the launch;
        // the termination outcome decides it.
        canonicalTitleWaitTask?.cancel()
        canonicalTitleWaitTask = nil
        // Preserve events already written before exit. A descendant retaining
        // the socket must not keep finalization waiting indefinitely.
        let drainDeadline = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled, let descriptor = self?.activeIPCDescriptor else { return }
            Darwin.shutdown(descriptor, SHUT_RDWR)
        }
        await ipcTask?.value
        drainDeadline.cancel()
        guard !phase.isTerminal else { return }

        // A very short target can finish after MPV reports file-loaded but
        // before the window/audio fallback declares the launch ready. That is a
        // successful launch, not an early-startup failure. MPV can exit with a
        // nonzero status after successfully loading a later playlist entry if
        // an earlier entry failed.
        let terminationOutcome = outcomeTracker.terminationOutcome(
            status: status,
            exitedNormally: reason == .exit
        )
        if terminationOutcome == .success {
            finishSuccessfully()
            return
        }

        guard case .failure(let eventFailureReason) = terminationOutcome else {
            return
        }

        phase = .failed

        // Drain already-buffered output after the child exits, before cleanup.
        // mpv echoes warning/error log events on its terminal streams, so use
        // the tail only when those events supplied nothing, including a failure
        // that happened before log subscription took effect.
        let startupOutputTail = didConnectToIPC && diagnosticLog.renderedText != nil
            ? nil
            : startupOutput.snapshot()

        stopObserving()
        cleanupIPCFile()

        let failureMessage: String
        if eventFailureReason != nil {
            failureMessage = "mpv Launcher couldn’t complete the launch for “\(targetDescription)”."
        } else if status == 0 {
            failureMessage = "mpv closed before it finished opening “\(targetDescription)”."
        } else {
            failureMessage = "mpv stopped while opening “\(targetDescription)” (status \(status))."
        }
        let failure = MPVLaunchFailure(
            title: "Couldn’t complete the launch",
            message: failureMessage,
            details: Self.composedFailureDetails(
                reason: eventFailureReason,
                diagnosticText: diagnosticLog.renderedText,
                startupOutputTail: startupOutputTail
            )
        )
        diagnosticLog.removeAll()
        onFailure(failure)
    }

    private func stopObserving() {
        // Observation cleanup must not cancel a pending child's termination
        // grace task. Successful handoff never schedules that task.
        windowTask?.cancel()
        windowTask = nil
        readinessFallbackTask?.cancel()
        readinessFallbackTask = nil
        canonicalTitleWaitTask?.cancel()
        canonicalTitleWaitTask = nil
        ipcStartupTimeoutTask?.cancel()
        ipcStartupTimeoutTask = nil
        ipcTask?.cancel()
        ipcTask = nil

        if let descriptor = activeIPCDescriptor {
            activeIPCDescriptor = nil
            Darwin.shutdown(descriptor, SHUT_RDWR)
        }
        if let activity = appNapActivity {
            endActivity(activity)
            appNapActivity = nil
        }
    }

    private func cleanupIPCFile() {
        Darwin.unlink(ipcURL.path)
        Darwin.rmdir(ipcDirectoryURL.path)
        startupOutput.stop()
    }

    private static func hasVisibleWindow(processIdentifier: Int32) -> Bool {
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
struct MPVLaunchPersistence {
    enum HistoryMode: Equatable, Sendable {
        /// Record a new submission and refresh any duplicate's title sources.
        case record
        /// Promote an existing batch without changing its captured title sources.
        /// A new valid remainder is recorded independently with its own sources.
        case reopen
    }

    static let recentLaunchesKey = "recentMPVLaunchesV1"
    static let maximumRecentLaunchCount = 25

    struct RecentLaunch: Codable, Equatable, Hashable, Sendable {
        let targets: [String]
        let titleSources: MPVRecentTitle.Sources?

        init(targets: [String], titleSources: MPVRecentTitle.Sources? = nil) {
            self.targets = targets
            self.titleSources = titleSources?.normalized
        }

        private enum CodingKeys: String, CodingKey { case targets, titleSources }

        var displayTitle: String? {
            MPVRecentTitle.resolved(sourcesWithTargetFilename)
        }

        /// The submitted item's name, not a file that mpv happened to accept
        /// inside a folder or later in a batch.
        var displayFilename: String? {
            guard let target = targets.first else { return nil }
            if target.hasPrefix("/") {
                return MPVRecentTitle.sanitized(URL(fileURLWithPath: target).lastPathComponent)
            }
            if let url = URL(string: target), MPVProcessManager.isLocalFileURL(url) {
                return MPVRecentTitle.sanitized(url.lastPathComponent)
            }
            let filename = targets.count > 1
                ? MPVRecentTitle.filename(fromTarget: target)
                : sourcesWithTargetFilename.filename
            return filename.flatMap(MPVRecentTitle.sanitized)
        }

        private var sourcesWithTargetFilename: MPVRecentTitle.Sources {
            var sources = titleSources?.normalized ?? MPVRecentTitle.Sources()
            if targets.count == 1, sources.filename == nil, let target = targets.first {
                sources.filename = MPVRecentTitle.filename(fromTarget: target)
            }
            return sources
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            targets = try values.decode([String].self, forKey: .targets)
            // Metadata is optional: malformed sources must not discard a batch.
            titleSources = try? values.decode(MPVRecentTitle.Sources.self, forKey: .titleSources)
        }
    }

    let defaults: UserDefaults
    // Only the app's own store publishes to the system list. Tests and other
    // isolated stores must not touch the user's Dock menu.
    var recentDocuments: MPVRecentDocumentList?

    init(defaults: UserDefaults, recentDocuments: MPVRecentDocumentList? = nil) {
        self.defaults = defaults
        self.recentDocuments = recentDocuments
    }

    /// Dock menu entries in newest-first order. A batch's title can belong to
    /// any accepted item, so its URLs are labeled from their own targets.
    static func recentDocuments(in launches: [RecentLaunch]) -> [MPVRecentDocument] {
        var seen = Set<String>()
        return launches.flatMap { launch in
            launch.targets.compactMap { target -> MPVRecentDocument? in
                switch RecentTargetAction.classify(target) {
                case .reveal(let url):
                    return seen.insert(url.path).inserted ? .file(url) : nil
                case .copyURL(let url):
                    guard seen.insert(url).inserted else { return nil }
                    let source = launch.targets.count == 1 ? launch : RecentLaunch(targets: [target])
                    return .link(url: url, label: source.displayTitle
                        ?? RecentLaunchPresentation.targetLabel(target))
                case nil:
                    return nil
                }
            }
        }
    }

    /// Repairs names, aged-out links, and history that predates a Dock entry.
    func reconcileRecentDocuments() {
        recentDocuments?.reconcile(Self.recentDocuments(in: recentLaunches))
    }

    var recentLaunches: [RecentLaunch] {
        if let data = defaults.data(forKey: Self.recentLaunchesKey),
           let records = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
           ) as? [Any] {
            let decoded = records.compactMap { record -> RecentLaunch? in
                guard let data = try? PropertyListSerialization.data(
                    fromPropertyList: record, format: .binary, options: 0
                ) else { return nil }
                return try? PropertyListDecoder().decode(RecentLaunch.self, from: data)
            }
            return sanitized(decoded)
        }

        return []
    }

    func store(
        _ targets: [String], titleSources: MPVRecentTitle.Sources? = nil,
        historyMode: HistoryMode = .record
    ) {
        let cleanedTargets = targets.filter { !$0.isEmpty }
        guard !cleanedTargets.isEmpty else { return }

        let history = recentLaunches
        let previous = history.first { $0.targets == cleanedTargets }
        let sources = titleSources?.normalized
        let usableSources = sources.flatMap { MPVRecentTitle.resolved($0) == nil ? nil : $0 }
        let launch: RecentLaunch
        if historyMode == .reopen, let previous {
            // Load-time title reports can be weaker or belong to a different
            // accepted playlist item. Promotion preserves the captured record.
            launch = previous
        } else {
            launch = RecentLaunch(
                targets: cleanedTargets,
                titleSources: usableSources ?? previous?.titleSources
            )
        }
        let updated = [launch] + history.filter { $0.targets != cleanedTargets }
        write(Array(updated.prefix(Self.maximumRecentLaunchCount)))
        recentDocuments?.add(Self.recentDocuments(in: [launch]))
    }

    func remove(_ launch: RecentLaunch) {
        write(recentLaunches.filter { $0.targets != launch.targets })
        guard !Self.recentDocuments(in: [launch]).isEmpty else { return }
        recentDocuments?.replace(Self.recentDocuments(in: recentLaunches))
    }

    func clear() {
        defaults.removeObject(forKey: Self.recentLaunchesKey)
        recentDocuments?.replace([])
        // Delete private residue without restoring obsolete reads or migration.
        defaults.removeObject(forKey: "lastMPVLaunchTarget")
        defaults.removeObject(forKey: "lastMPVLaunchTargets")
    }

    private func sanitized(_ launches: [RecentLaunch]) -> [RecentLaunch] {
        var result: [RecentLaunch] = []
        for launch in launches {
            guard !launch.targets.isEmpty,
                  launch.targets.allSatisfy({ !$0.isEmpty && !$0.contains("\0") }) else { continue }
            let cleaned = RecentLaunch(
                targets: launch.targets,
                titleSources: launch.titleSources
            )
            guard !cleaned.targets.isEmpty,
                  !result.contains(where: { $0.targets == cleaned.targets }) else {
                continue
            }
            result.append(cleaned)
            if result.count == Self.maximumRecentLaunchCount { break }
        }
        return result
    }

    private func write(_ launches: [RecentLaunch]) {
        guard let data = try? PropertyListEncoder().encode(
            sanitized(launches)
        ) else { return }
        defaults.set(data, forKey: Self.recentLaunchesKey)
    }
}

@MainActor
enum MPVProcessManager {
    struct ValidatedTarget: Sendable {
        let original: String
        let resolved: String

        fileprivate init(original: String, resolved: String) {
            self.original = original
            self.resolved = resolved
        }
    }

    private nonisolated static let maximumWeblocSize = 1_048_576
    /// Foundation raises an uncatchable exception above 4,096 process arguments,
    /// and the launcher adds two of its own.
    static let maximumTargetCount = 4_094
    private static var persistence: MPVLaunchPersistence {
        MPVLaunchPersistence(defaults: .standard, recentDocuments: .system)
    }

    static var recentLaunches: [MPVLaunchPersistence.RecentLaunch] {
        persistence.recentLaunches
    }

    static func removeRecentLaunch(
        _ launch: MPVLaunchPersistence.RecentLaunch
    ) {
        persistence.remove(launch)
    }

    static func clearRecentLaunches() {
        persistence.clear()
    }

    static func reconcileRecentDocuments() {
        persistence.reconcileRecentDocuments()
    }

    static func findMPVURL() -> URL? {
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
            (try? MPVPlayerBundle.validateExecutable(URL(fileURLWithPath: path))) != nil
        }.map(URL.init(fileURLWithPath:))
    }

    nonisolated static func normalizedTarget(_ target: String) -> String {
        var normalized = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fileURL = URL(string: normalized), fileURL.isFileURL,
           isLocalFileURL(fileURL) {
            normalized = fileURL.path
        }
        if normalized.hasPrefix("~/") {
            normalized = NSString(string: normalized).expandingTildeInPath
        }
        return normalized
    }

    /// Keep URL authority intact until central validation, including file URLs.
    nonisolated static func inputTarget(from url: URL) -> String {
        url.absoluteString
    }

    nonisolated static func isLocalFileURL(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return url.isFileURL && (host.isEmpty || host == "localhost")
            && url.user == nil && url.password == nil && url.port == nil
            && url.path.hasPrefix("/")
    }

    /// Normalizes text from explicit URL entry points, not general launch input.
    nonisolated static func normalizedWebURLInput(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        if trimmed.hasPrefix("//") {
            return "https:\(trimmed)"
        }

        if let scheme = URLComponents(string: trimmed)?.scheme {
            // Foundation parses example.com:8443 as an opaque URL scheme.
            // At explicit web entry points, a qualified host (or localhost)
            // followed by a numeric port is instead a scheme-less address.
            let port = trimmed.dropFirst(scheme.count + 1)
                .prefix { $0 != "/" && $0 != "?" && $0 != "#" }
            if (scheme.contains(".") || scheme.lowercased() == "localhost"),
               !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return "https://\(trimmed)"
            }
            return trimmed
        }

        // URLComponents rejects some text with an explicit scheme, such as a
        // host containing a space. Let validation report it unchanged.
        guard trimmed.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) == nil else {
            return trimmed
        }
        return "https://\(trimmed)"
    }

    private nonisolated static func targetResolution(
        _ target: String, recentLinks: MPVRecentLinks
    ) -> Result<String, MPVLaunchFailure> {
        let input = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.contains("\0") else { return .failure(Self.invalidNULTarget) }
        let normalized: String
        if let exactPath = existingAbsolutePath(target) {
            normalized = exactPath
        } else {
            switch localFileTarget(input) {
            // A decoded file URL is exact; whitespace in it belongs to the name.
            case .success(let value): normalized = value == input ? normalizedTarget(input) : value
            case .failure(let failure): return .failure(failure)
            }
        }
        guard !normalized.contains("\0") else { return .failure(Self.invalidNULTarget) }
        // Dock entries for URLs are shortcuts without the extension.
        guard normalized.hasPrefix("/"),
              normalized.lowercased().hasSuffix(".webloc") || recentLinks.owns(normalized) else {
            return .success(normalized)
        }

        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(
            atPath: normalized,
            isDirectory: &isDirectory
        ), !isDirectory.boolValue else {
            // Let normal target validation report a missing file, or pass
            // through the extremely rare directory whose name ends in .webloc.
            return .success(normalized)
        }

        guard fileManager.isReadableFile(atPath: normalized) else {
            return .failure(MPVLaunchFailure(
                title: "Internet shortcut isn’t readable",
                message: "mpv Launcher couldn’t read this .webloc file.",
                details: normalized
            ))
        }

        // Open without waiting for a FIFO writer, then inspect the descriptor
        // actually read. Symlinks to ordinary shortcuts remain supported.
        let descriptor = Darwin.open(normalized, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            return .failure(MPVLaunchFailure(
                title: "Couldn’t read internet shortcut",
                message: "mpv Launcher couldn’t read this .webloc file.",
                details: String(cString: strerror(errno))
            ))
        }
        let fileHandle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? fileHandle.close() }
        var before = stat()
        guard Darwin.fstat(descriptor, &before) == 0,
              (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            return .failure(MPVLaunchFailure(
                title: "Invalid internet shortcut",
                message: "mpv Launcher couldn’t verify this .webloc item as a regular file.",
                details: normalized
            ))
        }
        guard before.st_size <= maximumWeblocSize else {
            return .failure(MPVLaunchFailure(
                title: "Internet shortcut is too large",
                message: "This .webloc file exceeds the size limit and wasn’t opened.",
                details: "mpv Launcher accepts .webloc files up to 1 MiB."
            ))
        }

        let data: Data
        do {
            data = try readBoundedShortcut { try fileHandle.read(upToCount: $0) }
        } catch {
            return .failure(MPVLaunchFailure(
                title: "Couldn’t read internet shortcut",
                message: "mpv Launcher couldn’t read this .webloc file.",
                details: error.localizedDescription
            ))
        }
        var after = stat()
        guard Darwin.fstat(descriptor, &after) == 0,
              isUnchangedShortcut(before: before, after: after, readByteCount: data.count) else {
            return .failure(MPVLaunchFailure(
                title: "Couldn’t verify internet shortcut",
                message: "mpv Launcher couldn’t confirm that this .webloc file stayed unchanged while reading it.",
                details: "Try opening the shortcut again."
            ))
        }

        guard
            let propertyList = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            ),
            let dictionary = propertyList as? [String: Any],
            let actualURL = dictionary["URL"] as? String
        else {
            return .failure(MPVLaunchFailure(
                title: "Invalid internet shortcut",
                message: "This .webloc file doesn’t contain a usable URL.",
                details: normalized
            ))
        }

        let trimmedURL = actualURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            return .failure(MPVLaunchFailure(
                title: "Invalid internet shortcut",
                message: "This .webloc file doesn’t contain a usable URL.",
                details: normalized
            ))
        }
        return .success(trimmedURL)
    }

    /// Picker, Finder, and history paths are exact. Typed or dropped text that
    /// does not name an entry as written still gets normal trimming.
    private nonisolated static func existingAbsolutePath(_ target: String) -> String? {
        guard target.hasPrefix("/") else { return nil }
        var info = stat()
        return Darwin.lstat(target, &info) == 0 ? target : nil
    }

    /// A regular file read may return fewer bytes than requested without EOF.
    /// The extra byte detects growth while keeping every read and allocation bounded.
    nonisolated static func readBoundedShortcut(
        maximumSize: Int = maximumWeblocSize,
        read: (Int) throws -> Data?
    ) throws -> Data {
        var data = Data()
        while data.count <= maximumSize {
            guard let chunk = try read(maximumSize + 1 - data.count), !chunk.isEmpty else {
                break
            }
            data.append(chunk)
        }
        return data
    }

    nonisolated static func isUnchangedShortcut(
        before: stat, after: stat, readByteCount: Int
    ) -> Bool {
        readByteCount <= maximumWeblocSize && readByteCount == before.st_size
            && after.st_size == before.st_size
            && after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec
            && after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec
            && after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec
            && after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec
    }

    private nonisolated static func localFileTarget(
        _ input: String
    ) -> Result<String, MPVLaunchFailure> {
        guard input.lowercased().hasPrefix("file:") else { return .success(input) }
        guard input.removingPercentEncoding?.contains("\0") != true else {
            return .failure(Self.invalidNULTarget)
        }
        guard let url = URL(string: input), isLocalFileURL(url) else {
            return .failure(MPVLaunchFailure(
                title: "Invalid file URL",
                message: "Choose a local file or folder, or use a file URL with no host or with localhost as its host.",
                details: input
            ))
        }
        return .success(url.path)
    }

    private nonisolated static var invalidNULTarget: MPVLaunchFailure {
        MPVLaunchFailure(
            title: "Invalid item",
            message: "The item contains a null character and can’t be opened.",
            details: nil
        )
    }

    nonisolated static func validatedTarget(
        _ target: String
    ) -> Result<ValidatedTarget, MPVLaunchFailure> {
        validatedTarget(target, recentLinks: .default)
    }

    nonisolated static func validatedTarget(
        _ target: String, recentLinks: MPVRecentLinks
    ) -> Result<ValidatedTarget, MPVLaunchFailure> {
        var resolved: String
        switch targetResolution(target, recentLinks: recentLinks) {
        case .success(let target):
            resolved = target
        case .failure(let failure):
            return .failure(failure)
        }

        // A shortcut can itself contain a file URL. Validate that authority
        // without resolving another shortcut or reading its target a second time.
        switch localFileTarget(resolved) {
        case .success(let value): resolved = value
        case .failure(let failure): return .failure(failure)
        }
        guard !resolved.contains("\0") else { return .failure(Self.invalidNULTarget) }
        guard !resolved.isEmpty else {
            return .failure(MPVLaunchFailure(
                title: "Nothing to open",
                message: "Enter a URL or choose a file or folder.",
                details: nil
            ))
        }

        if resolved.hasPrefix("/") {
            let unreadableItem = MPVLaunchFailure(
                title: "Item isn’t readable",
                message: "mpv Launcher couldn’t read “\(resolved)”.",
                details: "Check the item’s permissions and try again."
            )
            var info = stat()
            let itemExists = stat(resolved, &info) == 0
            let lookupError = errno
            if itemExists {
                guard FileManager.default.isReadableFile(atPath: resolved) else {
                    return .failure(unreadableItem)
                }
                return .success(ValidatedTarget(original: target, resolved: resolved))
            }
            if lookupError == EACCES || lookupError == EPERM { return .failure(unreadableItem) }
            return .failure(MPVLaunchFailure(
                title: "Item not found",
                message: "The selected item couldn’t be found.",
                details: resolved
            ))
        }

        // Apps opened from Finder or the Dock start in /, so a relative path
        // has no meaningful base and could open an unrelated system item.
        if resolved.hasPrefix("./") || resolved.hasPrefix("../") {
            return .failure(MPVLaunchFailure(
                title: "Full path needed",
                message: "“\(resolved)” is a relative path.",
                details: "Enter a path that starts with / or ~/."
            ))
        }

        guard !resolved.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            return .failure(MPVLaunchFailure(
                title: "Invalid URL",
                message: "The URL contains a line break or another control character.",
                details: "Enter one URL at a time."
            ))
        }

        guard let components = URLComponents(string: resolved),
              let scheme = components.scheme,
              !scheme.isEmpty else {
            return .failure(MPVLaunchFailure(
                title: "Invalid URL",
                message: "“\(resolved)” isn’t a complete URL or a full path.",
                details: "Choose a file or folder, or include a URL scheme such as https://."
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
                message: "mpv Launcher couldn’t read this URL.",
                details: resolved
            ))
        }

        // Reconciling can rename or delete a Dock link, so Retry uses its URL.
        let input = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRecentLink = (try? localFileTarget(input).get())
            .map { recentLinks.owns(normalizedTarget($0)) } ?? false
        return .success(ValidatedTarget(original: isRecentLink ? resolved : target, resolved: resolved))
    }

    static func launch(
        validatedTargets: [ValidatedTarget],
        historyMode: MPVLaunchPersistence.HistoryMode = .record,
        executableURL: URL? = nil,
        playerBundleRoots: [URL] = MPVPlayerBundle.defaultRoots,
        persistenceOverride: MPVLaunchPersistence? = nil,
        onProgress: @MainActor @escaping @Sendable (MPVLaunchSession.Progress) -> Void = { _ in },
        onReady: @MainActor @escaping @Sendable () -> Void,
        onFailure: @MainActor @escaping @Sendable (MPVLaunchFailure) -> Void
    ) -> MPVLaunchSession? {
        guard !validatedTargets.isEmpty else {
            onFailure(MPVLaunchFailure(
                title: "Nothing to open",
                message: "Choose files or folders, or enter a URL.",
                details: nil
            ))
            return nil
        }

        guard validatedTargets.count <= maximumTargetCount else {
            onFailure(MPVLaunchFailure(
                title: "Too many items",
                message: "mpv Launcher can open up to \(maximumTargetCount.formatted()) items at once.",
                details: "Choose fewer items and try again."
            ))
            return nil
        }

        let resolvedTargets = validatedTargets.map(\.resolved)

        guard let mpvURL = executableURL ?? findMPVURL() else {
            onFailure(MPVLaunchFailure(
                title: "mpv not found",
                message: "mpv Launcher couldn’t find the mpv executable.",
                details: "Install mpv in /opt/homebrew/bin or /usr/local/bin, or add it to PATH."
            ))
            return nil
        }

        let launchPersistence = persistenceOverride ?? persistence
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = childSearchPath(inheriting: environment["PATH"])

        let playerURL: URL
        do {
            try MPVPlayerBundle.validateExecutable(mpvURL)
        } catch {
            onFailure(MPVLaunchFailure(title: "mpv couldn’t start",
                message: "The installed mpv executable cannot be used.", details: error.localizedDescription))
            return nil
        }
        do {
            playerURL = try MPVPlayerBundle.executable(for: mpvURL, roots: playerBundleRoots)
        } catch {
            onFailure(MPVLaunchFailure(title: "Couldn’t prepare mpv",
                message: "mpv Launcher couldn’t prepare the mpv app used for playback.",
                details: error.localizedDescription))
            return nil
        }
        do {
            let session = try MPVLaunchSession(
                executableURL: playerURL,
                targets: resolvedTargets,
                environment: environment,
                onProgress: onProgress,
                onReady: { sources in
                    // Store only the complete accepted submission. Reopening
                    // promotes an exact batch while preserving its title sources.
                    launchPersistence.store(
                        resolvedTargets, titleSources: sources, historyMode: historyMode
                    )
                    onReady()
                },
                onFailure: onFailure
            )
            try session.start()
            return session
        } catch {
            onFailure(MPVLaunchFailure(
                title: "mpv couldn’t start",
                message: "mpv Launcher couldn’t prepare or start mpv.",
                details: error.localizedDescription
            ))
            return nil
        }
    }

    nonisolated static func childSearchPath(inheriting path: String?) -> String {
        let inherited = (path ?? "").split(separator: ":").map(String.init)
        // An empty PATH component searches the working directory. GUI apps
        // often have no PATH; never introduce implicit local helper lookup.
        return (["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"] + inherited)
            .joined(separator: ":")
    }
}
