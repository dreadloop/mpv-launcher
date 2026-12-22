import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class DropAccumulator {
    static let missingErrorDescription =
        "No error details were provided for the unreadable item."

    private var targets: [String?]
    private var remainingCount: Int
    private var completedIndices: Set<Int> = []
    private var firstErrorDescription: String?

    init(count: Int) {
        targets = Array(repeating: nil, count: count)
        remainingCount = count
    }

    func record(
        target: String?,
        errorDescription: String?,
        at index: Int
    ) -> (targets: [String], errorDescription: String?)? {
        guard targets.indices.contains(index),
              completedIndices.insert(index).inserted else { return nil }
        targets[index] = target
        if target == nil,
           firstErrorDescription == nil,
           let errorDescription,
           !errorDescription.trimmingCharacters(
                in: .whitespacesAndNewlines
           ).isEmpty {
            firstErrorDescription = errorDescription
        }

        remainingCount -= 1
        guard remainingCount == 0 else { return nil }

        let loadedTargets = targets.compactMap { $0 }
        let dropErrorDescription = loadedTargets.count == targets.count
            ? nil
            : firstErrorDescription ?? Self.missingErrorDescription
        return (loadedTargets, dropErrorDescription)
    }
}

enum DropTargetLoader {
    // NSItemProvider predates Swift's Sendable annotations even though its
    // loading API invokes @Sendable callbacks. Keep that bridge local here.
    private struct SendableProvider: @unchecked Sendable {
        let value: NSItemProvider
    }

    static func loadTarget(
        from provider: NSItemProvider,
        completion: @escaping @Sendable (String?, String?) -> Void
    ) {
        let sendableProvider = SendableProvider(value: provider)

        _ = sendableProvider.value.loadObject(
            ofClass: URL.self
        ) { url, urlError in
            if let url {
                completion(
                    MPVProcessManager.inputTarget(from: url),
                    nil
                )
                return
            }

            guard sendableProvider.value.hasItemConformingToTypeIdentifier(
                UTType.plainText.identifier
            ) else {
                completion(nil, urlError?.localizedDescription)
                return
            }

            _ = sendableProvider.value.loadObject(ofClass: NSString.self) {
                string,
                textError in
                completion(
                    string.map(String.init),
                    (textError ?? urlError)?.localizedDescription
                )
            }
        }
    }
}

@MainActor
final class LauncherViewModel: ObservableObject {
    struct Dependencies {
        typealias Launch = @MainActor (
            [MPVProcessManager.ValidatedTarget],
            MPVLaunchPersistence.HistoryMode,
            @MainActor @escaping @Sendable (MPVLaunchSession.Progress) -> Void,
            @MainActor @escaping @Sendable () -> Void,
            @MainActor @escaping @Sendable (MPVLaunchFailure) -> Void
        ) -> (any MPVLaunchSessionControlling)?

