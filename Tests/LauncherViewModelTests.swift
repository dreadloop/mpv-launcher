import AppKit
import Combine
import Foundation
import Testing
@testable import MPVLauncher

@Suite("Launcher view model")
@MainActor
struct LauncherViewModelTests {
    @Test("Launches a valid batch once in input order")
    func launchesValidBatchInOrder() async throws {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch(["test:first", "test:second"])
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(recorder.launches.count == 1)
        #expect(recorder.launches[0].targets == ["test:first", "test:second"])
        #expect(recorder.launches[0].historyMode == .record)
        guard case .loading(let retryTargets, _, _) = viewModel.launchState else {
            Issue.record("Expected the loading state")
            return
        }
        #expect(retryTargets == ["test:first", "test:second"])
    }

    @Test("Loading status follows confirmed progress after the display delay")
    func reportsLoadingProgress() async {
        let recorder = LaunchRecorder()
        let model = LauncherViewModel(dependencies: recorder.dependencies())

        model.launch("test:pending")
        guard case .loading(_, let displayTargets, let initial) = model.launchState else {
            Issue.record("Expected initial loading state"); return
        }
        #expect(displayTargets == ["test:pending"])
        #expect(initial == .preparing)
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(await TestSupport.waitUntil { self.status(of: model) == .connecting })

        recorder.reportProgress(.connected, at: 0)
        #expect(status(of: model) == .connecting)
        #expect(await TestSupport.waitUntil { self.status(of: model) == .waitingForMedia })

        recorder.reportProgress(.fileStarted, at: 0)
        #expect(status(of: model) == .waitingForMedia)
        recorder.reportProgress(.fileLoaded, at: 0)
        #expect(await TestSupport.waitUntil { self.status(of: model) == .mediaLoaded })

        recorder.completeLaunch(at: 0)
        recorder.reportProgress(.connected, at: 0)
        #expect(await TestSupport.waitUntil { recorder.terminationCount == 1 })
        #expect(status(of: model) == .mediaLoaded)
    }

