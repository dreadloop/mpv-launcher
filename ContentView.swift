import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import Darwin

private extension Color {
    static let mpvPurple = Color(
        red: 0.56,
        green: 0.33,
        blue: 0.71
    )
}

@MainActor
final class DropAccumulator {
    static let missingErrorDescription =
        "No additional error information was provided for the unreadable dropped item."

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
    static let recentTitleDisplayModeKey = "recentTitleDisplayMode"
    static let legacyTitleParsingPreferenceKey = "parseRecentTitles"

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
        var terminateApplication: @MainActor () -> Void
        var activateApplication: @MainActor () -> Void
        // Tests supply an isolated suite; injected launch dependencies never
        // read or write the user's presentation preferences by default.
        var preferences: UserDefaults? = nil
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
                terminateApplication: { NSApp.terminate(nil) },
                activateApplication: {
                    NSApp.activate(ignoringOtherApps: true)
                },
                preferences: .standard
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
        case loading(targets: [String], description: String, status: LoadingStatus)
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
            }
        }
    }
    struct RecentActionError {
        let title: String
        let message: String
    }
    @Published var recentActionError: RecentActionError?
    @Published private(set) var recentTitleDisplayMode: MPVRecentTitle.DisplayMode {
        didSet {
            guard recentTitleDisplayMode != oldValue else { return }
            dependencies.preferences?.set(recentTitleDisplayMode.rawValue, forKey: Self.recentTitleDisplayModeKey)
            dependencies.preferences?.removeObject(forKey: Self.legacyTitleParsingPreferenceKey)
        }
    }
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

    init(dependencies: Dependencies = .live) {
        self.dependencies = dependencies
        if let stored = dependencies.preferences?.object(forKey: Self.recentTitleDisplayModeKey) {
            recentTitleDisplayMode = (stored as? String).flatMap(MPVRecentTitle.DisplayMode.init(rawValue:)) ?? .smartTitle
        } else if let legacy = dependencies.preferences?.object(forKey: Self.legacyTitleParsingPreferenceKey) as? Bool {
            recentTitleDisplayMode = legacy ? .smartTitle : .mediaTitle
        } else {
            recentTitleDisplayMode = .smartTitle
        }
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
            description: targets.count == 1 ? targets[0] : "\(targets.count) items",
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
                message: "Choose one or more media files.",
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
        let retryTargets = targets.map(\.original)
        let displayTarget = displayDescription(for: targets)
        let displayedStatus: LoadingStatus
        if case .loading(_, _, let status) = launchState {
            displayedStatus = status
        } else {
            displayedStatus = .preparing
        }
        launchState = .loading(
            targets: retryTargets,
            description: displayTarget,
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
                    message: "Copy a URL, then try the clipboard button again.",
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
            targets: [], description: "", status: .preparing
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
                                message: "mpv Launcher couldn’t obtain every file, URL, or text item from that drop.",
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

    var canSelectRecentTitleDisplayMode: Bool {
        if case .idle = launchState { return isShowingRecentLaunchesPage }
        return false
    }

    func selectRecentTitleDisplayMode(_ mode: MPVRecentTitle.DisplayMode) {
        guard canSelectRecentTitleDisplayMode else { return }
        recentTitleDisplayMode = mode
    }

    func cycleRecentTitleDisplayMode() {
        selectRecentTitleDisplayMode(recentTitleDisplayMode.next)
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

    func clearRecentLaunches() {
        invalidateRecentAction()
        dependencies.clearRecentLaunches()
        reloadRecentLaunches()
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
                    title: "Couldn't copy URL",
                    message: "The clipboard couldn't accept the URL. Try copying it again."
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
                    title: "Couldn't reveal item",
                    message: "The item no longer exists or is unavailable. Reconnect its disk or check its location, then try again."
                )
            }
        }
    }

    private func canPerformRecentAction(for launch: MPVLaunchPersistence.RecentLaunch) -> Bool {
        guard case .idle = launchState else { return false }
        // History deduplicates ordered target arrays. Optional display titles
        // can change without changing the batch's identity.
        return isShowingRecentLaunchesPage && !isShowingURLSheet
            && !isShowingConfigCreationAlert && !isShowingConfigDirectoryError
            && !isShowingPartialValidationAlert && recentActionError == nil
            && recentLaunches.contains(where: { $0.targets == launch.targets })
    }

    func openMPVConfigDirectory() {
        invalidateRecentAction()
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
                "Finder couldn’t open “\(mpvConfigDirectory.path)”. Check the folder’s permissions and try again."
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
                  case .loading(let targets, let description, _) = self.launchState else { return }
            self.loadingStatusTask = nil
            self.requestedLoadingStatus = nil
            self.launchState = .loading(
                targets: targets, description: description, status: status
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
        \(skippedItems.count) \(skippedWord) can’t be opened and will be skipped:

        \(lines.joined(separator: "\n"))

        Open the remaining \(validCount) \(itemWord)?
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

    private func displayDescription(
        for targets: [MPVProcessManager.ValidatedTarget]
    ) -> String {
        if targets.count == 1, let target = targets.first {
            return target.resolved
        }

        let names = targets.map(\.displayName)
        return "\(targets.count) items:\n\(names.joined(separator: "\n"))"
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

    static func description(
        for launch: MPVLaunchPersistence.RecentLaunch,
        mode: MPVRecentTitle.DisplayMode = .smartTitle
    ) -> Description {
        guard let firstTarget = launch.targets.first else {
            return Description(title: "Recently opened launch", subtitle: nil)
        }

        let firstLabel = targetLabel(firstTarget)
        let mediaTitle = launch.displayTitle(mode: mode)
        guard launch.targets.count > 1 else {
            return Description(
                title: mediaTitle ?? firstLabel,
                subtitle: mediaTitle != nil && mediaTitle != firstLabel ? firstLabel : nil
            )
        }

        let remainingCount = launch.targets.count - 1
        let remainingLabel = remainingCount == 1 ? "item" : "items"
        return Description(
            title: "\(launch.targets.count) items - \(mediaTitle ?? firstLabel)",
            subtitle: "\(remainingCount) more \(remainingLabel)"
        )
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

struct ContentView: View {
    @ObservedObject var viewModel: LauncherViewModel

    var body: some View {
        Group {
            switch viewModel.launchState {
            case .idle:
                if viewModel.isShowingRecentLaunchesPage {
                    RecentlyOpenedPage(viewModel: viewModel)
                } else {
                    launcherContent
                }
            case .loading(_, let description, let status):
                LoadingView(
                    target: description,
                    status: status,
                    onCancel: viewModel.cancelLaunch
                )
            case .failure(let targets, let error):
                LaunchFailureView(
                    error: error,
                    onRetry: targets.isEmpty
                        ? nil
                        : { viewModel.retryLaunch() },
                    onBack: viewModel.dismissFailure
                )
            }
        }
        .frame(width: 340, height: 338)
        .sheet(isPresented: $viewModel.isShowingURLSheet) {
            URLInputSheet(
                urlText: $viewModel.inputURL,
                onPaste: viewModel.pasteURLFromClipboard,
                onPlay: { target in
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
            "mpv config folder not found",
            isPresented: $viewModel.isShowingConfigCreationAlert
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Create Folder", action: viewModel.createMPVConfigDirectory)
        } message: {
            Text("Would you like to create ~/.config/mpv and open it in Finder?")
        }
        .alert(
            "Couldn’t open mpv config folder",
            isPresented: $viewModel.isShowingConfigDirectoryError
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.configDirectoryErrorMessage)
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

    private var launcherContent: some View {
        VStack(spacing: 14) {
            Button(action: viewModel.openFilePicker) {
                Label("Open File…", systemImage: "folder.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(.mpvPurple)
            .controlSize(.large)
            .keyboardShortcut("o", modifiers: .command)
            .help("Choose one or more files or folders to open in mpv")

            HStack(spacing: 10) {
                Button(action: viewModel.showURLInput) {
                    Label("Open URL…", systemImage: "link")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .help("Enter a URL to open in mpv")

                Button(action: viewModel.launchURLFromClipboard) {
                    HStack(spacing: 5) {
                        ZStack(alignment: .bottomTrailing) {
                            Image(systemName: "doc.on.clipboard")
                            Image(systemName: "bolt.fill")
                                .font(.system(size: 7, weight: .bold))
                                .offset(x: 3, y: 2)
                        }
                        Text("URL")
                    }
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .keyboardShortcut("u", modifiers: .command)
                .accessibilityLabel("Open URL from Clipboard")
                .help("Open a URL from the clipboard")
            }

            HStack(spacing: 8) {
                Button(action: viewModel.showRecentLaunches) {
                    Label("Recently Opened", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!viewModel.canShowRecentLaunches)
                .help("View and manage Recently Opened")

                Button(action: viewModel.reopenMostRecentLaunch) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 36, height: 36)
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!viewModel.hasRecentLaunches)
                .accessibilityLabel("Reopen Most Recent")
                .help("Reopen the most recent launch")
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        viewModel.isTargeted ? Color.indigo : Color.secondary.opacity(0.3),
                        style: StrokeStyle(
                            lineWidth: viewModel.isTargeted ? 2.5 : 1.5,
                            dash: [6, 5]
                        )
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                viewModel.isTargeted
                                    ? Color.indigo.opacity(0.15)
                                    : Color.primary.opacity(0.03)
                            )
                    )

                Image(systemName: viewModel.isTargeted ? "arrow.down.circle.fill" : "arrow.down.doc")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundColor(viewModel.isTargeted ? .indigo : .secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Drop files, folders, or links to open them in mpv")
            .accessibilityHint(
                "Drop items here to validate and open them in mpv"
            )
            .onDrop(
                of: [.fileURL, .url, .plainText],
                isTargeted: $viewModel.isTargeted
            ) { providers in
                viewModel.handleDrop(providers: providers)
            }
            .help("Drop files, folders, or links to open them in mpv")

            Button(action: viewModel.openMPVConfigDirectory) {
                Label("Open mpv Config Folder", systemImage: "folder.badge.gearshape")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Show the mpv config folder in Finder")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
    }

}

private extension MPVRecentTitle.DisplayMode {
    var symbolName: String {
        switch self {
        case .filename: "doc"
        case .mediaTitle: "tag"
        case .smartTitle: "wand.and.stars"
        }
    }
}

extension MPVRecentTitle.DisplayMode {
    var title: String {
        switch self {
        case .filename: "Filename"
        case .mediaTitle: "Media Title"
        case .smartTitle: "Smart Title"
        }
    }
}

struct RecentTitleModeControl: View {
    @ObservedObject var viewModel: LauncherViewModel

    var body: some View {
        // Reserve the native size while hidden so navigation cannot resize or
        // clip the titlebar accessory when it first appears.
        Group {
            if viewModel.canSelectRecentTitleDisplayMode {
                picker
            } else {
                picker.hidden().disabled(true)
            }
        }
        .padding(.top, 20)
        .padding(.trailing, 20)
    }

    private var picker: some View {
        RecentTitleModePicker(selection: Binding(
            get: { viewModel.recentTitleDisplayMode },
            set: { viewModel.selectRecentTitleDisplayMode($0) }
        ))
            .fixedSize()
    }
}

private struct RecentTitleModePicker: NSViewRepresentable {
    @Binding var selection: MPVRecentTitle.DisplayMode

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl()
        control.segmentCount = MPVRecentTitle.DisplayMode.allCases.count
        control.trackingMode = .selectOne
        control.controlSize = .small
        control.segmentStyle = .automatic
        control.selectedSegmentBezelColor = NSColor(Color.mpvPurple)
        for (index, mode) in MPVRecentTitle.DisplayMode.allCases.enumerated() {
            let image = NSImage(systemSymbolName: mode.symbolName, accessibilityDescription: mode.title)
            control.setImage(image, forSegment: index)
            control.setToolTip(mode.title, forSegment: index)
        }
        control.setAccessibilityLabel("History labels")
        control.setAccessibilityIdentifier("recentTitleDisplayMode")
        control.target = context.coordinator
        control.action = #selector(Coordinator.selectionChanged(_:))
        control.sizeToFit()
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        control.selectedSegment = MPVRecentTitle.DisplayMode.allCases.firstIndex(of: selection) ?? -1
        control.isEnabled = context.environment.isEnabled
    }

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    @MainActor
    final class Coordinator: NSObject {
        var selection: Binding<MPVRecentTitle.DisplayMode>

        init(selection: Binding<MPVRecentTitle.DisplayMode>) { self.selection = selection }

        @objc func selectionChanged(_ sender: NSSegmentedControl) {
            let modes = MPVRecentTitle.DisplayMode.allCases
            guard sender.isEnabled, modes.indices.contains(sender.selectedSegment) else { return }
            selection.wrappedValue = modes[sender.selectedSegment]
        }
    }
}

private struct RecentlyOpenedPage: View {
    @ObservedObject var viewModel: LauncherViewModel
    @State private var selectedLaunch: MPVLaunchPersistence.RecentLaunch?
    @State private var keyboardFocusToken = 0

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Text("Recently Opened")
                    .font(.system(size: 15, weight: .semibold))

                HStack {
                    Button(action: viewModel.dismissRecentLaunches) {
                        Label("Back", systemImage: "chevron.left")
                            .font(.system(size: 13))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Return to the launcher")

                    Spacer()
                }
            }

            if viewModel.recentLaunches.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 28))
                        .foregroundStyle(.secondary)
                    Text("No recently opened items")
                        .font(.system(size: 13, weight: .medium))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(viewModel.recentLaunches, id: \.self) { launch in
                                RecentLaunchRow(
                                    launch: launch,
                                    mode: viewModel.recentTitleDisplayMode,
                                    isSelected: selectedLaunch == launch,
                                    onOpen: {
                                        viewModel.reopenRecentLaunch(launch)
                                    },
                                    onRemove: {
                                        remove(launch)
                                    },
                                    onTargetAction: { index in
                                        Task {
                                            await viewModel.performRecentTargetAction(for: launch, at: index)
                                        }
                                    }
                                )
                                .id(launch)
                            }
                        }
                        .padding(4)
                    }
                    .onChange(of: selectedLaunch) { _, launch in
                        guard let launch else { return }
                        withAnimation {
                            proxy.scrollTo(launch, anchor: .center)
                        }
                    }
                }
                .background(Color.primary.opacity(0.035))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            Button(role: .destructive, action: viewModel.clearRecentLaunches) {
                Label("Clear History", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(viewModel.recentLaunches.isEmpty)
            .help("Clear Recently Opened history")
        }
        .padding(16)
        .background(
            RecentLaunchKeyCapture(
                focusToken: keyboardFocusToken,
                onMove: moveSelection,
                onOpen: openSelection,
                onRemove: removeSelection,
                onBack: viewModel.dismissRecentLaunches
            )
            .frame(width: 0, height: 0)
        )
        .onExitCommand(perform: viewModel.dismissRecentLaunches)
        .onAppear {
            selectedLaunch = viewModel.recentLaunches.first
        }
        .onChange(of: viewModel.recentLaunches) { _, launches in
            if let selectedLaunch, launches.contains(selectedLaunch) {
                return
            }
            selectedLaunch = launches.first
        }
    }

    private func moveSelection(_ direction: MoveCommandDirection) {
        let launches = viewModel.recentLaunches
        guard !launches.isEmpty else { return }
        let currentIndex = selectedLaunch.flatMap { launches.firstIndex(of: $0) }
            ?? 0

        switch direction {
        case .up:
            selectedLaunch = launches[max(0, currentIndex - 1)]
        case .down:
            selectedLaunch = launches[min(launches.count - 1, currentIndex + 1)]
        default:
            break
        }
    }

    private func openSelection() {
        guard let selectedLaunch else { return }
        viewModel.reopenRecentLaunch(selectedLaunch)
    }

    private func removeSelection() {
        guard let selectedLaunch else { return }
        remove(selectedLaunch)
    }

    private func remove(_ launch: MPVLaunchPersistence.RecentLaunch) {
        let index = viewModel.recentLaunches.firstIndex(of: launch) ?? 0
        viewModel.removeRecentLaunch(launch)
        let launches = viewModel.recentLaunches
        selectedLaunch = launches.isEmpty
            ? nil
            : launches[min(index, launches.count - 1)]
        keyboardFocusToken += 1
    }
}

private struct RecentLaunchKeyCapture: NSViewRepresentable {
    let focusToken: Int
    let onMove: (MoveCommandDirection) -> Void
    let onOpen: () -> Void
    let onRemove: () -> Void
    let onBack: () -> Void

    func makeNSView(context: Context) -> KeyCaptureView {
        let view = KeyCaptureView()
        view.focusRingType = .none
        update(view)
        return view
    }

    func updateNSView(_ view: KeyCaptureView, context: Context) {
        update(view)
        guard view.lastFocusToken != focusToken else { return }
        view.lastFocusToken = focusToken
        view.requestKeyboardFocus()
    }

    private func update(_ view: KeyCaptureView) {
        view.onMove = onMove
        view.onOpen = onOpen
        view.onRemove = onRemove
        view.onBack = onBack
    }

    final class KeyCaptureView: NSView {
        var lastFocusToken = 0
        var onMove: ((MoveCommandDirection) -> Void)?
        var onOpen: (() -> Void)?
        var onRemove: (() -> Void)?
        var onBack: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            requestKeyboardFocus()
        }

        func requestKeyboardFocus() {
            guard let attachedWindow = window else { return }
            DispatchQueue.main.async { [weak self, weak attachedWindow] in
                guard let self, let attachedWindow,
                      self.window === attachedWindow else { return }
                attachedWindow.makeFirstResponder(self)
            }
        }

        override var acceptsFirstResponder: Bool { true }

        override func keyDown(with event: NSEvent) {
            let unsupportedModifiers: NSEvent.ModifierFlags = [
                .command, .control, .option, .shift
            ]
            guard event.modifierFlags.intersection(unsupportedModifiers)
                .isEmpty else {
                super.keyDown(with: event)
                return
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
                onBack?()
            default:
                super.keyDown(with: event)
            }
        }
    }
}

private struct RecentLaunchRow: View {
    private enum FocusedControl: Hashable {
        case open
        case remove
    }

    let launch: MPVLaunchPersistence.RecentLaunch
    let mode: MPVRecentTitle.DisplayMode
    let isSelected: Bool
    let onOpen: () -> Void
    let onRemove: () -> Void
    let onTargetAction: (Int) -> Void

    @State private var isHovered = false
    @FocusState private var focusedControl: FocusedControl?

    var body: some View {
        let description = RecentLaunchPresentation.description(for: launch, mode: mode)
        HStack(spacing: 4) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(description.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let subtitle = description.subtitle {
                        Text(subtitle)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .font(.system(size: 11.5))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focusedControl, equals: .open)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .help(description.title)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focusedControl, equals: .remove)
            .opacity(isHovered || focusedControl != nil ? 1 : 0)
            .allowsHitTesting(isHovered || focusedControl != nil)
            .accessibilityLabel("Remove \(description.title)")
            .help("Remove from Recently Opened")
            .padding(.trailing, 8)
        }
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    isSelected
                        ? Color.accentColor.opacity(0.18)
                        : isHovered
                            ? Color.primary.opacity(0.08)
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

private struct LoadingView: View {
    let target: String
    let status: LauncherViewModel.LoadingStatus
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            ProgressView()
                .controlSize(.large)
                .accessibilityLabel("Opening")
                .accessibilityValue(status.message)

            Text("Opening…")
                .font(.system(size: 18, weight: .semibold))

            Text(status.message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if !target.isEmpty {
                Text(target)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }

            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
        }
        .padding(28)
    }
}

private struct LaunchFailureView: View {
    let error: MPVLaunchFailure
    let onRetry: (() -> Void)?
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.orange)

            Text(error.title)
                .font(.system(size: 17, weight: .semibold))
                .multilineTextAlignment(.center)

            ScrollView {
                VStack(spacing: 12) {
                    Text(error.message)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)

                    if let details = error.details, !details.isEmpty {
                        Group {
                            Text(details)
                                .font(.system(size: 10.5, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(8)
                        .background(Color.primary.opacity(0.05))
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                    }
                }
            }
            .frame(maxHeight: 150)
            .clipped()

            HStack {
                Button("Back", action: onBack)
                    .buttonStyle(.borderedProminent)
                    .tint(.mpvPurple)
                    .keyboardShortcut(.defaultAction)

                if let onRetry {
                    Button("Retry", action: onRetry)
                }
            }
        }
        .padding(22)
        .onExitCommand(perform: onBack)
    }
}

private struct URLInputSheet: View {
    @Binding var urlText: String
    @FocusState private var isURLFieldFocused: Bool
    var onPaste: () -> Void
    var onPlay: (String) -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Open URL in mpv")
                .font(.system(size: 16, weight: .bold))

            TextField("example.com/video", text: $urlText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
                .focused($isURLFieldFocused)
                .onSubmit {
                    playIfValid()
                }

            HStack {
                Button(action: {
                    onPaste()
                    isURLFieldFocused = true
                }) {
                    Label("Paste from Clipboard", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .help("Paste a URL from the clipboard")

                Spacer()

                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Button("Launch") {
                    playIfValid()
                }
                .buttonStyle(.borderedProminent)
                .tint(.mpvPurple)
                .keyboardShortcut(.defaultAction)
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Open this URL in mpv")
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { isURLFieldFocused = true }
    }

    private func playIfValid() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onPlay(trimmed)
    }
}