        var validatedTarget: @MainActor (String) async -> Result<
            MPVProcessManager.ValidatedTarget,
            MPVLaunchFailure
        >
        var launch: Launch
        var recentLaunches: @MainActor () -> [
            MPVLaunchPersistence.RecentLaunch
        ]
        var removeRecentLaunch: @MainActor (
            MPVLaunchPersistence.RecentLaunch
        ) -> Void
        var clearRecentLaunches: @MainActor () -> Void
        var reconcileRecentDocuments: @MainActor () -> Void = {}
        var terminateApplication: @MainActor () -> Void
        /// Must restore a minimized window. AppKit never shows a sheet or alert
        /// that is requested while its window is minimized.
        var presentLauncher: @MainActor () -> Void
        var loadDropTarget: @MainActor (
            NSItemProvider, @escaping @Sendable (String?, String?) -> Void
        ) -> Void = { provider, completion in
            DropTargetLoader.loadTarget(from: provider, completion: completion)
        }
        var clipboardText: @MainActor () -> String? = {
            NSPasteboard.general.string(forType: .string)
        }
        var writeClipboard: @MainActor (String) -> Bool = { text in
            NSPasteboard.general.clearContents()
            return NSPasteboard.general.setString(text, forType: .string)
        }
        var localItemExists: @MainActor (URL) async -> Bool = { url in
            await RecentLocalItemProbe.shared.itemExists(url)
        }
        var revealInFinder: @MainActor (URL) -> Void = { url in
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
        var configDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/mpv", isDirectory: true)

        var chooseFiles: @MainActor () -> [URL]? = {
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = true
            panel.canChooseFiles = true
            panel.title = "Select Files or Folders for mpv"
            panel.prompt = "Open in mpv"
            return panel.runModal() == .OK ? panel.urls : nil
        }

        static var live: Self {
            Self(
                validatedTarget: { target in
                    await DispatchQueue.filesystemChecks.performBlocking {
                        MPVProcessManager.validatedTarget(target)
                    }
                },
                launch: { targets, historyMode, onProgress, onReady, onFailure in
                    MPVProcessManager.launch(
                        validatedTargets: targets,
                        historyMode: historyMode,
                        onProgress: onProgress,
                        onReady: onReady,
                        onFailure: onFailure
                    )
                },
                recentLaunches: { MPVProcessManager.recentLaunches },
                removeRecentLaunch: MPVProcessManager.removeRecentLaunch,
                clearRecentLaunches: MPVProcessManager.clearRecentLaunches,
                reconcileRecentDocuments: MPVProcessManager.reconcileRecentDocuments,
                terminateApplication: { NSApp.terminate(nil) },
                presentLauncher: {
                    (NSApp.delegate as? AppDelegate)?.showLauncherWindow()
                }
            )
        }
    }

    private struct PendingPartialLaunch {
        let targets: [MPVProcessManager.ValidatedTarget]
        let historyMode: MPVLaunchPersistence.HistoryMode
    }

    enum LoadingStatus: Equatable {
        case preparing
        case readingDroppedItems
        case checkingItems
        case connecting
        case waitingForMedia
        case mediaLoaded

        var message: String {
            switch self {
            case .preparing: "Preparing launch…"
            case .readingDroppedItems: "Reading dropped items…"
            case .checkingItems: "Checking items…"
            case .connecting: "Connecting to mpv…"
            case .waitingForMedia: "Waiting for media to load…"
            case .mediaLoaded: "Media loaded. Finishing launch…"
            }
        }
    }

    enum LaunchState {
        case idle
        // Retry uses `targets`; the screen shows `displayTargets`, which hold
        // resolved values once validation succeeds.
        case loading(targets: [String], displayTargets: [String], status: LoadingStatus)
        case failure(targets: [String], error: MPVLaunchFailure)
    }

    @Published var isShowingURLSheet = false {
        didSet {
            guard !isShowingURLSheet else { return }
            let completion = deferredValidationCompletion
            deferredValidationCompletion = nil
            completion?()
        }
    }
    @Published var inputURL = ""
    @Published var isTargeted = false
    @Published var isShowingClearRecentConfirmation = false
    struct RecentActionError {
        let title: String
        let message: String
    }
    @Published var recentActionError: RecentActionError?
    @Published private(set) var recentLaunches: [
        MPVLaunchPersistence.RecentLaunch
    ]
    var hasRecentLaunches: Bool { !recentLaunches.isEmpty }
    @Published var isShowingConfigCreationAlert = false
    @Published var isShowingConfigDirectoryError = false
    @Published var isShowingPartialValidationAlert = false
    @Published private(set) var configDirectoryErrorMessage = ""
    @Published private(set) var partialValidationMessage = ""
    @Published private(set) var launchState: LaunchState = .idle

    private let dependencies: Dependencies
    private var launchSession: (any MPVLaunchSessionControlling)?
    private var pendingPartialLaunch: PendingPartialLaunch?
    private var pendingDropID: UUID?
    private var validationTask: Task<Void, Never>?
    private var loadingStatusTask: Task<Void, Never>?
    private var requestedLoadingStatus: LoadingStatus?
    private var deferredValidationCompletion: (() -> Void)?
    private(set) var isValidating = false
    private var sessionID = UUID()
    private var inputID = UUID()
    private var recentActionID = UUID()
    private var retryHistoryMode: MPVLaunchPersistence.HistoryMode = .record
    private var needsRecentDocumentReconcile = false

