import Foundation
import Testing
@testable import MPVLauncher

@Suite("Blocking work")
@MainActor
struct BlockingWorkTests {
    @Test("Stuck filesystem checks delay neither other tasks nor later checks")
    func stuckChecksDoNotStallOtherWork() async {
        let stuckCount = ProcessInfo.processInfo.activeProcessorCount + 2
        let started = Counter()
        let release = DispatchSemaphore(value: 0)
        // Timed from here, because a stall can hold up even the wait below.
        let clock = ContinuousClock()
        let start = clock.now
        let stuck = (0..<stuckCount).map { _ in
            Task.detached {
                await DispatchQueue.filesystemChecks.performBlocking {
                    started.increment()
                    // The limit only keeps a regression from hanging the suite.
                    _ = release.wait(timeout: .now() + 10)
                }
            }
        }
        #expect(await TestSupport.waitUntil { started.value == stuckCount })

        #expect(await Task.detached { true }.value)
        guard case .success = await LauncherViewModel.Dependencies.live.validatedTarget("/") else {
            Issue.record("Expected the root folder to pass the live check"); return
        }
        #expect(await RecentLocalItemProbe().itemExists(URL(fileURLWithPath: "/")))
        #expect(clock.now - start < .seconds(5))

        for _ in 0..<stuckCount { release.signal() }
        for task in stuck { await task.value }
    }

    @Test("Live item checks run on the filesystem queue")
    func liveChecksUseTheQueue() async {
        let finished = Counter()
        // Nothing on a suspended queue can start, so a check that finishes now
        // is running somewhere else.
        DispatchQueue.filesystemChecks.suspend()
        let validation = Task {
            _ = await LauncherViewModel.Dependencies.live.validatedTarget("/")
            finished.increment()
        }
        let probe = Task {
            _ = await RecentLocalItemProbe().itemExists(URL(fileURLWithPath: "/"))
            finished.increment()
        }
        try? await Task.sleep(nanoseconds: 200_000_000)
        #expect(finished.value == 0)

        DispatchQueue.filesystemChecks.resume()
        await validation.value
        await probe.value
        #expect(finished.value == 2)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }
}
