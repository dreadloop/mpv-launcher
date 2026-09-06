import AppKit
import Foundation
import Testing
@testable import MPVLauncher

@Suite("Launcher view model")
@MainActor
struct LauncherViewModelTests {
    @Test("Launches a valid batch once in input order")
    func launchesValidBatchInOrder() throws {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch(["test:first", "test:second"])

        #expect(recorder.launches.count == 1)
        #expect(recorder.launches[0].targets == ["test:first", "test:second"])
        #expect(recorder.launches[0].remember)
        guard case .loading(let retryTargets, _) = viewModel.launchState else {
            Issue.record("Expected the loading state")
            return
        }
        #expect(retryTargets == ["test:first", "test:second"])
    }

    @Test("Explicit URL entry normalizes a scheme-less web address")
    func normalizesExplicitURLInput() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launchURL("  example.com/video  ")

        #expect(recorder.launches.count == 1)
        #expect(
            recorder.launches[0].targets
                == ["https://example.com/video"]
        )
    }

    @Test("An empty batch reports the dedicated failure")
    func emptyBatchDoesNotLaunch() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch([])

        #expect(recorder.launches.isEmpty)
        guard case .failure(let targets, let description, let failure) =
                viewModel.launchState else {
            Issue.record("Expected an empty-batch failure")
            return
        }
        #expect(targets.isEmpty)
        #expect(description == "0 items")
        #expect(failure.title == "Nothing to Open")
    }

    @Test("An all-invalid batch never creates a session")
    func allInvalidBatchDoesNotLaunch() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch([
            "/tmp/missing-\(UUID().uuidString)",
            "also-not-a-url"
        ])

        #expect(recorder.launches.isEmpty)
        guard case .failure(_, _, let failure) = viewModel.launchState else {
            Issue.record("Expected a validation failure")
            return
        }
        #expect(failure.title == "File Not Found")
    }

    @Test("A mixed batch waits for approval and launches only valid items")
    func mixedBatchRequiresApproval() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        let missing = "/tmp/missing-\(UUID().uuidString)"

        viewModel.launch(["test:first", missing, "test:second"])

        #expect(recorder.launches.isEmpty)
        #expect(viewModel.isShowingPartialValidationAlert)
        #expect(viewModel.partialValidationMessage.contains(
            "1 item can’t be opened"
        ))

        viewModel.openRemainingItems()

        #expect(recorder.launches.count == 1)
        #expect(recorder.launches[0].targets == ["test:first", "test:second"])
        #expect(!viewModel.isShowingPartialValidationAlert)
    }

    @Test("Canceling a mixed-batch prompt starts nothing")
    func cancelsMixedBatch() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch([
            "test:valid",
            "/tmp/missing-\(UUID().uuidString)"
        ])
        viewModel.cancelPartialLaunch()
        viewModel.openRemainingItems()

        #expect(recorder.launches.isEmpty)
        #expect(!viewModel.isShowingPartialValidationAlert)
    }

    @Test("A long mixed-batch warning summarizes omitted failures")
    func summarizesLongMixedBatch() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        let missing = (0..<7).map {
            "/tmp/missing-\($0)-\(UUID().uuidString)"
        }

        viewModel.launch(["test:valid"] + missing)

        #expect(viewModel.isShowingPartialValidationAlert)
        #expect(viewModel.partialValidationMessage.contains(
            "7 items can’t be opened"
        ))
        #expect(viewModel.partialValidationMessage.contains("2 more items"))
    }

    @Test("Starting another launch cancels the pending session")
    func newLaunchCancelsPreviousSession() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch("test:first")
        let firstSession = recorder.sessions[0]
        viewModel.launch("test:second")

        #expect(firstSession.cancellationCount == 1)
        #expect(recorder.launches.count == 2)
        #expect(recorder.launches[1].targets == ["test:second"])
    }

    @Test("Cancel returns to idle and terminates the active session")
    func cancelLaunch() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch("test:pending")
        let session = recorder.sessions[0]
        viewModel.cancelLaunch()

        #expect(session.cancellationCount == 1)
        guard case .idle = viewModel.launchState else {
            Issue.record("Expected the idle state")
            return
        }
    }

    @Test("Application termination cancels the pending session")
    func terminationCancelsLaunch() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch("test:pending")
        let session = recorder.sessions[0]
        viewModel.prepareForApplicationTermination()

        #expect(session.cancellationCount == 1)
    }

    @Test("A session failure becomes retryable and activates the app")
    func reportsSessionFailure() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        viewModel.launch("test:failure")
        let failure = MPVLaunchFailure(
            title: "Failed",
            message: "Could not load",
            details: "fixture"
        )

        recorder.failLaunch(at: 0, with: failure)

        #expect(recorder.activationCount == 1)
        guard case .failure(let targets, _, let received) =
                viewModel.launchState else {
            Issue.record("Expected the failure state")
            return
        }
        #expect(targets == ["test:failure"])
        #expect(received == failure)
    }

    @Test("Retry starts the failed batch again")
    func retriesFailedLaunch() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        viewModel.launch(["test:first", "test:second"])
        recorder.failLaunch(
            at: 0,
            with: MPVLaunchFailure(
                title: "Failed",
                message: "Could not load",
                details: nil
            )
        )

        viewModel.retryLaunch()

        #expect(recorder.launches.count == 2)
        #expect(
            recorder.launches[1].targets
                == ["test:first", "test:second"]
        )
        #expect(recorder.launches[1].remember)
    }

    @Test("Retry outside a failure state does nothing")
    func ignoresRetryWhileIdle() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.retryLaunch()

        #expect(recorder.launches.isEmpty)
    }

    @Test("Dismissing a failure returns to idle")
    func dismissesFailure() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        viewModel.launch("/tmp/missing-\(UUID().uuidString)")

        viewModel.dismissFailure()

        guard case .idle = viewModel.launchState else {
            Issue.record("Expected the idle state")
            return
        }
    }

    @Test("A session success requests launcher termination")
    func completesSuccessfulLaunch() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        viewModel.launch("test:success")

        recorder.completeLaunch(at: 0)

        #expect(recorder.terminationCount == 1)
    }

    @Test("Showing Recents exposes the stored history")
    func showsRecentLaunches() {
        let recorder = LaunchRecorder()
        recorder.recentLaunches = [.init(targets: ["test:one"])]
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.showRecentLaunches()

        #expect(viewModel.isShowingRecentLaunchesPage)
        #expect(viewModel.recentLaunches == recorder.recentLaunches)
    }

    @Test("Reopen Most Recent opens the newest complete batch without promotion")
    func reopensMostRecentBatchWithoutPromotion() {
        let recorder = LaunchRecorder()
        recorder.recentLaunches = [
            .init(targets: ["test:newest", "test:second"]),
            .init(targets: ["test:older"])
        ]
        let originalHistory = recorder.recentLaunches
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.reopenMostRecentLaunch()

        #expect(recorder.launches.count == 1)
        #expect(
            recorder.launches[0].targets
                == ["test:newest", "test:second"]
        )
        #expect(!recorder.launches[0].remember)
        #expect(viewModel.recentLaunches == originalHistory)
        #expect(recorder.recentLaunches == originalHistory)
    }

    @Test("Reopen Most Recent does nothing when history is empty")
    func ignoresReopenMostRecentWithoutHistory() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.reopenMostRecentLaunch()

        #expect(recorder.launches.isEmpty)
        #expect(!viewModel.hasRecentLaunches)
        #expect(viewModel.recentLaunches.isEmpty)
    }

    @Test("A selected recent batch opens without changing history order")
    func opensRecentBatchWithoutPromotion() {
        let recorder = LaunchRecorder()
        recorder.recentLaunches = [
            .init(targets: ["test:newest"]),
            .init(targets: ["test:older", "test:second"])
        ]
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.reopenRecentLaunch(recorder.recentLaunches[1])

        #expect(recorder.launches.count == 1)
        #expect(recorder.launches[0].targets == ["test:older", "test:second"])
        #expect(!recorder.launches[0].remember)
        #expect(viewModel.recentLaunches == recorder.recentLaunches)
        #expect(!viewModel.isShowingRecentLaunchesPage)
    }

    @Test("Removing recent batches updates history and keeps the page open")
    func removesRecentBatches() {
        let recorder = LaunchRecorder()
        let newest = MPVLaunchPersistence.RecentLaunch(
            targets: ["test:newest"]
        )
        let older = MPVLaunchPersistence.RecentLaunch(
            targets: ["test:older"]
        )
        recorder.recentLaunches = [newest, older]
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        viewModel.showRecentLaunches()

        viewModel.removeRecentLaunch(newest)

        #expect(viewModel.isShowingRecentLaunchesPage)
        #expect(recorder.removeCount == 1)
        #expect(viewModel.recentLaunches.first?.targets == ["test:older"])

        viewModel.showRecentLaunches()
        viewModel.removeRecentLaunch(older)

        #expect(!viewModel.hasRecentLaunches)
        #expect(viewModel.isShowingRecentLaunchesPage)
        #expect(viewModel.recentLaunches.isEmpty)
    }

    @Test("Clearing recent launches delegates to storage and updates availability")
    func clearsStoredBatch() {
        let recorder = LaunchRecorder()
        recorder.recentLaunches = [.init(targets: ["test:one"])]
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.showRecentLaunches()
        viewModel.clearLastLaunch()

        #expect(recorder.clearCount == 1)
        #expect(!viewModel.hasRecentLaunches)
        #expect(viewModel.isShowingRecentLaunchesPage)
    }
    @Test("Retry preserves a recent launch's no-promotion policy")
    func recentRetryDoesNotPromote() {
        let recorder = LaunchRecorder()
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        model.reopenRecentLaunch(.init(targets: ["test:older"]))
        recorder.failLaunch(at: 0, with: .init(title: "Failed", message: "fixture", details: nil))
        model.retryLaunch()
        #expect(recorder.launches.map(\.remember) == [false, false])
    }

    @Test("Validation failure and mixed-batch retry preserve no-promotion")
    func recentValidationRetryDoesNotPromote() {
        let recorder = LaunchRecorder()
        var valid = false
        var deps = recorder.dependencies()
        deps.validatedTarget = { target in
            valid ? MPVProcessManager.validatedTarget(target)
                : .failure(.init(title: "Missing", message: "fixture", details: nil))
        }
        let model = LauncherViewModel(dependencies: deps)
        model.reopenRecentLaunch(.init(targets: ["test:older"]))
        valid = true
        model.retryLaunch()
        #expect(recorder.launches.count == 1)
        #expect(!recorder.launches[0].remember)
        model.reopenRecentLaunch(.init(targets: ["test:older", "missing-without-scheme"]))
        model.openRemainingItems()
        recorder.failLaunch(at: 1, with: .init(title: "Failed", message: "fixture", details: nil))
        model.retryLaunch()
        #expect(recorder.launches.map(\.remember) == [false, false, false])
    }

    @Test("A stale drop success or failure cannot replace a newer launch")
    func discardsStaleDrops() async {
        for result in ["test:stale", nil] as [String?] {
            let recorder = LaunchRecorder()
            let model = LauncherViewModel(dependencies: recorder.dependencies())
            #expect(model.handleDrop(providers: [NSItemProvider()]))
            model.launch("test:new")
            recorder.dropCallbacks[0](result, "fixture failure")
            await drainMainQueue()
            #expect(recorder.launches.map(\.targets) == [["test:new"]])
            #expect(recorder.sessions[0].cancellationCount == 0)
            guard case .loading = model.launchState else {
                Issue.record("Stale drop replaced loading state"); continue
            }
        }
    }

    @Test("Replacement drops retain provider order and launch only once")
    func replacementDropWins() async {
        let recorder = LaunchRecorder()
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        _ = model.handleDrop(providers: [NSItemProvider()])
        _ = model.handleDrop(providers: [NSItemProvider(), NSItemProvider()])
        recorder.dropCallbacks[2]("test:second", nil)
        recorder.dropCallbacks[0]("test:stale", nil)
        recorder.dropCallbacks[1]("test:first", nil)
        await drainMainQueue()
        #expect(recorder.launches.map(\.targets) == [["test:first", "test:second"]])
    }

    @Test("Cancel, shutdown and opening URL input invalidate pending drops")
    func cancelsPendingDrops() async {
        for action in 0..<3 {
            let recorder = LaunchRecorder()
            let model = LauncherViewModel(dependencies: recorder.dependencies())
            _ = model.handleDrop(providers: [NSItemProvider()])
            switch action {
            case 0: model.cancelLaunch()
            case 1: model.prepareForApplicationTermination()
            default: model.showURLInput()
            }
            recorder.dropCallbacks[0]("test:stale", nil)
            await drainMainQueue()
            #expect(recorder.launches.isEmpty)
        }
    }

    @Test("Input collection failures never hide an active child")
    func inputErrorsCancelActiveSession() async {
        let recorder = LaunchRecorder()
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        model.launch("test:pending")
        model.launchURLFromClipboard()
        #expect(recorder.sessions[0].cancellationCount == 1)
        guard case .failure(let targets, _, _) = model.launchState else {
            Issue.record("Expected clipboard failure"); return
        }
        #expect(targets.isEmpty)
        model.launch("test:pending-again")
        _ = model.handleDrop(providers: [NSItemProvider()])
        recorder.dropCallbacks[0](nil, "unreadable")
        await drainMainQueue()
        #expect(recorder.sessions[1].cancellationCount == 1)
        guard case .failure = model.launchState else {
            Issue.record("Expected drop failure"); return
        }
    }

    @Test("URL sheet presentation does not replace history, loading or failure")
    func urlSheetPreservesUnderlyingState() {
        let recorder = LaunchRecorder()
        recorder.recentLaunches = [.init(targets: ["test:recent"])]
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        model.showRecentLaunches()
        model.showURLInput()
        #expect(model.isShowingURLSheet && model.isShowingRecentLaunchesPage)
        model.isShowingURLSheet = false
        model.launch("test:pending")
        model.showURLInput()
        model.isShowingURLSheet = false
        #expect(recorder.sessions[0].cancellationCount == 0)
        guard case .loading = model.launchState else { Issue.record("Lost loading state"); return }
        recorder.failLaunch(at: 0, with: .init(title: "Failed", message: "fixture", details: nil))
        model.showURLInput()
        model.isShowingURLSheet = false
        guard case .failure = model.launchState else { Issue.record("Lost failure state"); return }
    }

    @Test("Callbacks from a replaced session cannot terminate or overwrite the app")
    func ignoresStaleSessionCallbacks() {
        let recorder = LaunchRecorder()
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        model.launch("test:old")
        model.launch("test:new")
        recorder.failLaunch(at: 0, with: .init(title: "Failed", message: "fixture", details: nil))
        recorder.completeLaunch(at: 0)
        #expect(recorder.terminationCount == 0)
        guard case .loading(let targets, _) = model.launchState else {
            Issue.record("Stale callback replaced state"); return
        }
        #expect(targets == ["test:new"])
    }

    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

}