    init(dependencies: Dependencies = .live) {
        self.dependencies = dependencies
        recentLaunches = dependencies.recentLaunches()
    }

    func launch(_ target: String, historyMode: MPVLaunchPersistence.HistoryMode = .record) {
        launch([target], historyMode: historyMode)
    }

    func launchURL(_ target: String, historyMode: MPVLaunchPersistence.HistoryMode = .record) {
        launch(
            MPVProcessManager.normalizedWebURLInput(target),
            historyMode: historyMode
        )
    }

    func launch(_ targets: [String], historyMode: MPVLaunchPersistence.HistoryMode = .record) {
        launch(targets, historyMode: historyMode, initialStatus: .preparing)
    }

    private func launch(
        _ targets: [String], historyMode: MPVLaunchPersistence.HistoryMode, initialStatus: LoadingStatus
    ) {
        beginInput()
        retryHistoryMode = historyMode

        let operationID = sessionID
        isValidating = true
        launchState = .loading(
            targets: targets,
            displayTargets: targets,
            status: initialStatus
        )
        requestLoadingStatus(.checkingItems, for: operationID)
        validationTask = Task { [weak self] in
            await self?.validate(targets, historyMode: historyMode, operationID: operationID)
        }
    }

    private func validate(_ targets: [String], historyMode: MPVLaunchPersistence.HistoryMode, operationID: UUID) async {
        var validTargets: [MPVProcessManager.ValidatedTarget] = []
        var skippedItems: [(target: String, failure: MPVLaunchFailure)] = []

        for target in targets {
            guard !Task.isCancelled, sessionID == operationID else { return }
            switch await dependencies.validatedTarget(target) {
            case .success(let validTarget):
                validTargets.append(validTarget)
            case .failure(let failure):
                skippedItems.append((target, failure))
            }
        }

        guard !Task.isCancelled, sessionID == operationID else { return }
        isValidating = false
        validationTask = nil
        if isShowingURLSheet {
            deferredValidationCompletion = { [weak self] in
                self?.finishValidation(
                    targets, validTargets: validTargets, skippedItems: skippedItems,
                    historyMode: historyMode, operationID: operationID
                )
            }
            return
        }
        finishValidation(
            targets, validTargets: validTargets, skippedItems: skippedItems,
            historyMode: historyMode, operationID: operationID
        )
    }

    private func finishValidation(
        _ targets: [String],
        validTargets: [MPVProcessManager.ValidatedTarget],
        skippedItems: [(target: String, failure: MPVLaunchFailure)],
        historyMode: MPVLaunchPersistence.HistoryMode,
        operationID: UUID
    ) {
        guard sessionID == operationID else { return }
        cancelLoadingStatusUpdate()
        if !validTargets.isEmpty, !skippedItems.isEmpty {
            launchState = .idle
            pendingPartialLaunch = PendingPartialLaunch(
                targets: validTargets,
                historyMode: historyMode
            )
            partialValidationMessage = partialValidationDescription(
                skippedItems: skippedItems,
                validCount: validTargets.count
            )
            dependencies.presentLauncher()
            isShowingPartialValidationAlert = true
            return
        }

        guard !validTargets.isEmpty else {
            let failure = skippedItems.first?.failure ?? MPVLaunchFailure(
                title: "Nothing to open",
                message: "Choose files or folders, or enter a URL.",
                details: nil
            )
            showFailure(failure, targets: targets)
            return
        }

        startLaunch(validTargets, historyMode: historyMode)
    }

    func openRemainingItems() {
        guard let pendingPartialLaunch else { return }
        clearPendingPartialLaunch()
        startLaunch(
            pendingPartialLaunch.targets,
            historyMode: pendingPartialLaunch.historyMode
        )
    }

    func cancelPartialLaunch() {
        clearPendingPartialLaunch()
    }

