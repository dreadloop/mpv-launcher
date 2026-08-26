import Foundation
import Testing
@testable import MPVLauncher

@Suite("MPV process manager launch")
@MainActor
struct MPVProcessManagerLaunchTests {
    @Test("Empty validated input reports a failure without starting")
    func rejectsEmptyInput() {
        var receivedFailure: MPVLaunchFailure?
        var didBecomeReady = false

        let session = MPVProcessManager.launch(
            validatedTargets: [],
            onReady: { didBecomeReady = true },
            onFailure: { receivedFailure = $0 }
        )

        #expect(session == nil)
        #expect(!didBecomeReady)
        #expect(receivedFailure?.title == "Nothing to Open")
    }

    @Test("A process-start error reports failure and preserves storage")
    func reportsProcessStartFailure() throws {
        let suiteName = "MPVLauncherStartFailure.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let persistence = MPVLaunchPersistence(defaults: defaults)
        persistence.store(["test:previous"])
        guard case .success(let target) =
                MPVProcessManager.validatedTarget("test:start-failure") else {
            Issue.record("Expected a valid synthetic target")
            return
        }
        let missingExecutable = URL(
            fileURLWithPath: "/tmp/missing-mpv-\(UUID().uuidString)"
        )
        var receivedFailure: MPVLaunchFailure?
        var didBecomeReady = false

        let session = MPVProcessManager.launch(
            validatedTargets: [target],
            executableURL: missingExecutable,
            persistenceOverride: persistence,
            onReady: { didBecomeReady = true },
            onFailure: { receivedFailure = $0 }
        )

        #expect(session == nil)
        #expect(!didBecomeReady)
        #expect(receivedFailure?.title == "MPV Couldn’t Start")
        #expect(receivedFailure?.details?.isEmpty == false)
        #expect(persistence.recentLaunches.first?.targets == ["test:previous"])
    }
}