    @Test("A slow drop reports collection without repeating a target label")
    func reportsDropCollection() async {
        let recorder = LaunchRecorder()
        let model = LauncherViewModel(dependencies: recorder.dependencies())

        #expect(model.handleDrop(providers: [NSItemProvider()]))
        #expect(await TestSupport.waitUntil {
            self.status(of: model) == .readingDroppedItems
        })
        guard case .loading(_, let displayTargets, _) = model.launchState else {
            Issue.record("Expected drop collection state"); return
        }
        #expect(displayTargets.isEmpty)

        model.cancelLaunch()
        recorder.dropCallbacks[0]("test:late", nil)
        guard case .idle = model.launchState else {
            Issue.record("Canceled drop replaced idle state"); return
        }
    }

    @Test("Slow validation reports checking and retains the target label")
    func reportsValidation() async {
        let recorder = LaunchRecorder()
        var dependencies = recorder.dependencies()
        var continuation: CheckedContinuation<
            Result<MPVProcessManager.ValidatedTarget, MPVLaunchFailure>, Never
        >?
        dependencies.validatedTarget = { target in
            await withCheckedContinuation { continuation = $0 }
        }
        let model = LauncherViewModel(dependencies: dependencies)
        var observedStatuses: [LauncherViewModel.LoadingStatus] = []
        let subscription = model.$launchState.sink { state in
            if case .loading(_, _, let status) = state {
                observedStatuses.append(status)
            }
        }
        defer { subscription.cancel() }

        model.launch("test:waiting")
        #expect(await TestSupport.waitUntil { continuation != nil })
        #expect(await TestSupport.waitUntil { self.status(of: model) == .checkingItems })
        if case .loading(_, let displayTargets, _) = model.launchState {
            #expect(displayTargets == ["test:waiting"])
        } else {
            Issue.record("Expected validation state")
        }
        continuation?.resume(returning: MPVProcessManager.validatedTarget("test:waiting"))
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(await TestSupport.waitUntil { self.status(of: model) == .connecting })
        if let checkingIndex = observedStatuses.firstIndex(of: .checkingItems) {
            #expect(!observedStatuses.dropFirst(checkingIndex + 1).contains(.preparing))
        } else {
            Issue.record("Checking status never appeared")
        }
    }

    @Test("A slow drop keeps its status until validation reports its own stage")
    func dropStatusContinuesIntoValidation() async {
        let recorder = LaunchRecorder()
        var dependencies = recorder.dependencies()
        var continuation: CheckedContinuation<
            Result<MPVProcessManager.ValidatedTarget, MPVLaunchFailure>, Never
        >?
        dependencies.validatedTarget = { _ in
            await withCheckedContinuation { continuation = $0 }
        }
        let model = LauncherViewModel(dependencies: dependencies)
        var observedStatuses: [LauncherViewModel.LoadingStatus] = []
        let subscription = model.$launchState.sink { state in
            if case .loading(_, _, let status) = state {
                observedStatuses.append(status)
            }
        }
        defer { subscription.cancel() }

        #expect(model.handleDrop(providers: [NSItemProvider()]))
        #expect(await TestSupport.waitUntil {
            self.status(of: model) == .readingDroppedItems
        })
        recorder.dropCallbacks[0]("test:dropped", nil)
        #expect(await TestSupport.waitUntil { continuation != nil })
        #expect(await TestSupport.waitUntil { self.status(of: model) == .checkingItems })
        continuation?.resume(returning: MPVProcessManager.validatedTarget("test:dropped"))
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(await TestSupport.waitUntil { self.status(of: model) == .connecting })
        if let readingIndex = observedStatuses.firstIndex(of: .readingDroppedItems) {
            #expect(!observedStatuses.dropFirst(readingIndex + 1).contains(.preparing))
        } else {
            Issue.record("Reading status never appeared")
        }
    }

    @Test("Cancel and replacement input discard pending and late progress")
    func ignoresSupersededProgress() async {
        let recorder = LaunchRecorder()
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        model.launch("test:first")
        #expect(await TestSupport.waitUntil { !model.isValidating })
        recorder.reportProgress(.connected, at: 0)
        model.launch("test:second")
        #expect(await TestSupport.waitUntil { !model.isValidating })
        recorder.reportProgress(.fileLoaded, at: 0)
        #expect(await TestSupport.waitUntil { self.status(of: model) == .connecting })
        #expect(recorder.sessions[0].cancellationCount == 1)

        recorder.reportProgress(.connected, at: 1)
        model.cancelLaunch()
        recorder.reportProgress(.fileLoaded, at: 1)
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard case .idle = model.launchState else {
            Issue.record("Late progress replaced idle state"); return
        }
        #expect(recorder.sessions[1].cancellationCount == 1)
    }

    private func status(of model: LauncherViewModel) -> LauncherViewModel.LoadingStatus? {
        guard case .loading(_, _, let status) = model.launchState else { return nil }
        return status
    }

    @Test("Explicit URL entry normalizes a scheme-less web address")
    func normalizesExplicitURLInput() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launchURL("  example.com/video  ")
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(recorder.launches.count == 1)
        #expect(
            recorder.launches[0].targets
                == ["https://example.com/video"]
        )
    }

    @Test("An empty batch reports the dedicated failure")
    func emptyBatchDoesNotLaunch() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch([])
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(recorder.launches.isEmpty)
        guard case .failure(let targets, let failure) =
                viewModel.launchState else {
            Issue.record("Expected an empty-batch failure")
            return
        }
        #expect(targets.isEmpty)
        #expect(failure.title == "Nothing to open")
    }

    @Test("An all-invalid batch never creates a session")
    func allInvalidBatchDoesNotLaunch() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch([
            "/tmp/missing-\(UUID().uuidString)",
            "also-not-a-url"
        ])
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(recorder.launches.isEmpty)
        guard case .failure(_, let failure) = viewModel.launchState else {
            Issue.record("Expected a validation failure")
            return
        }
        #expect(failure.title == "Item not found")
    }

    @Test("A mixed batch waits for approval and launches only valid items")
    func mixedBatchRequiresApproval() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        let missing = "/tmp/missing-\(UUID().uuidString)"

        viewModel.launch(["test:first", missing, "test:second"])
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(recorder.launches.isEmpty)
        #expect(viewModel.isShowingPartialValidationAlert)
        #expect(viewModel.partialValidationMessage.contains(
            "1 item can’t be opened"
        ))
        #expect(viewModel.partialValidationMessage.hasSuffix(
            "Skip it and open the remaining 2 items?"
        ))

        viewModel.openRemainingItems()

        #expect(recorder.launches.count == 1)
        #expect(recorder.launches[0].targets == ["test:first", "test:second"])
        #expect(!viewModel.isShowingPartialValidationAlert)
    }

    @Test("Canceling a mixed-batch prompt starts nothing")
    func cancelsMixedBatch() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch([
            "test:valid",
            "/tmp/missing-\(UUID().uuidString)"
        ])
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })
        viewModel.cancelPartialLaunch()
        viewModel.openRemainingItems()

        #expect(recorder.launches.isEmpty)
        #expect(!viewModel.isShowingPartialValidationAlert)
    }

    @Test("A long mixed-batch warning summarizes omitted failures")
    func summarizesLongMixedBatch() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        let missing = (0..<7).map {
            "/tmp/missing-\($0)-\(UUID().uuidString)"
        }

        viewModel.launch(["test:valid"] + missing)
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(viewModel.isShowingPartialValidationAlert)
        #expect(viewModel.partialValidationMessage.contains(
            "7 items can’t be opened"
        ))
        #expect(viewModel.partialValidationMessage.contains("2 more items"))
        #expect(viewModel.partialValidationMessage.hasSuffix(
            "Skip them and open the remaining 1 item?"
        ))
    }

    @Test("Starting another launch cancels the pending session")
    func newLaunchCancelsPreviousSession() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch("test:first")
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })
        let firstSession = recorder.sessions[0]
        viewModel.launch("test:second")
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(firstSession.cancellationCount == 1)
        #expect(recorder.launches.count == 2)
        #expect(recorder.launches[1].targets == ["test:second"])
    }

    @Test("Cancel returns to idle and terminates the active session")
    func cancelLaunch() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch("test:pending")
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })
        let session = recorder.sessions[0]
        viewModel.cancelLaunch()

        #expect(session.cancellationCount == 1)
        guard case .idle = viewModel.launchState else {
            Issue.record("Expected the idle state")
            return
        }
    }

    @Test("Application termination cancels the pending session")
    func terminationCancelsLaunch() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.launch("test:pending")
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })
        let session = recorder.sessions[0]
        viewModel.prepareForApplicationTermination()

        #expect(session.cancellationCount == 1)
    }

    @Test("A session failure becomes retryable and activates the app")
    func reportsSessionFailure() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        viewModel.launch("test:failure")
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })
        let failure = MPVLaunchFailure(
            title: "Failed",
            message: "Could not load",
            details: "fixture"
        )

        recorder.failLaunch(at: 0, with: failure)

        #expect(recorder.presentCount == 1)
        guard case .failure(let targets, let received) =
                viewModel.launchState else {
            Issue.record("Expected the failure state")
            return
        }
        #expect(targets == ["test:failure"])
        #expect(received == failure)
    }

    @Test("Retry starts the failed batch again")
    func retriesFailedLaunch() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        viewModel.launch(["test:first", "test:second"])
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })
        recorder.failLaunch(
            at: 0,
            with: MPVLaunchFailure(
                title: "Failed",
                message: "Could not load",
                details: nil
            )
        )

        viewModel.retryLaunch()
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(recorder.launches.count == 2)
        #expect(
            recorder.launches[1].targets
                == ["test:first", "test:second"]
        )
        #expect(recorder.launches[1].historyMode == .record)
    }

    @Test("Retry outside a failure state does nothing")
    func ignoresRetryWhileIdle() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.retryLaunch()
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(recorder.launches.isEmpty)
    }

    @Test("Dismissing a failure returns to idle")
    func dismissesFailure() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        viewModel.launch("/tmp/missing-\(UUID().uuidString)")
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        viewModel.dismissFailure()

        guard case .idle = viewModel.launchState else {
            Issue.record("Expected the idle state")
            return
        }
    }

    @Test("A session success requests launcher termination")
    func completesSuccessfulLaunch() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )
        viewModel.launch("test:success")
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        recorder.completeLaunch(at: 0)

        #expect(await TestSupport.waitUntil { recorder.terminationCount == 1 })
    }

    @Test("Input that arrives before the deferred quit keeps the app open")
    func inputBeforeQuitWins() async throws {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(dependencies: recorder.dependencies())
        viewModel.launch("test:success")
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        recorder.completeLaunch(at: 0)
        viewModel.launch("test:next")
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(recorder.terminationCount == 0)
    }

    @Test("The view model exposes the stored history")
    func exposesRecentLaunches() async {
        let recorder = LaunchRecorder()
        recorder.recentLaunches = [.init(targets: ["test:one"])]
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        #expect(viewModel.recentLaunches == recorder.recentLaunches)
    }

    @Test("Reopen Most Recent sends the newest complete batch with the reopen policy")
    func reopensMostRecentBatch() async {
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
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(recorder.launches.count == 1)
        #expect(
            recorder.launches[0].targets
                == ["test:newest", "test:second"]
        )
        #expect(recorder.launches[0].historyMode == .reopen)
        #expect(viewModel.recentLaunches == originalHistory)
        #expect(recorder.recentLaunches == originalHistory)
    }

    @Test("Reopen Most Recent does nothing when history is empty")
    func ignoresReopenMostRecentWithoutHistory() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.reopenMostRecentLaunch()
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(recorder.launches.isEmpty)
        #expect(!viewModel.hasRecentLaunches)
        #expect(viewModel.recentLaunches.isEmpty)
    }

    @Test("A selected recent batch enables promotion after success")
    func opensRecentBatchForPromotion() async {
        let recorder = LaunchRecorder()
        recorder.recentLaunches = [
            .init(targets: ["test:newest"]),
            .init(targets: ["test:older", "test:second"])
        ]
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.reopenRecentLaunch(recorder.recentLaunches[1])
        #expect(await TestSupport.waitUntil { !viewModel.isValidating })

        #expect(recorder.launches.count == 1)
        #expect(recorder.launches[0].targets == ["test:older", "test:second"])
        #expect(recorder.launches[0].historyMode == .reopen)
        #expect(viewModel.recentLaunches == recorder.recentLaunches)
    }

    @Test("Removing recent batches updates history")
    func removesRecentBatches() async {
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

        viewModel.removeRecentLaunch(newest)

        #expect(recorder.removeCount == 1)
        #expect(viewModel.recentLaunches.first?.targets == ["test:older"])

        viewModel.removeRecentLaunch(older)

        #expect(!viewModel.hasRecentLaunches)
        #expect(viewModel.recentLaunches.isEmpty)
    }

    @Test("An idle startup reconciles Dock entries right away")
    func reconcilesDockEntriesWhenIdle() {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(dependencies: recorder.dependencies())

        viewModel.reconcileRecentDocumentsIfIdle()

        #expect(recorder.reconcileCount == 1)
    }

    @Test("A startup launch reconciles Dock entries once, after validation")
    func reconcilesDockEntriesAfterValidation() async {
        let recorder = LaunchRecorder()
        var countDuringValidation: Int?
        var dependencies = recorder.dependencies()
        dependencies.validatedTarget = { target in
            countDuringValidation = recorder.reconcileCount
            return MPVProcessManager.validatedTarget(target)
        }
        let viewModel = LauncherViewModel(dependencies: dependencies)

        viewModel.launch("test:one")
        viewModel.reconcileRecentDocumentsIfIdle()
        #expect(recorder.reconcileCount == 0)
        #expect(await TestSupport.waitUntil { recorder.launches.count == 1 })
        #expect(countDuringValidation == 0)
        #expect(recorder.reconcileCount == 1)

        viewModel.launch("test:two")
        #expect(await TestSupport.waitUntil { recorder.launches.count == 2 })
        #expect(recorder.reconcileCount == 1)
    }

    @Test("A launch without a deferred startup check leaves Dock entries alone")
    func launchWithoutDeferredReconcile() async {
        let recorder = LaunchRecorder()
        let viewModel = LauncherViewModel(dependencies: recorder.dependencies())

        viewModel.launch("test:one")

        #expect(await TestSupport.waitUntil { recorder.launches.count == 1 })
        #expect(recorder.reconcileCount == 0)
    }

    @Test("Clearing recent launches delegates to storage and updates availability")
    func clearsStoredBatch() async {
        let recorder = LaunchRecorder()
        recorder.recentLaunches = [.init(targets: ["test:one"])]
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.clearRecentLaunches()

        #expect(recorder.clearCount == 1)
        #expect(!viewModel.hasRecentLaunches)
    }
    @Test("Retry retains the reopen policy")
    func recentRetryRetainsPolicy() async {
        let recorder = LaunchRecorder()
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        model.reopenRecentLaunch(.init(targets: ["test:older"]))
        #expect(await TestSupport.waitUntil { !model.isValidating })
        recorder.failLaunch(at: 0, with: .init(title: "Failed", message: "fixture", details: nil))
        model.retryLaunch()
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(recorder.launches.map(\.historyMode) == [.reopen, .reopen])
    }

    @Test("Validation failure and mixed-batch retry retain the reopen policy")
    func recentValidationRetryRetainsPolicy() async {
        let recorder = LaunchRecorder()
        var valid = false
        var deps = recorder.dependencies()
        deps.validatedTarget = { target in
            valid ? MPVProcessManager.validatedTarget(target)
                : .failure(.init(title: "Missing", message: "fixture", details: nil))
        }
        let model = LauncherViewModel(dependencies: deps)
        model.reopenRecentLaunch(.init(targets: ["test:older"]))
        #expect(await TestSupport.waitUntil { !model.isValidating })
        valid = true
        model.retryLaunch()
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(recorder.launches.count == 1)
        #expect(recorder.launches[0].historyMode == .reopen)
        model.reopenRecentLaunch(.init(targets: ["test:older", "missing-without-scheme"]))
        #expect(await TestSupport.waitUntil { !model.isValidating })
        model.openRemainingItems()
        recorder.failLaunch(at: 1, with: .init(title: "Failed", message: "fixture", details: nil))
        model.retryLaunch()
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(recorder.launches.map(\.historyMode) == [.reopen, .reopen, .reopen])
    }

    @Test("A stale drop success or failure cannot replace a newer launch")
    func discardsStaleDrops() async {
        for result in ["test:stale", nil] as [String?] {
            let recorder = LaunchRecorder()
            let model = LauncherViewModel(dependencies: recorder.dependencies())
            #expect(model.handleDrop(providers: [NSItemProvider()]))
            model.launch("test:new")
        #expect(await TestSupport.waitUntil { !model.isValidating })
            recorder.dropCallbacks[0](result, "fixture failure")
            await drainMainQueue()
        #expect(await TestSupport.waitUntil { !model.isValidating })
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
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(recorder.launches.map(\.targets) == [["test:first", "test:second"]])
    }

    @Test("Duplicate drop callbacks wait for the other provider and launch once")
    func duplicateDropCallbacks() async {
        let recorder = LaunchRecorder()
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        #expect(model.handleDrop(providers: [NSItemProvider(), NSItemProvider()]))
        recorder.dropCallbacks[0]("test:first", nil)
        recorder.dropCallbacks[0](nil, "Duplicate failure")
        await drainMainQueue()
        #expect(recorder.launches.isEmpty)
        guard case .loading = model.launchState else {
            Issue.record("Drop completed before the second provider"); return
        }
        recorder.dropCallbacks[1]("test:second", nil)
        await drainMainQueue()
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(recorder.launches.map(\.targets) == [["test:first", "test:second"]])
        recorder.dropCallbacks[1]("test:late", nil)
        await drainMainQueue()
        #expect(recorder.launches.count == 1)
    }

    @Test("Failure details copy through the injected clipboard")
    func copiesFailureDetails() async {
        let recorder = LaunchRecorder()
        var dependencies = recorder.dependencies()
        var writes: [String] = []
        var clipboardSucceeds = true
        dependencies.writeClipboard = { text in
            writes.append(text)
            return clipboardSucceeds
        }
        let model = LauncherViewModel(dependencies: dependencies)
        #expect(!model.copyFailureDetails())

        model.launch("test:item")
        #expect(await TestSupport.waitUntil { !model.isValidating })
        recorder.failLaunch(at: 0, with: .init(title: "Failed", message: "fixture", details: "mpv output"))
        #expect(model.copyFailureDetails())
        clipboardSucceeds = false
        #expect(!model.copyFailureDetails())
        #expect(writes == ["mpv output", "mpv output"])

        model.dismissFailure()
        model.launchURLFromClipboard()
        guard case .failure(_, let error) = model.launchState else {
            Issue.record("Expected the empty-clipboard failure"); return
        }
        #expect(error.message == "Copy a URL, then try again.")
        #expect(!model.copyFailureDetails())
        #expect(writes.count == 2)
    }

    @Test("Submitted input returns Cancel and failure Back to the launcher", arguments: ["failure", "cancel", "invalid", "clipboard", "drop"])
    func submittedInputReturnsToLauncher(_ outcome: String) async {
        let recorder = LaunchRecorder()
        recorder.recentLaunches = [.init(targets: ["test:recent"])]
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        model.showURLInput()
        model.inputURL = "https://example.com/draft"
        model.isShowingURLSheet = false
        switch outcome {
        case "clipboard": model.launchURLFromClipboard()
        case "drop":
            #expect(model.handleDrop(providers: [NSItemProvider()]))
            recorder.dropCallbacks[0](nil, "Unreadable item")
            await drainMainQueue()
        default:
            model.showURLInput()
            model.inputURL = "https://example.com/draft"
            model.launchURL(outcome == "invalid" ? "http://" : model.inputURL)
            #expect(!model.isShowingURLSheet)
            #expect(await TestSupport.waitUntil { !model.isValidating })
            if outcome == "failure" {
                recorder.failLaunch(at: 0, with: .init(title: "Failed", message: "fixture", details: nil))
            } else if outcome == "cancel" {
                model.cancelLaunch()
            }
        }
        if outcome != "cancel" {
            guard case .failure = model.launchState else {
                Issue.record("Expected input or session failure"); return
            }
            model.dismissFailure()
        }
        guard case .idle = model.launchState else {
            Issue.record("Expected the launcher after Back or Cancel"); return
        }
        #expect(model.recentLaunches == recorder.recentLaunches)
    }

    // AppKit drops a sheet or alert requested while its window is minimized, so
    // the window must return before the model asks for one.
    @Test("Actions and problems that need the window restore it first", arguments: [
        "picker", "sheet", "clipboard", "empty clipboard", "reopen", "invalid", "mixed", "drop",
        "config", "config error", "reveal"
    ])
    func restoresWindowBeforeShowing(_ entry: String) async {
        let recorder = LaunchRecorder()
        let recent = MPVLaunchPersistence.RecentLaunch(
            targets: [entry == "reveal" ? "/tmp/missing.mkv" : "test:recent"]
        )
        recorder.recentLaunches = [recent]
        var dependencies = recorder.dependencies()
        dependencies.clipboardText = { entry == "clipboard" ? "https://example.com/video" : nil }
        dependencies.localItemExists = { _ in false }
        var model: LauncherViewModel?
        var presentCount = 0
        var didPromptBeforePresenting = false
        var pickerPresentCount: Int?
        dependencies.presentLauncher = {
            presentCount += 1
            guard let model else { return }
            if model.isShowingURLSheet || model.isShowingPartialValidationAlert
                || model.isShowingConfigCreationAlert || model.isShowingConfigDirectoryError
                || model.recentActionError != nil {
                didPromptBeforePresenting = true
            }
        }
        dependencies.chooseFiles = {
            pickerPresentCount = presentCount
            return nil
        }
        dependencies.configDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-\(UUID().uuidString)", isDirectory: true)
        if entry == "config error" {
            // A folder cannot be created inside a device file.
            dependencies.configDirectory = URL(fileURLWithPath: "/dev/null/mpv", isDirectory: true)
        }
        let viewModel = LauncherViewModel(dependencies: dependencies)
        model = viewModel

        switch entry {
        case "picker":
            viewModel.openFilePicker()
            #expect(pickerPresentCount == 1)
        case "sheet":
            viewModel.showURLInput()
            #expect(viewModel.isShowingURLSheet)
        case "clipboard", "empty clipboard": viewModel.launchURLFromClipboard()
        case "reopen": viewModel.reopenMostRecentLaunch()
        case "invalid":
            viewModel.launch("missing-without-scheme")
            #expect(presentCount == 0)
            #expect(await TestSupport.waitUntil { !viewModel.isValidating })
        case "mixed":
            viewModel.launch(["test:item", "missing-without-scheme"])
            #expect(await TestSupport.waitUntil { viewModel.isShowingPartialValidationAlert })
        case "drop":
            #expect(viewModel.handleDrop(providers: [NSItemProvider()]))
            recorder.dropCallbacks[0](nil, "Unreadable item")
            await drainMainQueue()
        case "config error":
            viewModel.createMPVConfigDirectory()
            #expect(viewModel.isShowingConfigDirectoryError)
        case "reveal":
            await viewModel.performRecentTargetAction(for: recent, at: 0)
            #expect(viewModel.recentActionError != nil)
        default:
            viewModel.openMPVConfigDirectory()
            #expect(viewModel.isShowingConfigCreationAlert)
        }
        #expect(presentCount > 0)
        #expect(!didPromptBeforePresenting)
        model = nil
    }

    @Test("Reopening Open URL keeps the current draft")
    func openURLKeepsDraft() {
        let model = LauncherViewModel(dependencies: LaunchRecorder().dependencies())
        model.showURLInput()
        model.inputURL = "https://example.com/draft"
        model.showURLInput()
        #expect(model.inputURL == "https://example.com/draft")
        #expect(model.isShowingURLSheet)
    }

    @Test("The file picker replaces a pending mixed-batch alert")
    func pickerDismissesMixedBatchAlert() async {
        let recorder = LaunchRecorder()
        var dependencies = recorder.dependencies()
        dependencies.chooseFiles = { nil }
        let model = LauncherViewModel(dependencies: dependencies)
        model.launch(["test:valid", "/missing/\(UUID().uuidString)"])
        #expect(await TestSupport.waitUntil { model.isShowingPartialValidationAlert })
        model.openFilePicker()
        #expect(!model.isShowingPartialValidationAlert)
        model.openRemainingItems()
        #expect(recorder.launches.isEmpty)
    }

    @Test("URL-sheet paste uses the injected clipboard")
    func pastesURLDraft() {
        let recorder = LaunchRecorder()
        recorder.recentLaunches = [.init(targets: ["test:recent"])]
        var dependencies = recorder.dependencies()
        var clipboard: String? = "  example.com/video  \n"
        dependencies.clipboardText = { clipboard }
        let model = LauncherViewModel(dependencies: dependencies)
        model.showURLInput()
        model.pasteURLFromClipboard()
        #expect(model.inputURL == "example.com/video")
        #expect(model.isShowingURLSheet)
        #expect(recorder.launches.isEmpty)
        clipboard = nil
        model.pasteURLFromClipboard()
        #expect(model.inputURL == "example.com/video")
        clipboard = " \n "
        model.pasteURLFromClipboard()
        #expect(model.inputURL.isEmpty)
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
        #expect(await TestSupport.waitUntil { !model.isValidating })
            #expect(recorder.launches.isEmpty)
        }
    }

    @Test("Input collection failures never hide an active child")
    func inputErrorsCancelActiveSession() async {
        let recorder = LaunchRecorder()
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        model.launch("test:pending")
        #expect(await TestSupport.waitUntil { !model.isValidating })
        model.launchURLFromClipboard()
        #expect(recorder.sessions[0].cancellationCount == 1)
        guard case .failure(let targets, _) = model.launchState else {
            Issue.record("Expected clipboard failure"); return
        }
        #expect(targets.isEmpty)
        model.launch("test:pending-again")
        #expect(await TestSupport.waitUntil { !model.isValidating })
        _ = model.handleDrop(providers: [NSItemProvider()])
        recorder.dropCallbacks[0](nil, "unreadable")
        await drainMainQueue()
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(recorder.sessions[1].cancellationCount == 1)
        guard case .failure = model.launchState else {
            Issue.record("Expected drop failure"); return
        }
    }

    @Test("URL sheet presentation does not replace loading or failure")
    func urlSheetPreservesUnderlyingState() async {
        let recorder = LaunchRecorder()
        recorder.recentLaunches = [.init(targets: ["test:recent"])]
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        model.launch("test:pending")
        #expect(await TestSupport.waitUntil { !model.isValidating })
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
    func ignoresStaleSessionCallbacks() async {
        let recorder = LaunchRecorder()
        let model = LauncherViewModel(dependencies: recorder.dependencies())
        model.launch("test:old")
        #expect(await TestSupport.waitUntil { !model.isValidating })
        model.launch("test:new")
        #expect(await TestSupport.waitUntil { !model.isValidating })
        recorder.failLaunch(at: 0, with: .init(title: "Failed", message: "fixture", details: nil))
        recorder.completeLaunch(at: 0)
        #expect(recorder.terminationCount == 0)
        guard case .loading(let targets, _, _) = model.launchState else {
            Issue.record("Stale callback replaced state"); return
        }
        #expect(targets == ["test:new"])
    }

    @Test("Canceled or superseded validation cannot launch or present an alert", arguments: [false, true])
    func delayedValidation(_ replace: Bool) async {
        let recorder = LaunchRecorder()
        var dependencies = recorder.dependencies()
        var continuation: CheckedContinuation<Result<MPVProcessManager.ValidatedTarget, MPVLaunchFailure>, Never>?
        dependencies.validatedTarget = { target in
            if target == "test:slow" {
                return await withCheckedContinuation { continuation = $0 }
            }
            return MPVProcessManager.validatedTarget(target)
        }
        let model = LauncherViewModel(dependencies: dependencies)
        model.launch(["test:slow", "missing"])
        #expect(await TestSupport.waitUntil { continuation != nil })
        if replace { model.launch("test:new") } else { model.cancelLaunch() }
        continuation?.resume(returning: MPVProcessManager.validatedTarget("test:slow"))
        #expect(await TestSupport.waitUntil { !model.isValidating })
        await drainMainQueue()
        #expect(!model.isShowingPartialValidationAlert)
        #expect(recorder.launches.map(\.targets) == (replace ? [["test:new"]] : []))
    }

    @Test("Validation outcomes wait for a newer URL draft", arguments: ["valid", "invalid", "mixed"])
    func validationPreservesURLDraft(_ outcome: String) async {
        let recorder = LaunchRecorder()
        var dependencies = recorder.dependencies()
        var continuation: CheckedContinuation<Result<MPVProcessManager.ValidatedTarget, MPVLaunchFailure>, Never>?
        dependencies.validatedTarget = { target in
            if target == "test:slow" { return await withCheckedContinuation { continuation = $0 } }
            return MPVProcessManager.validatedTarget(target)
        }
        let model = LauncherViewModel(dependencies: dependencies)
        model.launch(outcome == "mixed" ? ["test:slow", "missing"] : ["test:slow"], historyMode: .reopen)
        #expect(await TestSupport.waitUntil { continuation != nil })
        model.showURLInput()
        model.inputURL = "https://example.com/unfinished-draft"
        continuation?.resume(returning: MPVProcessManager.validatedTarget(outcome == "invalid" ? "missing" : "test:slow"))
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(model.isShowingURLSheet)
        #expect(model.inputURL == "https://example.com/unfinished-draft")
        #expect(recorder.launches.isEmpty)
        #expect(!model.isShowingPartialValidationAlert)
        model.isShowingURLSheet = false
        switch outcome {
        case "valid":
            #expect(recorder.launches.map(\.targets) == [["test:slow"]])
            #expect(recorder.launches.first?.historyMode == .reopen)
        case "mixed":
            #expect(model.isShowingPartialValidationAlert)
            model.openRemainingItems()
            #expect(recorder.launches.first?.historyMode == .reopen)
        default:
            guard case .failure = model.launchState else { Issue.record("Missing deferred failure"); return }
        }
    }

    @Test("Submitting a URL or canceling invalidates deferred validation", arguments: [false, true])
    func replacesDeferredValidation(_ submitURL: Bool) async {
        let recorder = LaunchRecorder()
        var dependencies = recorder.dependencies()
        var continuation: CheckedContinuation<Result<MPVProcessManager.ValidatedTarget, MPVLaunchFailure>, Never>?
        dependencies.validatedTarget = { target in
            if target == "test:slow" { return await withCheckedContinuation { continuation = $0 } }
            return MPVProcessManager.validatedTarget(target)
        }
        let model = LauncherViewModel(dependencies: dependencies)
        model.launch("test:slow")
        #expect(await TestSupport.waitUntil { continuation != nil })
        model.showURLInput()
        continuation?.resume(returning: MPVProcessManager.validatedTarget("test:slow"))
        #expect(await TestSupport.waitUntil { !model.isValidating })
        if submitURL { model.launchURL("https://example.com/new") }
        else { model.cancelLaunch() }
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(recorder.launches.map(\.targets) == (submitURL ? [["https://example.com/new"]] : []))
        #expect(!model.isShowingURLSheet)
    }

    @Test("An existing launch failure does not discard a picker selection", arguments: [false, true])
    func pickerSurvivesFailure(_ cancelPicker: Bool) async throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let recorder = LaunchRecorder()
        var dependencies = recorder.dependencies()
        dependencies.chooseFiles = {
            recorder.failLaunch(at: 0, with: .init(title: "Failed", message: "fixture", details: nil))
            return cancelPicker ? nil : [directory]
        }
        let model = LauncherViewModel(dependencies: dependencies)
        model.launch("test:pending")
        #expect(await TestSupport.waitUntil { !model.isValidating })
        model.openFilePicker()
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(recorder.launches.map(\.targets) == (cancelPicker
            ? [["test:pending"]] : [["test:pending"], [directory.path]]))
        if cancelPicker {
            guard case .failure = model.launchState else { Issue.record("Failure was lost"); return }
        }
    }

    @Test("Newer input and shutdown supersede picker results", arguments: ["launch", "cancel", "url", "picker", "shutdown", "ready"])
    func supersededPicker(_ action: String) async throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let recorder = LaunchRecorder()
        var model: LauncherViewModel!
        var dependencies = recorder.dependencies()
        var pickerCount = 0
        dependencies.chooseFiles = {
            pickerCount += 1
            if pickerCount > 1 { return nil }
            switch action {
            case "launch": model.launch("test:new")
            case "cancel": model.cancelLaunch()
            case "url": model.showURLInput()
            case "picker": model.openFilePicker()
            case "shutdown": model.prepareForApplicationTermination()
            default: recorder.completeLaunch(at: 0)
            }
            return [directory]
        }
        model = LauncherViewModel(dependencies: dependencies)
        defer { model = nil }
        model.launch("test:pending")
        #expect(await TestSupport.waitUntil { !model.isValidating })
        model.openFilePicker()
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(recorder.launches.map(\.targets) == (action == "launch"
            ? [["test:pending"], ["test:new"]] : [["test:pending"]]))
        if action == "url" { #expect(model.isShowingURLSheet) }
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
        let historyMode: MPVLaunchPersistence.HistoryMode
    }

    var recentLaunches: [MPVLaunchPersistence.RecentLaunch] = []
    var dropCallbacks: [@Sendable (String?, String?) -> Void] = []
    private(set) var launches: [Launch] = []
    private(set) var sessions: [TestLaunchSession] = []
    private(set) var clearCount = 0
    private(set) var reconcileCount = 0
    private(set) var removeCount = 0
    private(set) var terminationCount = 0
    private(set) var presentCount = 0
    private var readyCallbacks: [
        @MainActor @Sendable () -> Void
    ] = []
    private var progressCallbacks: [
        @MainActor @Sendable (MPVLaunchSession.Progress) -> Void
    ] = []
    private var failureCallbacks: [
        @MainActor @Sendable (MPVLaunchFailure) -> Void
    ] = []

    func dependencies() -> LauncherViewModel.Dependencies {
        LauncherViewModel.Dependencies(
            validatedTarget: MPVProcessManager.validatedTarget,
            launch: { [weak self] targets, historyMode, onProgress, onReady, onFailure in
                guard let self else { return nil }
                let session = TestLaunchSession()
                self.launches.append(Launch(
                    targets: targets.map(\.resolved),
                    historyMode: historyMode
                ))
                self.sessions.append(session)
                self.progressCallbacks.append(onProgress)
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
            clearRecentLaunches: { [weak self] in
                self?.clearCount += 1
                self?.recentLaunches = []
            },
            reconcileRecentDocuments: { [weak self] in
                self?.reconcileCount += 1
            },
            terminateApplication: { [weak self] in
                self?.terminationCount += 1
            },
            presentLauncher: { [weak self] in
                self?.presentCount += 1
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

    func reportProgress(_ progress: MPVLaunchSession.Progress, at index: Int) {
        progressCallbacks[index](progress)
    }

    func failLaunch(at index: Int, with failure: MPVLaunchFailure) {
        failureCallbacks[index](failure)
    }
}