    private func startLaunch(
        _ targets: [MPVProcessManager.ValidatedTarget],
        historyMode: MPVLaunchPersistence.HistoryMode
    ) {
        if needsRecentDocumentReconcile {
            needsRecentDocumentReconcile = false
            dependencies.reconcileRecentDocuments()
        }
        let retryTargets = targets.map(\.original)
        let displayedStatus: LoadingStatus
        if case .loading(_, _, let status) = launchState {
            displayedStatus = status
        } else {
            displayedStatus = .preparing
        }
        launchState = .loading(
            targets: retryTargets,
            displayTargets: targets.map(\.resolved),
            status: displayedStatus
        )

        let currentSessionID = sessionID
        requestLoadingStatus(.connecting, for: currentSessionID)
        let session = dependencies.launch(
            targets,
            historyMode,
            { [weak self] progress in
                guard let self, self.sessionID == currentSessionID else { return }
                switch progress {
                case .connected, .fileStarted:
                    self.requestLoadingStatus(.waitingForMedia, for: currentSessionID)
                case .fileLoaded:
                    self.requestLoadingStatus(.mediaLoaded, for: currentSessionID)
                }
            },
            { [weak self] in
                guard let self, self.sessionID == currentSessionID else { return }
                self.cancelLoadingStatusUpdate()
                self.launchSession = nil
                self.sessionID = UUID()
                self.inputID = UUID()
                // Quit once mpv's handoff drain ends. Input that arrives first
                // wins; its own launch decides whether the app quits.
                let handoffInputID = self.inputID
                MPVLaunchSession.afterPendingHandoffs { [weak self] in
                    guard let self, self.inputID == handoffInputID else { return }
                    self.dependencies.terminateApplication()
                }
            },
            { [weak self] failure in
                guard let self, self.sessionID == currentSessionID else { return }
                self.cancelLoadingStatusUpdate()
                self.launchSession = nil
                self.sessionID = UUID()
                self.showFailure(failure, targets: retryTargets)
                self.reloadRecentLaunches()
            }
        )
        // Production can report a start failure synchronously. Do not install
        // a session after its callback has already finished the operation.
        if sessionID == currentSessionID, case .loading = launchState {
            launchSession = session
        }
    }

    func cancelLaunch() {
        beginInput()
    }

    func prepareForApplicationTermination() {
        invalidateRecentAction()
        cancelLoadingStatusUpdate()
        inputID = UUID()
        pendingDropID = nil
        deferredValidationCompletion = nil
        validationTask?.cancel()
        validationTask = nil
        isValidating = false
        sessionID = UUID()
        launchSession?.cancelForApplicationTermination()
        launchSession = nil
        clearPendingPartialLaunch()
    }

    func retryLaunch() {
        guard case .failure(let targets, _) = launchState,
              !targets.isEmpty else {
            return
        }
        launch(targets, historyMode: retryHistoryMode)
    }

    private func showFailure(_ failure: MPVLaunchFailure, targets: [String]) {
        launchState = .failure(targets: targets, error: failure)
        dependencies.presentLauncher()
    }

    func dismissFailure() {
        launchState = .idle
    }

    func openFilePicker() {
        dependencies.presentLauncher()
        invalidateRecentAction()
        cancelPendingDrop()
        dismissInputAlerts()
        inputID = UUID()
        let operationID = inputID
        if let urls = dependencies.chooseFiles(), inputID == operationID, !urls.isEmpty {
            launch(urls.map(\.path))
        }
    }

    func showURLInput() {
        dependencies.presentLauncher()
        guard !isShowingURLSheet else { return }
        invalidateRecentAction()
        inputID = UUID()
        cancelPendingDrop()
        inputURL = ""
        dismissInputAlerts()
        isShowingURLSheet = true
    }

    private func dismissInputAlerts() {
        clearPendingPartialLaunch()
        isShowingConfigCreationAlert = false
        isShowingConfigDirectoryError = false
        isShowingClearRecentConfirmation = false
    }

