import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import Darwin

private extension Color {
    /// Fills and tints, including white-text prominent buttons.
    static let mpvPurple = Color(
        red: 0.56,
        green: 0.33,
        blue: 0.71
    )

    /// Purple text and glyphs. Dark mode lightens the brand purple so small
    /// text stays readable on dark backgrounds.
    static let mpvPurpleText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(red: 0.76, green: 0.60, blue: 0.91, alpha: 1)
            : NSColor(red: 0.56, green: 0.33, blue: 0.71, alpha: 1)
    })
}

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
        var activateApplication: @MainActor () -> Void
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
                    await Task.detached(priority: .userInitiated) {
                        MPVProcessManager.validatedTarget(target)
                    }.value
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
                activateApplication: {
                    NSApp.activate(ignoringOtherApps: true)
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
        case reconnecting
        case mediaLoaded

        var message: String {
            switch self {
            case .preparing: "Preparing launch…"
            case .readingDroppedItems: "Reading dropped items…"
            case .checkingItems: "Checking items…"
            case .connecting: "Connecting to mpv…"
            case .waitingForMedia: "Waiting for media to load…"
            case .reconnecting: "Reconnecting to mpv…"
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
    @Published var hasRecentLaunches: Bool
    @Published var isShowingRecentLaunchesPage = false {
        didSet {
            if !isShowingRecentLaunchesPage {
                invalidateRecentAction()
                isShowingClearRecentConfirmation = false
            }
        }
    }
    @Published var isShowingClearRecentConfirmation = false
    struct RecentActionError {
        let title: String
        let message: String
    }
    @Published var recentActionError: RecentActionError?
    @Published private(set) var recentLaunches: [
        MPVLaunchPersistence.RecentLaunch
    ]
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
        let launches = dependencies.recentLaunches()
        recentLaunches = launches
        hasRecentLaunches = !launches.isEmpty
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
            isShowingPartialValidationAlert = true
            return
        }

        guard !validTargets.isEmpty else {
            let failure = skippedItems.first?.failure ?? MPVLaunchFailure(
                title: "Nothing to open",
                message: "Choose files or folders, or enter a URL.",
                details: nil
            )
            launchState = .failure(
                targets: targets,
                error: failure
            )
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
                case .disconnected:
                    self.requestLoadingStatus(.reconnecting, for: currentSessionID)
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
                self.dependencies.terminateApplication()
            },
            { [weak self] failure in
                guard let self, self.sessionID == currentSessionID else { return }
                self.cancelLoadingStatusUpdate()
                self.launchSession = nil
                self.sessionID = UUID()
                self.launchState = .failure(
                    targets: retryTargets,
                    error: failure
                )
                self.reloadRecentLaunches()
                self.dependencies.activateApplication()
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

    func dismissFailure() {
        launchState = .idle
    }

    func openFilePicker() {
        invalidateRecentAction()
        cancelPendingDrop()
        inputID = UUID()
        let operationID = inputID
        if let urls = dependencies.chooseFiles(), inputID == operationID, !urls.isEmpty {
            launch(urls.map(\.path))
        }
    }

    func showURLInput() {
        invalidateRecentAction()
        inputID = UUID()
        cancelPendingDrop()
        inputURL = ""
        clearPendingPartialLaunch()
        isShowingConfigCreationAlert = false
        isShowingConfigDirectoryError = false
        isShowingClearRecentConfirmation = false
        isShowingURLSheet = true
    }

    func launchURLFromClipboard() {
        let target = dependencies.clipboardText()?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let target, !target.isEmpty else {
            beginInput()
            launchState = .failure(
                targets: [],
                error: MPVLaunchFailure(
                    title: "No URL on clipboard",
                    message: "Copy a URL, then try Paste URL again.",
                    details: nil
                )
            )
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
                        self.launchState = .failure(
                            targets: [],
                            error: MPVLaunchFailure(
                                title: "Couldn’t read dropped items",
                                message: "Some dropped items couldn’t be read. Use Open File… or Open URL… instead.",
                                details: result.errorDescription
                            )
                        )
                    }
                }
            }
        }
        return true
    }

    var canShowRecentLaunches: Bool {
        guard hasRecentLaunches else { return false }
        if case .loading = launchState { return pendingDropID != nil }
        return true
    }

    func showRecentLaunches() {
        guard canShowRecentLaunches else { return }
        invalidateRecentAction()
        inputID = UUID()
        cancelPendingDrop()
        reloadRecentLaunches()
        guard hasRecentLaunches else { return }
        launchState = .idle
        isShowingRecentLaunchesPage = true
    }

    func dismissRecentLaunches() {
        isShowingRecentLaunchesPage = false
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
        reloadRecentLaunches()
        guard let recentLaunch = recentLaunches.first else { return }
        reopenRecentLaunch(recentLaunch)
    }

    func reopenRecentLaunch(_ recentLaunch: MPVLaunchPersistence.RecentLaunch) {
        isShowingRecentLaunchesPage = false
        launch(recentLaunch.targets, historyMode: .reopen)
    }

    func removeRecentLaunch(_ recentLaunch: MPVLaunchPersistence.RecentLaunch) {
        invalidateRecentAction()
        dependencies.removeRecentLaunch(recentLaunch)
        reloadRecentLaunches()
    }

    func confirmClearRecentLaunches() {
        guard isShowingRecentLaunchesPage, !recentLaunches.isEmpty else { return }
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
                recentActionError = RecentActionError(
                    title: "Couldn’t reveal item",
                    message: "The item no longer exists or is unavailable. Reconnect its disk or check its location, then try again."
                )
            }
        }
    }

    private func canPerformRecentAction(for launch: MPVLaunchPersistence.RecentLaunch) -> Bool {
        // Rows on the launcher and the history page offer the same actions.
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
        isShowingRecentLaunchesPage = false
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
        hasRecentLaunches = !recentLaunches.isEmpty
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
        check: @escaping @Sendable (URL) async -> Bool = { existsOnDisk($0) }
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
                Task.detached(priority: .userInitiated) {
                    let result = await check(url)
                    await self.finishCheck(result, id: id)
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

enum RecentTargetAction: Equatable, Sendable {
    case copyURL(String)
    case reveal(URL)

    struct MenuItem: Identifiable, Equatable {
        let id: Int
        let label: String
        let action: RecentTargetAction
    }

    // History already contains resolved targets. Classification must not read
    // the filesystem or resolve shortcuts while displaying a row or menu.
    static func classify(_ target: String) -> Self? {
        let value = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("\0") else { return nil }
        if value.hasPrefix("/") {
            return .reveal(URL(fileURLWithPath: value, isDirectory: false))
        }
        guard let components = URLComponents(string: value),
              let scheme = components.scheme,
              let url = URL(string: value) else { return nil }
        if url.isFileURL {
            guard MPVProcessManager.isLocalFileURL(url),
                  value.removingPercentEncoding?.contains("\0") != true,
                  url.path.hasPrefix("/"), !url.path.contains("\0") else { return nil }
            return .reveal(URL(fileURLWithPath: url.path, isDirectory: false))
        }
        if ["http", "https", "ftp", "ftps", "rtmp", "rtsp"].contains(scheme.lowercased()),
           components.host?.isEmpty != false { return nil }
        return .copyURL(target)
    }

    static func menuItems(for launch: MPVLaunchPersistence.RecentLaunch) -> [MenuItem] {
        launch.targets.enumerated().compactMap { index, target in
            guard let action = classify(target) else { return nil }
            return MenuItem(
                id: index,
                label: "\(index + 1). \(RecentLaunchPresentation.targetLabel(target))",
                action: action
            )
        }
    }
}

enum RecentLaunchPresentation {
    struct Description: Equatable {
        let title: String
        let subtitle: String?
    }

    static func description(for launch: MPVLaunchPersistence.RecentLaunch) -> Description {
        guard let firstTarget = launch.targets.first else {
            return Description(title: "Recently opened item", subtitle: nil)
        }

        let firstLabel = targetLabel(firstTarget)
        let mediaTitle = launch.displayTitle
        guard launch.targets.count > 1 else {
            let title = mediaTitle ?? firstLabel
            // Like a network row's URL, a local row's subtitle says where the
            // item lives.
            if case .reveal(let url) = RecentTargetAction.classify(firstTarget) {
                return Description(title: title, subtitle: folderLabel(of: url))
            }
            return Description(title: title, subtitle: title != firstLabel ? firstLabel : nil)
        }

        return Description(
            title: mediaTitle ?? firstLabel,
            subtitle: "\(launch.targets.count) items"
        )
    }

    /// Splits `Show - S01E02 - Name` before its code, so a row can shorten the
    /// show and the episode text without losing the code between them.
    static func episodeTitleParts(_ title: String) -> (show: String, episode: String)? {
        guard let code = title.range(of: #" - S[0-9]+E[0-9]"#, options: .regularExpression),
              code.lowerBound > title.startIndex else { return nil }
        return (String(title[..<code.lowerBound]), String(title[code.lowerBound...]))
    }

    /// Rows truncate, so hovering gives the whole label and the exact filename.
    static func hoverText(for launch: MPVLaunchPersistence.RecentLaunch) -> String {
        let title = description(for: launch).title
        guard let filename = launch.displayFilename, filename != title else { return title }
        return "\(title)\n\(filename)"
    }

    enum Kind: Equatable {
        case local
        case network
        case batch
    }

    static func kind(of launch: MPVLaunchPersistence.RecentLaunch) -> Kind {
        guard launch.targets.count == 1 else { return .batch }
        if case .reveal = RecentTargetAction.classify(launch.targets[0]) { return .local }
        return .network
    }

    struct PendingItem: Equatable {
        let title: String
        let detail: String?
        /// Set for local items so the loading screen can show a file icon.
        let localURL: URL?
    }

    /// Summarizes a pending launch for the loading screen. Like history rows,
    /// this must not touch the filesystem, which can block on an offline volume.
    static func pendingItem(for targets: [String]) -> PendingItem? {
        guard let firstTarget = targets.first else { return nil }
        let title: String
        var location: String?
        var localURL: URL?
        switch RecentTargetAction.classify(firstTarget) {
        case .reveal(let url):
            title = targetLabel(firstTarget)
            localURL = url
            location = folderLabel(of: url)
        case .copyURL:
            title = targetLabel(firstTarget)
        case nil:
            title = firstTarget
        }

        let remainingCount = targets.count - 1
        let detail = remainingCount > 0
            ? "and \(remainingCount) more \(remainingCount == 1 ? "item" : "items")"
            : location
        return PendingItem(title: title, detail: detail, localURL: localURL)
    }

    /// The containing folder, abbreviated with a tilde. This is path
    /// arithmetic only; it must not touch a possibly offline volume.
    static func folderLabel(of url: URL) -> String {
        (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    static func targetLabel(_ target: String) -> String {
        if case .reveal(let url) = RecentTargetAction.classify(target) {
            let name = url.lastPathComponent
            return name.isEmpty ? "Local item" : name
        }

        if target.lowercased().hasPrefix("mpv://") {
            let nested = String(target.dropFirst("mpv://".count))
            return "mpv://\(networkLabel(nested))"
        }

        return networkLabel(target)
    }

    private static func networkLabel(_ target: String) -> String {
        guard let components = URLComponents(string: target),
              let scheme = components.scheme else {
            return "Recently opened item"
        }

        guard let host = components.host, !host.isEmpty else {
            return "\(scheme)://…"
        }

        let pathComponents = components.path
            .split(separator: "/")
            .suffix(2)
        let path = pathComponents.isEmpty
            ? ""
            : "/" + pathComponents.joined(separator: "/")
        let label = host + path
        if label.count <= 52 { return label }
        return String(label.prefix(49)) + "…"
    }
}

/// Keyboard selection for a Recently Opened list. The launcher starts with no
/// row so a stray Return or Backspace can't open or remove anything.
struct RecentListSelection: Equatable {
    typealias Launch = MPVLaunchPersistence.RecentLaunch

    enum Start: Equatable {
        case firstRow
        case noRow
    }

    let start: Start
    private(set) var launch: Launch?

    init(start: Start, launches: [Launch]) {
        self.start = start
        launch = start == .firstRow ? launches.first : nil
    }

    mutating func move(_ direction: MoveCommandDirection, in launches: [Launch]) {
        guard let launch, let index = launches.firstIndex(of: launch) else {
            self.launch = launches.first
            return
        }
        switch direction {
        case .up:
            self.launch = launches[max(0, index - 1)]
        case .down:
            self.launch = launches[min(launches.count - 1, index + 1)]
        default:
            break
        }
    }

    mutating func clear() {
        launch = nil
    }

    mutating func reconcile(with launches: [Launch]) {
        if let launch, launches.contains(launch) { return }
        launch = start == .firstRow ? launches.first : nil
    }

    mutating func didRemove(_ removed: Launch, at index: Int, remaining: [Launch]) {
        guard start == .firstRow || removed == launch else { return }
        launch = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)]
    }
}

struct ContentView: View {
    @ObservedObject var viewModel: LauncherViewModel
    @State private var backgroundClickCount = 0

    var body: some View {
        Group {
            switch viewModel.launchState {
            case .idle:
                if viewModel.isShowingRecentLaunchesPage {
                    RecentlyOpenedPage(viewModel: viewModel)
                } else {
                    LauncherPage(
                        viewModel: viewModel,
                        backgroundClickCount: backgroundClickCount
                    )
                }
            case .loading(_, let displayTargets, let status):
                LoadingView(
                    item: RecentLaunchPresentation.pendingItem(for: displayTargets),
                    status: status,
                    onCancel: viewModel.cancelLaunch
                )
            case .failure(let targets, let error):
                LaunchFailureView(
                    error: error,
                    onRetry: targets.isEmpty
                        ? nil
                        : { viewModel.retryLaunch() },
                    onBack: viewModel.dismissFailure,
                    onCopyDetails: viewModel.copyFailureDetails
                )
            }
        }
        .frame(
            width: WindowPlacement.contentSize.width,
            height: WindowPlacement.contentSize.height
        )
        // Controls handle their own clicks, so this only sees empty space.
        .contentShape(Rectangle())
        .onTapGesture { backgroundClickCount += 1 }
        .background(
            WindowFocusClearer(
                clickCount: backgroundClickCount,
                onTitleBarClick: { backgroundClickCount += 1 }
            )
            .frame(width: 0, height: 0)
        )
        .sheet(isPresented: $viewModel.isShowingURLSheet) {
            URLInputSheet(
                urlText: $viewModel.inputURL,
                onPaste: viewModel.pasteURLFromClipboard,
                onOpen: { target in
                    viewModel.launchURL(target)
                },
                onCancel: {
                    viewModel.isShowingURLSheet = false
                }
            )
        }
        .alert(
            "Some items can’t be opened",
            isPresented: $viewModel.isShowingPartialValidationAlert
        ) {
            Button("Cancel", role: .cancel, action: viewModel.cancelPartialLaunch)
            Button("Open Remaining", action: viewModel.openRemainingItems)
        } message: {
            Text(viewModel.partialValidationMessage)
        }
        .alert(
            "mpv config folder unavailable",
            isPresented: $viewModel.isShowingConfigCreationAlert
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Create Folder", action: viewModel.createMPVConfigDirectory)
        } message: {
            Text("Create ~/.config/mpv and open it in Finder?")
        }
        .alert(
            "mpv config folder unavailable",
            isPresented: $viewModel.isShowingConfigDirectoryError
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.configDirectoryErrorMessage)
        }
        .alert(
            "Clear Recently Opened?",
            isPresented: $viewModel.isShowingClearRecentConfirmation
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive, action: viewModel.clearRecentLaunches)
        } message: {
            Text("This can’t be undone.")
        }
        .alert(
            viewModel.recentActionError?.title ?? "Recently Opened",
            isPresented: Binding(
                get: { viewModel.recentActionError != nil },
                set: { if !$0 { viewModel.recentActionError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { viewModel.recentActionError = nil }
        } message: {
            Text(viewModel.recentActionError?.message ?? "")
        }
    }
}

private struct WindowFocusClearer: NSViewRepresentable {
    let clickCount: Int
    let onTitleBarClick: () -> Void

    func makeNSView(context: Context) -> ClearerView {
        let view = ClearerView()
        view.clickCount = clickCount
        view.onTitleBarClick = onTitleBarClick
        return view
    }

    func updateNSView(_ view: ClearerView, context: Context) {
        view.onTitleBarClick = onTitleBarClick
        guard view.clickCount != clickCount else { return }
        view.clickCount = clickCount
        view.window?.makeFirstResponder(nil)
    }

    // The transparent title bar looks like part of the page, but its clicks
    // never reach SwiftUI. The monitor passes them on so dragging still works.
    final class ClearerView: NSView {
        var clickCount = 0
        var onTitleBarClick: (() -> Void)?

        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        private func handle(_ event: NSEvent) {
            guard let window, event.window === window, window.attachedSheet == nil,
                  event.locationInWindow.y >= window.contentLayoutRect.maxY else { return }
            onTitleBarClick?()
        }
    }
}

private struct LauncherPage: View {
    @ObservedObject var viewModel: LauncherViewModel
    let backgroundClickCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ActionTile("Open File…", systemImage: "folder", action: viewModel.openFilePicker)
                    .keyboardShortcut("o", modifiers: .command)
                    .help("Choose files or folders to open in mpv")

                ActionTile("Open URL…", systemImage: "link", action: viewModel.showURLInput)
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                    .help("Enter a URL to open in mpv")

                ActionTile("Paste URL", systemImage: "doc.on.clipboard", action: viewModel.launchURLFromClipboard)
                    .keyboardShortcut("u", modifiers: .command)
                    .accessibilityHint("Opens the URL on the clipboard in mpv")
                    .help("Open the URL on the clipboard in mpv")
            }

            // The recent panel takes the remaining height in both states, so
            // the config link keeps the same place however many rows exist.
            recentSection
                .frame(maxHeight: .infinity, alignment: .top)

            Button(action: viewModel.openMPVConfigDirectory) {
                Label("Open mpv’s config folder", systemImage: "folder.badge.gearshape")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .help("Show the mpv config folder in Finder")
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay {
            if viewModel.isTargeted {
                DropOverlay()
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: viewModel.isTargeted)
        .onDrop(
            of: [.fileURL, .url, .plainText],
            isTargeted: $viewModel.isTargeted
        ) { providers in
            viewModel.handleDrop(providers: providers)
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recently Opened")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)

                Spacer()

                if !viewModel.recentLaunches.isEmpty {
                    Button("Show All", action: viewModel.showRecentLaunches)
                        .buttonStyle(.borderless)
                        .font(.subheadline)
                        .tint(.mpvPurpleText)
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                        .disabled(!viewModel.canShowRecentLaunches)
                        .accessibilityLabel("Show All Recently Opened")
                        .help("View and manage Recently Opened")
                }
            }

            RecentLaunchList(
                viewModel: viewModel,
                start: .noRow,
                contentPadding: 3,
                selectionClearCount: backgroundClickCount
            ) {
                VStack(spacing: 6) {
                    Image(systemName: "tray.and.arrow.down")
                        .font(.system(size: 22))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text("Drop files, folders, or links\nanywhere in this window")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RecentListBackground())
            }
        }
    }
}

private struct ActionTile: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        // Full white reads as too loud on the dark tint.
        let labelColor = colorScheme == .dark ? Color.white.opacity(0.82) : Color.primary
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(colorScheme == .dark ? labelColor : Color.mpvPurpleText)
                    .frame(height: 24)
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(ActionTileStyle())
    }
}

// The macOS 26 bordered styles ignore custom corner radii, so the launcher's
// tiles draw their own shape.
private struct ActionTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Tile(configuration: configuration)
    }

    private struct Tile: View {
        let configuration: ButtonStyleConfiguration

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let isDark = colorScheme == .dark
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            let fillOpacity = isDark
                ? (configuration.isPressed ? 0.55 : 0.4)
                : (configuration.isPressed ? 0.2 : 0.1)
            let edgeOpacity = contrast == .increased ? 0.9 : isDark ? 0.6 : 0.3
            configuration.label
                .background(shape.fill(Color.mpvPurple.opacity(fillOpacity)))
                .overlay(shape.strokeBorder(Color.mpvPurple.opacity(edgeOpacity)))
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.45)
        }
    }
}

