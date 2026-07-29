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

    @Test("Reopen Last launches stored targets without remembering again")
    func reopensStoredBatch() {
        let recorder = LaunchRecorder()
        recorder.storedTargets = ["test:one", "test:two"]
        recorder.reopenAvailable = true
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.reopenLastLaunch()

        #expect(recorder.launches.count == 1)
        #expect(recorder.launches[0].targets == ["test:one", "test:two"])
        #expect(!recorder.launches[0].remember)
    }

    @Test("Clearing Reopen Last delegates to storage and updates availability")
    func clearsStoredBatch() {
        let recorder = LaunchRecorder()
        recorder.reopenAvailable = true
        let viewModel = LauncherViewModel(
            dependencies: recorder.dependencies()
        )

        viewModel.clearLastLaunch()

        #expect(recorder.clearCount == 1)
        #expect(!viewModel.canReopenLastLaunch)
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

    var storedTargets: [String] = []
    var reopenAvailable = false
    private(set) var launches: [Launch] = []
    private(set) var sessions: [TestLaunchSession] = []
    private(set) var clearCount = 0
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
            lastLaunchTargets: { [weak self] in
                self?.storedTargets ?? []
            },
            canReopenLastLaunch: { [weak self] in
                self?.reopenAvailable ?? false
            },
            clearLastLaunch: { [weak self] in
                self?.clearCount += 1
                self?.storedTargets = []
                self?.reopenAvailable = false
            },
            terminateApplication: { [weak self] in
                self?.terminationCount += 1
            },
            activateApplication: { [weak self] in
                self?.activationCount += 1
            }
        )
    }

    func completeLaunch(at index: Int) {
        readyCallbacks[index]()
    }

    func failLaunch(at index: Int, with failure: MPVLaunchFailure) {
        failureCallbacks[index](failure)
    }
}