    func launchURLFromClipboard() {
        dependencies.presentLauncher()
        let target = dependencies.clipboardText()?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let target, !target.isEmpty else {
            beginInput()
            showFailure(MPVLaunchFailure(
                title: "No URL on clipboard",
                message: "Copy a URL, then try again.",
                details: nil
            ), targets: [])
            return
        }

        launchURL(target)
    }

    func pasteURLFromClipboard() {
        guard let text = dependencies.clipboardText() else { return }
        inputURL = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }

        beginInput()
        let dropID = UUID()
        pendingDropID = dropID
        let providerCount = providers.count
        launchState = .loading(
            targets: [], displayTargets: [], status: .preparing
        )
        requestLoadingStatus(.readingDroppedItems, for: sessionID)
        let accumulator = DropAccumulator(count: providerCount)

        for (index, provider) in providers.enumerated() {
            dependencies.loadDropTarget(provider) {
                [weak self] target, errorDescription in
                DispatchQueue.main.async {
                    guard let self, self.pendingDropID == dropID else { return }
                    guard let result = accumulator.record(
                        target: target,
                        errorDescription: errorDescription,
                        at: index
                    ) else {
                        return
                    }

                    self.pendingDropID = nil
                    if result.targets.count == providerCount {
                        let displayedStatus: LoadingStatus
                        if case .loading(_, _, let status) = self.launchState {
                            displayedStatus = status
                        } else {
                            displayedStatus = .preparing
                        }
                        self.launch(
                            result.targets, historyMode: .record,
                            initialStatus: displayedStatus
                        )
                    } else {
                        self.cancelLoadingStatusUpdate()
                        self.showFailure(MPVLaunchFailure(
                            title: "Couldn’t read dropped items",
                            message: "Some dropped items couldn’t be read. Use Open File… or Open URL… instead.",
                            details: result.errorDescription
                        ), targets: [])
                    }
                }
            }
        }
        return true
    }

    /// A launch at startup may be opening a Dock link, so reconciling waits
    /// until validation has read it.
    func reconcileRecentDocumentsIfIdle() {
        guard case .idle = launchState else {
            needsRecentDocumentReconcile = true
            return
        }
        dependencies.reconcileRecentDocuments()
    }

    func reopenMostRecentLaunch() {
        dependencies.presentLauncher()
        reloadRecentLaunches()
        guard let recentLaunch = recentLaunches.first else { return }
        reopenRecentLaunch(recentLaunch)
    }

    func reopenRecentLaunch(_ recentLaunch: MPVLaunchPersistence.RecentLaunch) {
        launch(recentLaunch.targets, historyMode: .reopen)
    }

    func removeRecentLaunch(_ recentLaunch: MPVLaunchPersistence.RecentLaunch) {
        invalidateRecentAction()
        dependencies.removeRecentLaunch(recentLaunch)
        reloadRecentLaunches()
    }

    func confirmClearRecentLaunches() {
        guard case .idle = launchState, !recentLaunches.isEmpty else { return }
        invalidateRecentAction()
        isShowingClearRecentConfirmation = true
    }

    func clearRecentLaunches() {
        invalidateRecentAction()
        isShowingClearRecentConfirmation = false
        dependencies.clearRecentLaunches()
        reloadRecentLaunches()
    }

    @discardableResult
    func copyFailureDetails() -> Bool {
        guard case .failure(_, let error) = launchState,
              let details = error.details, !details.isEmpty else { return false }
        return dependencies.writeClipboard(details)
    }

    func performRecentTargetAction(
        for launch: MPVLaunchPersistence.RecentLaunch, at index: Int
    ) async {
        guard !Task.isCancelled, canPerformRecentAction(for: launch),
              launch.targets.indices.contains(index),
              let action = RecentTargetAction.classify(launch.targets[index]) else { return }
        recentActionError = nil
        let actionID = UUID()
        recentActionID = actionID
        let currentInputID = inputID

        switch action {
        case .copyURL(let text):
            if !dependencies.writeClipboard(text) {
                dependencies.presentLauncher()
                recentActionError = RecentActionError(
                    title: "Couldn’t copy URL",
                    message: "The clipboard couldn’t accept the URL. Try copying it again."
                )
            }
        case .reveal(let url):
            let exists = await dependencies.localItemExists(url)
            guard !Task.isCancelled, recentActionID == actionID,
                  inputID == currentInputID, canPerformRecentAction(for: launch) else { return }
            if exists {
                dependencies.revealInFinder(url)
            } else {
                dependencies.presentLauncher()
                recentActionError = RecentActionError(
                    title: "Couldn’t reveal item",
                    message: "The item no longer exists or is unavailable. Reconnect its disk or check its location, then try again."
                )
            }
        }
    }