private struct RecentListBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.035))
    }
}

private struct DropOverlay: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            shape.fill(.regularMaterial)
            shape.fill(Color.mpvPurple.opacity(0.12))
            shape.strokeBorder(
                Color.mpvPurpleText,
                style: StrokeStyle(lineWidth: 2, dash: [6, 5])
            )
            VStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 40))
                Text("Release to open in mpv")
                    .font(.headline)
            }
            .foregroundStyle(Color.mpvPurpleText)
        }
        .padding(10)
        .allowsHitTesting(false)
    }
}

private extension RecentLaunchPresentation.Kind {
    var symbolName: String {
        switch self {
        case .local: "internaldrive"
        case .network: "globe"
        case .batch: "rectangle.stack"
        }
    }
}

private struct RecentlyOpenedPage: View {
    @ObservedObject var viewModel: LauncherViewModel

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Text("Recently Opened")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)

                HStack {
                    Button(action: viewModel.dismissRecentLaunches) {
                        Label("Back", systemImage: "chevron.left")
                            .padding(.vertical, 6)
                            .padding(.trailing, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Return to the launcher")

                    Spacer()
                }
            }

            RecentLaunchList(
                viewModel: viewModel,
                start: .firstRow,
                contentPadding: 4,
                onEscape: viewModel.dismissRecentLaunches
            ) {
                VStack(spacing: 8) {
                    Image(systemName: "clock")
                        .font(.system(size: 28))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text("No recently opened items")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if !viewModel.recentLaunches.isEmpty {
                HStack {
                    Spacer()

                    Button("Clear History…", action: viewModel.confirmClearRecentLaunches)
                        .controlSize(.small)
                        .help("Remove every item from Recently Opened")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
        .padding(.bottom, 14)
        .onExitCommand(perform: viewModel.dismissRecentLaunches)
    }
}

private struct RecentLaunchList<EmptyContent: View>: View {
    @ObservedObject private var viewModel: LauncherViewModel
    private let contentPadding: CGFloat
    private let onEscape: (() -> Void)?
    private let selectionClearCount: Int
    private let emptyContent: EmptyContent

    @State private var selection: RecentListSelection

    /// Without `onEscape`, Escape clears the selection.
    init(
        viewModel: LauncherViewModel,
        start: RecentListSelection.Start,
        contentPadding: CGFloat,
        onEscape: (() -> Void)? = nil,
        selectionClearCount: Int = 0,
        @ViewBuilder emptyContent: () -> EmptyContent
    ) {
        self.viewModel = viewModel
        self.contentPadding = contentPadding
        self.onEscape = onEscape
        self.selectionClearCount = selectionClearCount
        self.emptyContent = emptyContent()
        _selection = State(initialValue: RecentListSelection(
            start: start,
            launches: viewModel.recentLaunches
        ))
    }

    var body: some View {
        // The key monitor sits outside the branches so Escape still works after
        // the last row is removed.
        ZStack {
            if viewModel.recentLaunches.isEmpty {
                emptyContent
            } else {
                rows
            }
        }
        .background(
            RecentLaunchKeyMonitor(
                onMove: { selection.move($0, in: viewModel.recentLaunches) },
                onOpen: openSelection,
                onRemove: removeSelection,
                onEscape: handleEscape
            )
            .frame(width: 0, height: 0)
        )
        .onChange(of: viewModel.recentLaunches) { _, launches in
            selection.reconcile(with: launches)
        }
        .onChange(of: selectionClearCount) {
            selection.clear()
        }
    }

    private var rows: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(viewModel.recentLaunches, id: \.self) { launch in
                        RecentLaunchRow(
                            launch: launch,
                            isSelected: selection.launch == launch,
                            onOpen: { viewModel.reopenRecentLaunch(launch) },
                            onRemove: { remove(launch) },
                            onTargetAction: { index in
                                Task {
                                    await viewModel.performRecentTargetAction(for: launch, at: index)
                                }
                            }
                        )
                        .id(launch)
                    }
                }
                .padding(contentPadding)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selection.launch) { _, launch in
                guard let launch else { return }
                withAnimation {
                    proxy.scrollTo(launch, anchor: .center)
                }
            }
        }
        .background(RecentListBackground())
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func openSelection() {
        guard let launch = selection.launch else { return }
        viewModel.reopenRecentLaunch(launch)
    }

    private func removeSelection() {
        guard let launch = selection.launch else { return }
        remove(launch)
    }

    private func handleEscape() {
        if let onEscape {
            onEscape()
        } else {
            selection.clear()
        }
    }

    private func remove(_ launch: MPVLaunchPersistence.RecentLaunch) {
        let index = viewModel.recentLaunches.firstIndex(of: launch) ?? 0
        viewModel.removeRecentLaunch(launch)
        selection.didRemove(launch, at: index, remaining: viewModel.recentLaunches)
    }
}

