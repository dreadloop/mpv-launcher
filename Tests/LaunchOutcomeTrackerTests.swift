import Testing
@testable import MPVLauncher

@Suite("Launch outcome state")
struct LaunchOutcomeTrackerTests {
    @Test("Idle before a load produces the generic terminal reason")
    func idleBeforeLoad() {
        let tracker = MPVLaunchOutcomeTracker()
        #expect(
            tracker.idleFailureReason
                == "MPV returned to idle before it finished loading the target."
        )
    }

    @Test("A failed playlist entry is retained until idle")
    func failedEntryThenIdle() {
        var tracker = MPVLaunchOutcomeTracker()
        tracker.recordLoadFailure("first item failed")

        #expect(tracker.didEncounterLoadFailure)
        #expect(tracker.idleFailureReason == "first item failed")
        #expect(
            tracker.terminationOutcome(status: 1, exitedNormally: true)
                == .failure(eventReason: "first item failed")
        )
    }

    @Test("A failed entry without a reason gets a useful default")
    func failedEntryWithoutReason() {
        var tracker = MPVLaunchOutcomeTracker()

        tracker.recordLoadFailure(nil)

        #expect(
            tracker.pendingLoadFailureReason
                == "MPV reported an error while loading the target."
        )
    }

    @Test("A later loaded entry clears the pending playlist failure")
    func failedEntryThenLoad() {
        var tracker = MPVLaunchOutcomeTracker()
        tracker.recordLoadFailure("first item failed")
        tracker.recordFileLoaded()

        #expect(tracker.didLoadFile)
        #expect(tracker.pendingLoadFailureReason == nil)
        #expect(tracker.idleFailureReason == nil)
        #expect(
            tracker.terminationOutcome(status: 1, exitedNormally: true)
                == .success
        )
    }

    @Test("A failure reported after a load cannot undo acceptance")
    func failureAfterLoad() {
        var tracker = MPVLaunchOutcomeTracker()
        tracker.recordFileLoaded()

        tracker.recordLoadFailure("late playlist failure")

        #expect(tracker.didEncounterLoadFailure)
        #expect(tracker.pendingLoadFailureReason == nil)
        #expect(
            tracker.terminationOutcome(status: 1, exitedNormally: true)
                == .success
        )
    }

    @Test("A normal exit after a load is successful")
    func normalExitAfterLoad() {
        var tracker = MPVLaunchOutcomeTracker()
        tracker.recordFileLoaded()

        #expect(
            tracker.terminationOutcome(status: 0, exitedNormally: true)
                == .success
        )
    }

    @Test("A signal exit after a load is not successful")
    func signalExitAfterLoad() {
        var tracker = MPVLaunchOutcomeTracker()
        tracker.recordFileLoaded()

        #expect(
            tracker.terminationOutcome(status: 15, exitedNormally: false)
                == .failure(eventReason: nil)
        )
    }

    @Test("Only the first terminal failure wins")
    func firstTerminalFailureWins() {
        var tracker = MPVLaunchOutcomeTracker()

        let acceptedFirst = tracker.recordTerminalFailure("timeout")
        let acceptedSecond = tracker.recordTerminalFailure("later failure")
        #expect(acceptedFirst)
        #expect(!acceptedSecond)
        #expect(tracker.terminalFailureReason == "timeout")
    }

    @Test("A terminal monitoring failure prevents success")
    func terminalFailureAfterLoad() {
        var tracker = MPVLaunchOutcomeTracker()
        tracker.recordFileLoaded()
        _ = tracker.recordTerminalFailure("oversized message")

        #expect(
            tracker.terminationOutcome(status: 0, exitedNormally: true)
                == .failure(eventReason: "oversized message")
        )
    }
}