    private func canPerformRecentAction(for launch: MPVLaunchPersistence.RecentLaunch) -> Bool {
        guard case .idle = launchState else { return false }
        // History deduplicates ordered target arrays. Optional display titles
        // can change without changing the batch's identity.
        return !isShowingURLSheet
            && !isShowingConfigCreationAlert && !isShowingConfigDirectoryError
            && !isShowingPartialValidationAlert && !isShowingClearRecentConfirmation
            && recentActionError == nil
            && recentLaunches.contains(where: { $0.targets == launch.targets })
    }

    func openMPVConfigDirectory() {
        invalidateRecentAction()
        isShowingClearRecentConfirmation = false
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: mpvConfigDirectory.path,
            isDirectory: &isDirectory
        )

        guard exists, isDirectory.boolValue else {
            dependencies.presentLauncher()
            isShowingConfigCreationAlert = true
            return
        }

        openConfigDirectoryInFinder()
    }

    func createMPVConfigDirectory() {
        invalidateRecentAction()
        do {
            try FileManager.default.createDirectory(
                at: mpvConfigDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            showConfigDirectoryError(
                "mpv Launcher couldn’t create “\(mpvConfigDirectory.path)”.\n\n\(error.localizedDescription)"
            )
            return
        }

        openConfigDirectoryInFinder()
    }

    private var mpvConfigDirectory: URL {
        dependencies.configDirectory
    }

    private func openConfigDirectoryInFinder() {
        guard NSWorkspace.shared.open(mpvConfigDirectory) else {
            showConfigDirectoryError(
                "Finder couldn’t open “\(mpvConfigDirectory.path)”. Check that the folder is accessible, then try again."
            )
            return
        }
    }

    private func showConfigDirectoryError(_ message: String) {
        configDirectoryErrorMessage = message
        dependencies.presentLauncher()
        isShowingConfigDirectoryError = true
    }

    private func beginInput() {
        invalidateRecentAction()
        cancelLoadingStatusUpdate()
        inputID = UUID()
        pendingDropID = nil
        deferredValidationCompletion = nil
        validationTask?.cancel()
        validationTask = nil
        isValidating = false
        cancelActiveLaunch()
        clearPendingPartialLaunch()
        isShowingURLSheet = false
        isShowingClearRecentConfirmation = false
        isShowingConfigCreationAlert = false
        isShowingConfigDirectoryError = false
        retryHistoryMode = .record
        launchState = .idle
    }

    private func invalidateRecentAction() {
        recentActionID = UUID()
        recentActionError = nil
    }

    private func cancelPendingDrop() {
        guard pendingDropID != nil else { return }
        cancelLoadingStatusUpdate()
        pendingDropID = nil
        launchState = .idle
    }

    private func cancelLoadingStatusUpdate() {
        loadingStatusTask?.cancel()
        loadingStatusTask = nil
        requestedLoadingStatus = nil
    }

    private func requestLoadingStatus(_ status: LoadingStatus, for operationID: UUID) {
        guard sessionID == operationID,
              case .loading(_, _, let displayedStatus) = launchState else { return }
        guard requestedLoadingStatus != status else { return }
        cancelLoadingStatusUpdate()
        guard displayedStatus != status else { return }
        requestedLoadingStatus = status
        loadingStatusTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: 300_000_000) }
            catch { return }
            guard let self, self.sessionID == operationID,
                  case .loading(let targets, let displayTargets, _) = self.launchState else { return }
            self.loadingStatusTask = nil
            self.requestedLoadingStatus = nil
            self.launchState = .loading(
                targets: targets, displayTargets: displayTargets, status: status
            )
        }
    }

    private func cancelActiveLaunch() {
        sessionID = UUID()
        let session = launchSession
        launchSession = nil
        session?.cancel()
    }

    private func clearPendingPartialLaunch() {
        pendingPartialLaunch = nil
        partialValidationMessage = ""
        isShowingPartialValidationAlert = false
    }

    private func reloadRecentLaunches() {
        recentLaunches = dependencies.recentLaunches()
    }

    private func partialValidationDescription(
        skippedItems: [(target: String, failure: MPVLaunchFailure)],
        validCount: Int
    ) -> String {
        let maximumListedItems = 5
        var lines = skippedItems.prefix(maximumListedItems).map { item in
            "• \(displayName(for: item.target)): \(item.failure.message)"
        }

        if skippedItems.count > maximumListedItems {
            let remainingCount = skippedItems.count - maximumListedItems
            let remainingWord = remainingCount == 1 ? "item" : "items"
            lines.append(
                "• \(remainingCount) more \(remainingWord)"
            )
        }

        let skippedWord = skippedItems.count == 1 ? "item" : "items"
        let itemWord = validCount == 1 ? "item" : "items"
        return """
        \(skippedItems.count) \(skippedWord) can’t be opened:

        \(lines.joined(separator: "\n"))

        Skip \(skippedItems.count == 1 ? "it" : "them") and open the remaining \(validCount) \(itemWord)?
        """
    }

    private func displayName(for target: String) -> String {
        let normalized = MPVProcessManager.normalizedTarget(target)
        if normalized.hasPrefix("/")
            || normalized.hasPrefix("./")
            || normalized.hasPrefix("../") {
            return URL(fileURLWithPath: normalized).lastPathComponent
        }
        return normalized
    }
}