@MainActor
private final class TestLaunchSession: MPVLaunchSessionControlling {
    private(set) var cancellationCount = 0

    func cancel() {
        cancellationCount += 1
    }
}

@MainActor
private final class LaunchRecorder {
    struct Launch {
        let targets: [String]
        let remember: Bool
    }

    var recentLaunches: [MPVLaunchPersistence.RecentLaunch] = []
    var dropCallbacks: [@Sendable (String?, String?) -> Void] = []
    private(set) var launches: [Launch] = []
    private(set) var sessions: [TestLaunchSession] = []
    private(set) var clearCount = 0
    private(set) var removeCount = 0
    private(set) var terminationCount = 0
    private(set) var activationCount = 0
    private var readyCallbacks: [
        @MainActor @Sendable () -> Void
    ] = []
    private var failureCallbacks: [
        @MainActor @Sendable (MPVLaunchFailure) -> Void
    ] = []

    func dependencies() -> LauncherViewModel.Dependencies {
        LauncherViewModel.Dependencies(
            validatedTarget: MPVProcessManager.validatedTarget,
            launch: { [weak self] targets, remember, onReady, onFailure in
                guard let self else { return nil }
                let session = TestLaunchSession()
                self.launches.append(Launch(
                    targets: targets.map(\.resolved),
                    remember: remember
                ))
                self.sessions.append(session)
                self.readyCallbacks.append(onReady)
                self.failureCallbacks.append(onFailure)
                return session
            },
            recentLaunches: { [weak self] in
                self?.recentLaunches ?? []
            },
            removeRecentLaunch: { [weak self] launch in
                self?.removeCount += 1
                self?.recentLaunches.removeAll { $0 == launch }
            },
            clearLastLaunch: { [weak self] in
                self?.clearCount += 1
                self?.recentLaunches = []
            },
            terminateApplication: { [weak self] in
                self?.terminationCount += 1
            },
            activateApplication: { [weak self] in
                self?.activationCount += 1
            },
            loadDropTarget: { [weak self] _, completion in
                self?.dropCallbacks.append(completion)
            },
            clipboardText: { nil }
        )
    }

    func completeLaunch(at index: Int) {
        readyCallbacks[index]()
    }

    func failLaunch(at index: Int, with failure: MPVLaunchFailure) {
        failureCallbacks[index](failure)
    }
}