// A local monitor reads the list's keys without taking first responder, so Tab
// navigation keeps working and no focus needs restoring after a sheet or
// alert. Sheets are their own key windows, so their keys don't match.
private struct RecentLaunchKeyMonitor: NSViewRepresentable {
    let onMove: (MoveCommandDirection) -> Void
    let onOpen: () -> Void
    let onRemove: () -> Void
    let onEscape: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        update(view)
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        update(view)
    }

    private func update(_ view: MonitorView) {
        view.onMove = onMove
        view.onOpen = onOpen
        view.onRemove = onRemove
        view.onEscape = onEscape
    }

    final class MonitorView: NSView {
        var onMove: ((MoveCommandDirection) -> Void)?
        var onOpen: (() -> Void)?
        var onRemove: (() -> Void)?
        var onEscape: (() -> Void)?

        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                return self.handle(event) ? nil : event
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            let unsupportedModifiers: NSEvent.ModifierFlags = [
                .command, .control, .option, .shift
            ]
            guard event.window === window,
                  event.modifierFlags.intersection(unsupportedModifiers).isEmpty else {
                return false
            }

            switch event.keyCode {
            case 126:
                onMove?(.up)
            case 125:
                onMove?(.down)
            case 36, 76:
                onOpen?()
            case 51:
                onRemove?()
            case 53:
                onEscape?()
            default:
                return false
            }
            return true
        }
    }
}