@MainActor
final class RecentLocalItemProbe {
    static let shared = RecentLocalItemProbe()

    private let timeoutNanoseconds: UInt64
    private let check: @Sendable (URL) async -> Bool
    private var inFlightID: UUID?
    private var waiter: CheckedContinuation<Bool, Never>?
    private var timeoutTask: Task<Void, Never>?

    init(
        timeoutNanoseconds: UInt64 = 5_000_000_000,
        check: @escaping @Sendable (URL) async -> Bool = { url in
            await DispatchQueue.filesystemChecks.performBlocking { existsOnDisk(url) }
        }
    ) {
        self.timeoutNanoseconds = timeoutNanoseconds
        self.check = check
    }

    func itemExists(_ url: URL) async -> Bool {
        // A timeout cannot interrupt a filesystem syscall. Keep its slot until
        // it returns so repeated requests cannot accumulate blocked workers.
        guard inFlightID == nil, !Task.isCancelled else { return false }
        let id = UUID()
        inFlightID = id
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    inFlightID = nil
                    continuation.resume(returning: false)
                    return
                }
                waiter = continuation
                let check = self.check
                Task {
                    let result = await check(url)
                    self.finishCheck(result, id: id)
                }
                timeoutTask = Task {
                    do { try await Task.sleep(nanoseconds: timeoutNanoseconds) }
                    catch { return }
                    finishWaiter(false, id: id)
                }
            }
        } onCancel: {
            Task { @MainActor in self.finishWaiter(false, id: id) }
        }
    }

    private func finishCheck(_ result: Bool, id: UUID) {
        guard inFlightID == id else { return }
        finishWaiter(result, id: id)
        inFlightID = nil
    }

    private func finishWaiter(_ result: Bool, id: UUID) {
        guard inFlightID == id else { return }
        timeoutTask?.cancel()
        timeoutTask = nil
        let continuation = waiter
        waiter = nil
        continuation?.resume(returning: result)
    }

    private nonisolated static func existsOnDisk(_ url: URL) -> Bool {
        guard !url.path.contains("\0") else { return false }
        var metadata = stat()
        // Reveal the directory entry itself, including a dangling symlink.
        return url.path.withCString { Darwin.lstat($0, &metadata) == 0 }
    }
}
