import Foundation
import AppKit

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

    /// How long a handoff waits for mpv to confirm the detach requests. mpv
    /// normally answers within milliseconds, even after a megabyte of backlog.
    /// The bound keeps a stuck mpv from holding the launcher open; past it, the
    /// quit hang the drain prevents could return.
    static let detachDrainNanoseconds: UInt64 = 500_000_000

    /// How long a successful handoff waits for a pending identity record to
    /// settle. A lookup slower than this keeps the best names available.
    static let canonicalTitleWaitNanoseconds: UInt64 = 1_000_000_000

    /// mpv reports tags and script updates just after file-loaded. A window that
    /// already exists must not end observation before they arrive.
    static let loadedMetadataSettleNanoseconds: UInt64 = 150_000_000

    enum Progress: Equatable, Sendable {
        case connected
        case fileStarted
        case fileLoaded
    }

    typealias SignalChild = @MainActor @Sendable (MPVChildIdentity, Int32) -> MPVChildIdentity.SignalResult

    private let process: MPVChildProcess
    private let control: MPVControlChannel
    private let childEnvironment: [String: String]
    private let childDirectoryURL: URL?
    private let captureIdentity: @MainActor (pid_t) -> MPVChildIdentity?
    private let signalChild: SignalChild
    private let windowIsVisible: @MainActor (pid_t) -> Bool
    private let metadataSettleNanoseconds: UInt64
    private let connectionDeadlineNanoseconds: UInt64
    private let beginActivity: @MainActor (String) -> NSObjectProtocol
    private let endActivity: @MainActor (NSObjectProtocol) -> Void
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
    private var currentIdentity: MPVIPCMessages.MediaIdentity?
    private var canonicalTitleWaitTask: Task<Void, Never>?
    private var diagnosticLog = MPVDiagnosticLogBuffer()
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

        startupOutput = try MPVStartupOutputCapture()
        control = try MPVControlChannel()
        // mpv reports through the inherited connection, so it never needs a
        // socket path and leaves any input-ipc-server setting to the user.
        process = MPVChildProcess(
            executableURL: executableURL,
            arguments: ["--input-ipc-client=fd://\(MPVControlChannel.childDescriptorNumber)", "--"] + targets
        )
        var childEnvironment = environment
        // Do not pass the launcher's bundle/service hints to the player.
        // Its executable bundle path establishes the separate macOS identity.
        childEnvironment.removeValue(forKey: "__CFBundleIdentifier")
        childEnvironment.removeValue(forKey: "XPC_SERVICE_NAME")
        let directory = Self.childWorkingDirectory(inherited: currentDirectoryPath, home: environment["HOME"])
        if let directory {
            // mpv's working-directory property prefers PWD over the real directory.
            childEnvironment["PWD"] = directory.path
        }
        self.childEnvironment = childEnvironment
        childDirectoryURL = directory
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
        process.terminationHandler = { [weak self] status, reason in
            Task { @MainActor [weak self] in
                await self?.processDidTerminate(status: status, reason: reason)
            }
        }

        do {
            // mpv's output goes to the capture, it talks on the child end, and
            // its standard input holds a copy of the launcher's end. mpv never
            // reads that input, and it gives its own helpers /dev/null instead.
            try process.run(
                environment: childEnvironment,
                currentDirectoryURL: childDirectoryURL,
                descriptors: [
                    STDIN_FILENO: control.descriptor,
                    STDOUT_FILENO: startupOutput.writer.fileDescriptor,
                    STDERR_FILENO: startupOutput.writer.fileDescriptor,
                    MPVControlChannel.childDescriptorNumber: control.childDescriptor
                ]
            )
            childIdentity = captureIdentity(process.processIdentifier)
        } catch {
            control.closeChildCopy()
            releaseResources()
            throw error
        }
        control.closeChildCopy()
        startupOutput.closeParentWriter()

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
        releaseResources()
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
            // The child is reaped only on the main actor, so this immediate
            // signal cannot reach a reused PID. Never substitute a delayed
            // raw-PID kill for identity-safe signaling.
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
        releaseResources()
        diagnosticLog.removeAll()
        onFailure(MPVLaunchFailure(
            title: "mpv couldn’t be stopped",
            message: "mpv did not respond to the stop request. Quit mpv before trying again.",
            details: "macOS could not safely force this pending process to quit."
        ))
    }

    var processIdentifier: Int32 {
        process.processIdentifier
    }

    var isProcessRunning: Bool {
        process.isRunning
    }

    var executableURL: URL? { process.executableURL }

    var launchArguments: [String] {
        process.arguments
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
        let control = self.control
        ipcTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            // A failed send can mean mpv already exited; its events still need reading.
            _ = await control.performBlocking { control.send(MPVIPCMessages.monitoringRequests) }
            if let unread = await Self.readIPCEvents(from: control, session: self),
               await self.phase == .succeeded {
                await control.performBlocking { Self.drainUntilDetached(control, startingWith: unread) }
            }
            await self.controlConnectionDidClose()
        }
    }

    private func controlConnectionDidClose() {
        isIPCConnected = false
        // mpv keeps its end open until it exits, so an early close normally
        // precedes the exit. Bound the wait in case mpv keeps running.
        if phase == .observing, process.isRunning, !outcomeTracker.didLoadFile {
            scheduleIPCStartupTimeout()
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

    /// mpv's control thread blocks writing once nobody reads, and mpv waits for
    /// that thread before quitting. After handoff, discard everything until mpv
    /// answers the detach requests' last command; nothing follows that reply.
    private nonisolated static func drainUntilDetached(
        _ control: MPVControlChannel, startingWith unread: [UInt8]
    ) {
        let marker = MPVIPCMessages.detachMarker
        var window = unread
        if window.firstRange(of: marker) != nil { return }
        while let chunk = control.receive(maximumCount: 65_536), !chunk.isEmpty {
            window += chunk
            if window.firstRange(of: marker) != nil { return }
            window = Array(window.suffix(marker.count - 1))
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
                    ? "mpv’s control connection closed before any item loaded."
                    : "mpv Launcher couldn’t establish a control connection to check whether an item loaded."
            )
        }
    }

    /// Returns nil once mpv confirms the detach requests sent at handoff.
    /// Otherwise returns the unread tail, so a drain can still find a reply
    /// split across reads.
    private nonisolated static func readIPCEvents(
        from control: MPVControlChannel,
        session: MPVLaunchSession
    ) async -> [UInt8]? {
        var pending = Data()
        var didReceiveMessage = false

        while !Task.isCancelled, await session.phase == .observing {
            guard let chunk = await control.performBlocking({ control.receive(maximumCount: 4096) }),
                  !chunk.isEmpty else { return unread(pending) }
            // Previously buffered bytes have already been searched. Scanning
            // them again for each read makes a long frame quadratic to parse.
            var searchStart = pending.endIndex
            pending.append(contentsOf: chunk)

            while let newline = pending[searchStart...].firstIndex(of: 0x0A) {
                let line = pending.prefix(upTo: newline)
                guard line.count <= MPVIPCMessages.maximumMessageSize else {
                    await session.handleIPCEvent(.monitoringFailed(
                        "mpv’s control socket sent an oversized message."
                    ))
                    return unread(pending)
                }
                if MPVIPCMessages.isDetachConfirmation(Data(line)) { return nil }
                pending.removeSubrange(...newline)
                searchStart = pending.startIndex
                if !didReceiveMessage {
                    didReceiveMessage = true
                    await session.recordIPCConnected()
                }
                if let event = MPVIPCMessages.parse(Data(line)) {
                    await session.handleIPCEvent(event)
                }
            }

            guard pending.count <= MPVIPCMessages.maximumMessageSize else {
                await session.handleIPCEvent(.monitoringFailed(
                    "mpv’s control socket sent an oversized unterminated message."
                ))
                return unread(pending)
            }
        }
        return unread(pending)

        func unread(_ pending: Data) -> [UInt8] {
            Array(pending.suffix(MPVIPCMessages.detachMarker.count - 1))
        }
    }

    private func handleIPCEvent(_ event: MPVIPCMessages.Event) {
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
        // Keep the reader until mpv confirms it will send nothing more; see
        // drainUntilDetached. The bound covers an mpv that never answers.
        control.sendWithoutWaiting(MPVIPCMessages.detachRequests)
        let reader = ipcTask
        ipcTask = nil
        stopObserving(keepingReader: true)
        diagnosticLog.removeAll()
        releaseResources()
        let control = self.control
        let handoffID = UUID()
        Self.pendingHandoffs[handoffID] = Task { @MainActor in
            let deadline = Task { @MainActor in
                do { try await Task.sleep(nanoseconds: Self.detachDrainNanoseconds) } catch { return }
                control.wake()
            }
            await reader?.value
            deadline.cancel()
            control.wake()
            Self.pendingHandoffs[handoffID] = nil
        }
        // Report success in this same turn, so cancellation and new input can
        // never see an accepted launch that is not yet reported. The app waits
        // for the drain before it exits; see afterPendingHandoffs.
        onReady(acceptedTitleSources)
    }

    /// Handoffs whose reader is still draining mpv's replies.
    private static var pendingHandoffs: [UUID: Task<Void, Never>] = [:]

    static var hasPendingHandoffs: Bool { !pendingHandoffs.isEmpty }

    /// Runs `body` once every current drain ends, each within
    /// detachDrainNanoseconds. Never wait for a drain synchronously: success is
    /// often reported from main-actor code the drain itself needs to resume.
    static func afterPendingHandoffs(_ body: @escaping @MainActor () -> Void) {
        let handoffs = Array(pendingHandoffs.values)
        Task { @MainActor in
            for handoff in handoffs { await handoff.value }
            body()
        }
    }

    private func processDidTerminate(
        status: Int32,
        reason: MPVChildProcess.TerminationReason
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
            guard !Task.isCancelled else { return }
            self?.control.wake()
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
        releaseResources()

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

    private func stopObserving(keepingReader: Bool = false) {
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
        if !keepingReader {
            ipcTask?.cancel()
            ipcTask = nil
            control.wake()
        }
        if let activity = appNapActivity {
            endActivity(activity)
            appNapActivity = nil
        }
    }

    private func releaseResources() {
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