private struct RecentLaunchTitle: View {
    let title: String

    var body: some View {
        if let parts = RecentLaunchPresentation.episodeTitleParts(title) {
            // A long side can only take what the other leaves, so the code stays visible.
            HStack(spacing: 0) {
                Text(parts.show)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(parts.episode)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
        } else {
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

private struct RecentLaunchRow: View {
    private enum FocusedControl: Hashable {
        case open
        case remove
    }

    let launch: MPVLaunchPersistence.RecentLaunch
    let isSelected: Bool
    let onOpen: () -> Void
    let onRemove: () -> Void
    let onTargetAction: (Int) -> Void

    @State private var isHovered = false
    @FocusState private var focusedControl: FocusedControl?

    var body: some View {
        let description = RecentLaunchPresentation.description(for: launch)
        let showsRemove = isHovered || focusedControl != nil
        HStack(spacing: 4) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    Image(systemName: RecentLaunchPresentation.kind(of: launch).symbolName)
                        .font(.system(size: 14))
                        .foregroundStyle(isSelected ? Color.mpvPurpleText : Color.secondary)
                        .frame(width: 20)
                        .accessibilityHidden(true)

                    // Every row reserves the two-line height, so a row without
                    // a subtitle doesn't leave a gap below the launcher's list.
                    ZStack(alignment: .leading) {
                        VStack(spacing: 1) {
                            Text(verbatim: " ")
                            Text(verbatim: " ").font(.caption)
                        }
                        .hidden()
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 1) {
                            RecentLaunchTitle(title: description.title)
                            if let subtitle = description.subtitle {
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focusedControl, equals: .open)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .help(RecentLaunchPresentation.hoverText(for: launch))

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focusedControl, equals: .remove)
            .opacity(showsRemove ? 1 : 0)
            .allowsHitTesting(showsRemove)
            .accessibilityLabel("Remove \(description.title) from Recently Opened")
            .help("Remove from Recently Opened")
            .padding(.trailing, 4)
        }
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    isSelected
                        ? Color.mpvPurple.opacity(0.18)
                        : isHovered
                            ? Color.primary.opacity(0.06)
                            : .clear
                )
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Open in mpv", action: onOpen)
            ForEach(RecentTargetAction.menuItems(for: launch)) { item in
                if launch.targets.count == 1 {
                    targetActionButton(item)
                } else {
                    Menu(item.label) { targetActionButton(item) }
                }
            }
            Divider()
            Button("Remove from Recently Opened", role: .destructive, action: onRemove)
        }
    }

    private func targetActionButton(_ item: RecentTargetAction.MenuItem) -> some View {
        let title: String
        switch item.action {
        case .copyURL: title = "Copy URL"
        case .reveal: title = "Reveal in Finder"
        }
        return Button(title) { onTargetAction(item.id) }
    }
}

/// Centered page content sits above this fixed button row so the buttons stay
/// in the same place however much content the page shows.
private struct PageFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 8) {
            content
        }
        .controlSize(.large)
        // macOS 26 draws large buttons as capsules by default; match the
        // rectangular tiles, URL sheet buttons, and segmented control.
        .buttonBorderShape(.roundedRectangle)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 20)
    }
}

private struct LoadingView: View {
    let item: RecentLaunchPresentation.PendingItem?
    let status: LauncherViewModel.LoadingStatus
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                    .accessibilityLabel("Opening")
                    .accessibilityValue(status.message)

                Text("Opening…")
                    .font(.system(size: 18, weight: .semibold))

                if let item {
                    PendingItemCard(item: item)
                }

                Text(status.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)

            Spacer(minLength: 0)

            PageFooter {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}

private struct PendingItemCard: View {
    let item: RecentLaunchPresentation.PendingItem

    var body: some View {
        HStack(spacing: 10) {
            icon
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail = item.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var icon: some View {
        if let localURL = item.localURL {
            Image(nsImage: Self.icon(for: localURL))
                .resizable()
                .interpolation(.high)
        } else {
            Image(systemName: "globe")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
        }
    }

    // NSWorkspace.icon(forFile:) reads the item and can stall on an offline
    // volume, so the icon comes from the name alone.
    private static func icon(for url: URL) -> NSImage {
        let type = url.pathExtension.isEmpty
            ? UTType.folder
            : UTType(filenameExtension: url.pathExtension) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

private struct LaunchFailureView: View {
    let error: MPVLaunchFailure
    let onRetry: (() -> Void)?
    let onBack: () -> Void
    let onCopyDetails: () -> Bool

    var body: some View {
        let details = error.details.flatMap { $0.isEmpty ? nil : $0 }
        VStack(spacing: 0) {
            Spacer(minLength: 12)

            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)

                Text(error.title)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(error.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    // Details take the remaining room; long paths truncate in
                    // the middle so both ends stay visible.
                    .lineLimit(details == nil ? 8 : 4)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)

                if let details {
                    FailureDetails(text: details, onCopy: onCopyDetails)
                }
            }
            .padding(.horizontal, 20)

            Spacer(minLength: 12)

            PageFooter {
                if let onRetry {
                    Button("Retry", action: onRetry)
                }

                Button("Back", action: onBack)
                    .buttonStyle(.borderedProminent)
                    .tint(.mpvPurple)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .onExitCommand(perform: onBack)
    }
}

private struct FailureDetails: View {
    let text: String
    let onCopy: () -> Bool

    @State private var didCopy = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ScrollView {
            Text(text)
                .font(.system(size: 10.5, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                // Keeps the last line clear of the floating copy button.
                .padding(.bottom, 26)
        }
        .frame(maxHeight: 128)
        .fixedSize(horizontal: false, vertical: true)
        .background(shape.fill(Color.primary.opacity(0.04)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1)))
        .clipShape(shape)
        .overlay(alignment: .bottomTrailing) {
            Button(action: copy) {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 16, height: 16)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Copy Details")
            .help("Copy details")
            .padding(6)
        }
        .onDisappear { resetTask?.cancel() }
    }

    private func copy() {
        guard onCopy() else { return }
        withAnimation { didCopy = true }
        AccessibilityNotification.Announcement("Copied").post()
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { didCopy = false }
        }
    }
}

private struct URLInputSheet: View {
    @Binding var urlText: String
    @FocusState private var isURLFieldFocused: Bool
    var onPaste: () -> Void
    var onOpen: (String) -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open URL")
                .font(.headline)

            TextField("URL", text: $urlText, prompt: Text("example.com/video"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($isURLFieldFocused)
                .onSubmit {
                    openIfValid()
                }

            HStack {
                Button {
                    onPaste()
                    isURLFieldFocused = true
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.borderless)
                .tint(.mpvPurpleText)
                .help("Paste a URL from the clipboard")

                Spacer()

                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Button("Open") {
                    openIfValid()
                }
                .buttonStyle(.borderedProminent)
                .tint(.mpvPurple)
                .keyboardShortcut(.defaultAction)
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Open this URL in mpv")
            }
        }
        .padding(18)
        .frame(width: 400)
        .onAppear { isURLFieldFocused = true }
    }

    private func openIfValid() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onOpen(trimmed)
    }
}
