import Darwin
import Foundation
import Testing
@testable import MPVLauncher

@Suite("MPV launch session integration", .serialized, .timeLimit(.minutes(1)))
@MainActor
struct MPVLaunchSessionIntegrationTests {
    @Test("Cancel retains an activity until a stubborn child exits after escalation")
    func cancellationActivityLifetime() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var activities: [ObjectIdentifier: String] = [:]
        var signals: [Int32] = []
        var connected = false
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://wait"],
            environment: fixture.environment,
            signalChild: { identity, signal in
                signals.append(signal)
                // Keep the fixture alive through the grace period.
                return signal == SIGTERM ? .sent : identity.send(signal)
            },
            beginActivity: { reason in
                let token = NSObject()
                activities[ObjectIdentifier(token)] = reason
                return token
            },
            endActivity: { token in activities.removeValue(forKey: ObjectIdentifier(token)) },
            onProgress: { if $0 == .connected { connected = true } },
            onReady: { _ in Issue.record("Unexpected ready") }, onFailure: { _ in Issue.record("Unexpected failure") }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(activities.values.contains("Observing mpv launch"))
        // Let the fixture receive its monitoring requests before cancelling.
        #expect(await TestSupport.waitUntil { connected })
        session.cancel()
        #expect(Array(activities.values) == ["Stopping pending mpv"])
        #expect(await TestSupport.waitUntil { signals.contains(SIGKILL) && activities.isEmpty })
        #expect(await TestSupport.waitUntil { !session.isProcessRunning })
    }

    @Test("A later playlist load remembers the entire batch, including failed entries",
          arguments: ["partial-success", "partial-success-exit"])
    func managerStoresCompletePartialSuccess(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let targets = ["integration://\(scenario)", "test:second", "test:third"]
        var readyCount = 0
        var failure: MPVLaunchFailure?
        var progress: [MPVLaunchSession.Progress] = []
        let session = try #require(MPVProcessManager.launch(
            validatedTargets: try targets.map(validatedTarget),
            executableURL: fixture.rawExecutableURL,
            playerBundleRoots: [fixture.directoryURL.appendingPathComponent("Players")],
            persistenceOverride: fixture.persistence,
            onProgress: { progress.append($0) },
            onReady: { readyCount += 1 }, onFailure: { failure = $0 }
        ))
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(fixture.persistence.recentLaunches.isEmpty)
        #expect(Array(session.launchArguments.dropFirst()) == ["--"] + targets)
        #expect(await TestSupport.waitUntil { readyCount > 0 || failure != nil })
        #expect(readyCount == 1)
        #expect(failure == nil)
        #expect(progress == [.connected, .fileStarted, .fileLoaded])
        #expect(fixture.persistence.recentLaunches == [
            .init(targets: targets, titleSources: .init(mediaTitle: "Accepted Second Item"))
        ])
        #expect(session.isProcessRunning == (scenario == "partial-success"))
    }

    @Test("A child that never answers fails within the initial deadline")
    func missingInitialSocket() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var failure: MPVLaunchFailure?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://no-response"],
            environment: fixture.environment, connectionDeadlineNanoseconds: 200_000_000,
            onReady: { _ in Issue.record("Unexpected readiness") },
            onFailure: { failure = $0 }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil { failure != nil })
        #expect(failure?.details?.contains("couldn’t establish a control connection") == true)
        #expect(failure?.title == "Couldn’t complete the launch")
        #expect(failure?.message == "mpv Launcher couldn’t complete the launch for “no-response”.")
        #expect(!session.isProcessRunning)
    }

    @Test("Passes the control connection, preserves arguments, and completes on load")
    func successfulNoWindowLaunch() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var didBecomeReady = false
        var receivedFailure: MPVLaunchFailure?
        let targets = ["integration://success", "--user-controlled-target"]
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: targets,
            environment: fixture.environment,
            onReady: { _ in didBecomeReady = true },
            onFailure: { receivedFailure = $0 }
        )
        #expect(session.launchArguments == ["--input-ipc-client=fd://3", "--"] + targets)

        try session.start()
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }

        let becameReady = await TestSupport.waitUntil {
            didBecomeReady
        }

        #expect(becameReady)
        #expect(receivedFailure == nil)
        #expect(session.isProcessRunning)

        let recorded = try fixture.recordedArguments()
        #expect(Array(recorded.dropFirst()) == ["--"] + targets)

    }

    @Test("mpv inherits only its standard streams and connection, with reset signals")
    func spawnedChildState() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var ready = false
        var environment = fixture.environment
        environment["HOME"] = fixture.directoryURL.path
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://spawn-state"],
            environment: environment, currentDirectoryPath: "/",
            onReady: { _ in ready = true }, onFailure: { Issue.record("Unexpected failure: \($0.title)") }
        )
        // The launcher keeps SIGPIPE ignored and SIGUSR1 blocked here; neither
        // may reach mpv.
        let previous = signal(SIGPIPE, SIG_IGN)
        var blocked = sigset_t(), original = sigset_t()
        sigemptyset(&blocked)
        sigaddset(&blocked, SIGUSR1)
        pthread_sigmask(SIG_BLOCK, &blocked, &original)
        defer {
            signal(SIGPIPE, previous)
            pthread_sigmask(SIG_SETMASK, &original, nil)
        }
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil { ready })

        let data = try Data(contentsOf: URL(fileURLWithPath: fixture.argumentRecordURL.path + ".spawn"))
        let state = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(state["descriptors"] as? [String: String]
            == ["0": "socket", "1": "socket", "2": "socket", "3": "socket"])
        #expect(state["ignored"] as? [Int] == [])
        #expect(state["blocked"] as? Int == 0)
        #expect(state["groupLeader"] as? Bool == true)
        let home = try #require(realpath(fixture.directoryURL.path, nil))
        defer { free(home) }
        #expect(state["directory"] as? String == String(cString: home))
    }

    @Test("After handoff mpv keeps its connection open and is told to stop sending")
    func handoffKeepsConnectionOpen() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var ready = false
        var drainPendingAtReady = false
        var quit = false
        var identity: MPVChildIdentity?
        do {
            let session = try MPVLaunchSession(
                executableURL: fixture.executableURL, targets: ["integration://handoff-keepalive"],
                environment: fixture.environment,
                onReady: { _ in
                    // Readiness is reported at once; quitting waits for the drain.
                    ready = true
                    drainPendingAtReady = MPVLaunchSession.hasPendingHandoffs
                    MPVLaunchSession.afterPendingHandoffs { quit = true }
                },
                onFailure: { Issue.record("Unexpected failure: \($0.title)") }
            )
            try session.start()
            identity = MPVChildIdentity.capture(pid: session.processIdentifier)
            #expect(await TestSupport.waitUntil { ready })
            #expect(drainPendingAtReady)
            #expect(await TestSupport.waitUntil { quit })
            #expect(!MPVLaunchSession.hasPendingHandoffs)
        }
        // The session is gone, as when the launcher exits after handoff.
        defer { cleanupChild(identity) }
        let resultURL = URL(fileURLWithPath: fixture.argumentRecordURL.path + ".keepalive")
        #expect(await TestSupport.waitUntil(timeoutNanoseconds: 6_000_000_000) {
            FileManager.default.fileExists(atPath: resultURL.path)
        })
        let result = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: resultURL)) as? [String: Any])
        #expect(result["endOfFile"] as? Bool == false)
        let received = result["received"] as? String ?? ""
        #expect(received.contains(#"["disable_event","all"]"#))
        #expect(received.contains(#"["request_log_messages","no"]"#))
        #expect(received.contains(#"["unobserve_property",16]"#))
        #expect(received.contains(#""request_id":900"#))
    }

    @Test("A file with no selected audio or video track is not accepted")
    func demuxerWithoutPlayableTracks() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let target = try validatedTarget("integration://demuxer-without-tracks")
        var didBecomeReady = false
        var failure: MPVLaunchFailure?
        let launched = MPVProcessManager.launch(
            validatedTargets: [target],
            executableURL: fixture.rawExecutableURL,
            playerBundleRoots: [fixture.directoryURL.appendingPathComponent("Players")],
            persistenceOverride: fixture.persistence,
            onReady: { didBecomeReady = true }, onFailure: { failure = $0 }
        )
        let session = try #require(launched)
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil { failure != nil })
        #expect(!didBecomeReady)
        #expect(failure?.details?.contains("no audio or video data played") == true)
        #expect(fixture.persistence.recentLaunches.isEmpty)
    }

    @Test("A selected track recovers a load that finished before IPC connected")
    func selectedTrackRecoversEarlyLoad() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var didBecomeReady = false
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://loaded-before-connection"],
            environment: fixture.environment, onReady: { _ in didBecomeReady = true },
            onFailure: { _ in Issue.record("Unexpected failure") }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil { didBecomeReady })
    }

    @Test("Retains a failed entry until idle and surfaces diagnostics")
    func allFailedLaunch() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var didBecomeReady = false
        var receivedFailure: MPVLaunchFailure?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://failure"],
            environment: fixture.environment,
            onReady: { _ in didBecomeReady = true },
            onFailure: { receivedFailure = $0 }
        )

        try session.start()
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }
        let didFail = await TestSupport.waitUntil {
            receivedFailure != nil
        }

        #expect(didFail)
        #expect(!didBecomeReady)
        #expect(receivedFailure?.title == "Couldn’t complete the launch")
        #expect(receivedFailure?.details?.contains("fixture load failed") == true)
        #expect(receivedFailure?.details?.contains("fixture diagnostic") == true)
        #expect(!session.isProcessRunning)
    }

    @Test("Rejects an oversized newline-terminated IPC message")
    func rejectsOversizedMessage() async throws {
        try await assertMonitoringFailure(
            target: "integration://oversized-message",
            expectedDetail: "oversized message"
        )
    }

    @Test("Rejects an oversized unterminated IPC message")
    func rejectsOversizedUnterminatedMessage() async throws {
        try await assertMonitoringFailure(
            target: "integration://oversized-unterminated",
            expectedDetail: "oversized unterminated message"
        )
    }

    @Test("Cancellation terminates the child and removes IPC resources")
    func cancellationCleansUp() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var didBecomeReady = false
        var receivedFailure: MPVLaunchFailure?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://wait"],
            environment: fixture.environment,
            onReady: { _ in didBecomeReady = true },
            onFailure: { receivedFailure = $0 }
        )

        try session.start()
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }
        let didStart = await TestSupport.waitUntil {
            session.isProcessRunning
                && FileManager.default.fileExists(
                    atPath: fixture.argumentRecordURL.path
                )
        }
        #expect(didStart)

        session.cancel()
        let didStop = await TestSupport.waitUntil {
            !session.isProcessRunning
        }

        #expect(didStop)
        #expect(!didBecomeReady)
        #expect(receivedFailure == nil)
    }

    @Test("Surfaces either startup stream when the child exits before IPC connects",
          arguments: ["stderr-crash", "stdout-crash"])
    func startupFailureIncludesStandardErrorTail(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var receivedFailure: MPVLaunchFailure?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://" + scenario],
            environment: fixture.environment,
            onReady: { _ in},
            onFailure: { receivedFailure = $0 }
        )

        try session.start()
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }
        let didFail = await TestSupport.waitUntil {
            receivedFailure != nil
        }

        #expect(didFail)
        let failure = try #require(receivedFailure)
        #expect(failure.title == "Couldn’t complete the launch")
        #expect(failure.message.contains("(status 9)"))
        #expect(failure.details?.contains("unknown") == true)
        #expect(failure.details?.contains("mpv startup output:") == true)
        #expect(failure.details?.contains("mpv diagnostics:") != true)
        #expect(!session.isProcessRunning)
    }

    @Test("A connected failure without log events keeps mpv's startup output")
    func connectedFailureKeepsStartupOutput() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var failure: MPVLaunchFailure?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://failure-output-only"],
            environment: fixture.environment,
            onReady: { _ in Issue.record("Unexpected readiness") }, onFailure: { failure = $0 }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil { failure != nil })
        #expect(failure?.details?.contains("mpv startup output:\nFailed to recognize file format.") == true)
    }

    @Test("Failure messages redact URL credentials and query values")
    func failureMessageRedactsURLSecrets() async throws {
        var failure: MPVLaunchFailure?
        let session = try MPVLaunchSession(
            executableURL: URL(fileURLWithPath: "/usr/bin/false"),
            targets: ["https://user:secret@example.com/watch/video?token=private#fragment"],
            environment: [:], onReady: { _ in Issue.record("Unexpected readiness") }, onFailure: { failure = $0 }
        )
        try session.start()
        defer { session.cancel() }
        #expect(await TestSupport.waitUntil { failure != nil })
        #expect(failure?.message == "mpv stopped while opening “example.com/watch/video” (status 1).")
    }

    @Test("Bounds the startup output tail and keeps its final lines")
    func startupFailureTailIsBounded() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var receivedFailure: MPVLaunchFailure?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://stderr-flood"],
            environment: fixture.environment,
            onReady: { _ in},
            onFailure: { receivedFailure = $0 }
        )

        try session.start()
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }
        let didFail = await TestSupport.waitUntil {
            receivedFailure != nil
        }

        #expect(didFail)
        let failure = try #require(receivedFailure)
        let details = try #require(failure.details)
        #expect(details.contains("fixture final stderr line"))
        #expect(!details.contains("fixture head marker"))
        #expect(
            details.utf8.count
                < MPVStartupOutputCapture.tailByteLimit + 512
        )
        #expect(!session.isProcessRunning)
    }

    @Test("The process manager remembers only after observed acceptance", arguments: ["primary", "recovery", "secondary"])
    func managerStoresAcceptedBatch(storage: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let primary = fixture.directoryURL.appendingPathComponent("ManagerPlayers")
        let secondary = fixture.directoryURL.appendingPathComponent("RecoveryPlayers")
        if storage == "recovery" {
            let damaged = try MPVPlayerBundle.executable(for: fixture.rawExecutableURL, root: primary)
            try FileManager.default.removeItem(at: damaged)
        } else if storage == "secondary" {
            try Data("blocked".utf8).write(to: primary)
        }
        let target = try validatedTarget("integration://title")
        var didBecomeReady = false
        var receivedFailure: MPVLaunchFailure?

        let launchedSession = MPVProcessManager.launch(
            validatedTargets: [target],
            executableURL: fixture.rawExecutableURL,
            playerBundleRoots: [primary, secondary],
            persistenceOverride: fixture.persistence,
            onReady: { didBecomeReady = true },
            onFailure: { receivedFailure = $0 }
        )
        let session = try #require(launchedSession)
        let expectedPlayer = try MPVPlayerBundle.executable(for: fixture.rawExecutableURL,
            roots: [primary, secondary])
        #expect(session.executableURL == expectedPlayer)
        #expect(expectedPlayer != fixture.rawExecutableURL)
        if storage == "recovery" { #expect(expectedPlayer.path.contains("-recovery-1/")) }
        if storage == "secondary" { #expect(expectedPlayer.path.hasPrefix(secondary.path + "/")) }
        if storage != "secondary" { #expect(!FileManager.default.fileExists(atPath: secondary.path)) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: expectedPlayer.path)
            == fixture.rawExecutableURL.path)
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }
        #expect(fixture.persistence.recentLaunches.isEmpty)

        let becameReady = await TestSupport.waitUntil {
            didBecomeReady
        }

        #expect(becameReady)
        #expect(receivedFailure == nil)
        #expect(
            fixture.persistence.recentLaunches.first?.targets
                == ["integration://title"]
        )
        #expect(fixture.persistence.recentLaunches.first?.displayTitle == "A Distinct Movie Title")

    }

    @Test("A failed launch preserves the prior remembered batch")
    func managerDoesNotStoreFailure() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.persistence.store(["integration://previous"])
        let target = try validatedTarget("integration://failure")
        var receivedFailure: MPVLaunchFailure?

        let launchedSession = MPVProcessManager.launch(
            validatedTargets: [target],
            executableURL: fixture.rawExecutableURL,
            playerBundleRoots: [fixture.directoryURL.appendingPathComponent("ManagerPlayers")],
            persistenceOverride: fixture.persistence,
            onReady: {},
            onFailure: { receivedFailure = $0 }
        )
        let session = try #require(launchedSession)
        let expectedPlayer = try MPVPlayerBundle.executable(for: fixture.rawExecutableURL,
            root: fixture.directoryURL.appendingPathComponent("ManagerPlayers"))
        #expect(session.executableURL == expectedPlayer)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: expectedPlayer.path)
            == fixture.rawExecutableURL.path)
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }
        let didFail = await TestSupport.waitUntil {
            receivedFailure != nil
        }

        #expect(didFail)
        #expect(
            fixture.persistence.recentLaunches.first?.targets
                == ["integration://previous"]
        )
    }

    @Test("An oversized message after a load hands off and leaves mpv running",
          arguments: ["oversized-after-load", "oversized-unterminated-after-load"])
    func oversizedMessageAfterLoad(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var readyCount = 0
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://" + scenario],
            environment: fixture.environment,
            onReady: { _ in readyCount += 1 },
            onFailure: { Issue.record("Unexpected failure: \($0.title)") }
        )
        try session.start()
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }

        #expect(await TestSupport.waitUntil { readyCount == 1 })
        // The handoff drain lets mpv finish the write it was blocked in.
        #expect(await TestSupport.waitUntil {
            FileManager.default.fileExists(atPath: fixture.argumentRecordURL.path + ".write-finished")
        })
        #expect(await TestSupport.waitUntil { !MPVLaunchSession.hasPendingHandoffs })
        #expect(session.isProcessRunning)
    }

    @Test("Terminal failure cannot be reversed by a late load or readiness fallback")
    func terminalFailureWins() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var readyCount = 0
        var failures: [MPVLaunchFailure] = []
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://terminal-late-load"],
            environment: fixture.environment,
            onReady: { _ in readyCount += 1 },
            onFailure: { failures.append($0) }
        )
        try session.start()
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }
        let finished = await TestSupport.waitUntil { !failures.isEmpty }
        #expect(finished)
        #expect(readyCount == 0)
        #expect(failures.count == 1)
        #expect(!session.isProcessRunning)
        #expect(failures.first?.details?.contains("returned to idle") == true)
    }

    @Test("Captured stderr remains bounded and safe after handoff")
    func outputAfterHandoff() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var ready = false
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://stderr-after-handoff"],
            environment: fixture.environment,
            onReady: { _ in ready = true },
            onFailure: { _ in Issue.record("Unexpected failure") }
        )
        try session.start()
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }

        let resultURL = URL(fileURLWithPath: fixture.argumentRecordURL.path + ".stderr-result")
        let finished = await TestSupport.waitUntil {
            ready && FileManager.default.fileExists(atPath: resultURL.path)
        }
        #expect(finished)
        let result = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: resultURL)) as? [String: Int])
        #expect(result["isSocket"] == 1)
        #expect(result["error"] == Int(EPIPE))
        #expect(result["stdoutError"] == Int(EPIPE))
        #expect(session.isProcessRunning)
    }

    @Test("Titles are opportunistic, sanitized, and tied to an accepted item",
          arguments: ["title", "unsafe-title", "title-next-file"])
    func acceptedTitles(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var ready = false
        var title: String?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://" + scenario],
            environment: fixture.environment,
            onReady: { title = MPVRecentTitle.resolved($0); ready = true },
            onFailure: { _ in Issue.record("Unexpected failure") }
        )
        try session.start()
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }

        let finished = await TestSupport.waitUntil { ready }
        #expect(finished)
        switch scenario {
        case "title": #expect(title == "A Distinct Movie Title")
        case "title-next-file": #expect(title == "Accepted Movie")
        default: #expect(title == nil)
        }
    }

    @Test("Title sources follow the first accepted item without delaying handoff",
          arguments: ["episode-filename", "episode-late", "episode-next-file", "episode-immediate-exit", "episode-failed-first", "episode-metadata", "episode-unload"])
    func acceptedTitleSources(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var ready = false
        var sources = MPVRecentTitle.Sources()
        var progress: [MPVLaunchSession.Progress] = []
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://" + scenario], environment: fixture.environment,
            onProgress: { progress.append($0) },
            onReady: { sources = $0; ready = true },
            onFailure: { _ in Issue.record("Unexpected failure") }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil { ready })
        if scenario == "episode-next-file" {
            #expect(progress == [.connected, .fileStarted, .fileLoaded])
        }
        if scenario == "episode-failed-first" {
            #expect(MPVRecentTitle.resolved(sources) == "S01E30")
            #expect(sources.filename == nil && sources.showName == nil)
        } else if scenario == "episode-metadata" {
            #expect(MPVRecentTitle.resolved(sources) == "Example Show - S01E30 - Episode Name")
        } else {
            #expect(MPVRecentTitle.resolved(sources) == "Example Show - S01E30")
        }
    }

    @Test("An existing window waits for metadata reported just after load")
    func existingWindowKeepsLateMetadata() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var sources: MPVRecentTitle.Sources?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://episode-late"],
            environment: fixture.environment, windowIsVisible: { _ in true },
            metadataSettleNanoseconds: 500_000_000,
            onReady: { sources = $0 }, onFailure: { _ in Issue.record("Unexpected failure") }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil { sources != nil })
        #expect(sources.flatMap { MPVRecentTitle.resolved($0) } == "Example Show - S01E30")
    }

    @Test("Handoff waits briefly for a pending identity record to settle",
          arguments: ["identity-resolves", "identity-pending", "identity-settled", "identity-next-file"])
    func pendingIdentityWait(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let clock = ContinuousClock()
        var loadedAt: ContinuousClock.Instant?
        var readyAt: ContinuousClock.Instant?
        var sources = MPVRecentTitle.Sources()
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://" + scenario], environment: fixture.environment,
            onProgress: { if $0 == .fileLoaded { loadedAt = clock.now } },
            onReady: { sources = $0; readyAt = clock.now },
            onFailure: { _ in Issue.record("Unexpected failure") }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil(timeoutNanoseconds: 4_000_000_000) { readyAt != nil })
        let loaded = try #require(loadedAt)
        let elapsed = try #require(readyAt) - loaded
        // The fixture sends its update 1 s after loading, inside the wait that
        // starts at the 750 ms no-window fallback and lasts at most 1 s.
        switch scenario {
        case "identity-resolves":
            #expect(sources.fullTitle == "Example Show - S01E02 - Who Are You?")
            #expect(elapsed >= .milliseconds(950) && elapsed < .milliseconds(1700))
        case "identity-pending":
            #expect(sources.fullTitle == "Example Show - S01E02 - Provisional Name")
            #expect(elapsed >= .milliseconds(1700))
        case "identity-next-file":
            // The next item's record cannot replace the accepted item's names.
            #expect(sources.fullTitle == "Example Show - S01E02 - Provisional Name")
            #expect(elapsed >= .milliseconds(950) && elapsed < .milliseconds(1700))
        default:
            #expect(sources.fullTitle == "Example Show - S01E02 - Provisional Name")
            #expect(elapsed < .milliseconds(950))
        }
        #expect(sources.shortTitle == "Example Show - S01E02")
        #expect(session.isProcessRunning)
    }

    @Test("Launches without an identity record do not wait")
    func noIdentityWait() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let clock = ContinuousClock()
        var loadedAt: ContinuousClock.Instant?
        var readyAt: ContinuousClock.Instant?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://title"], environment: fixture.environment,
            onProgress: { if $0 == .fileLoaded { loadedAt = clock.now } },
            onReady: { _ in readyAt = clock.now },
            onFailure: { _ in Issue.record("Unexpected failure") }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil { readyAt != nil })
        let elapsed = try #require(readyAt) - (try #require(loadedAt))
        #expect(elapsed < .milliseconds(950))
    }

    @Test("Canceling during the identity wait terminates mpv and stores nothing")
    func cancelDuringIdentityWait() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var loaded = false
        var ready = false
        var failure: MPVLaunchFailure?
        let session = try #require(MPVProcessManager.launch(
            validatedTargets: [try validatedTarget("integration://identity-cancel")],
            executableURL: fixture.rawExecutableURL,
            playerBundleRoots: [fixture.directoryURL.appendingPathComponent("Players")],
            persistenceOverride: fixture.persistence,
            onProgress: { if $0 == .fileLoaded { loaded = true } },
            onReady: { ready = true }, onFailure: { failure = $0 }
        ))
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil { loaded })
        // Past the 750 ms fallback, inside the 1 s wait.
        try await Task.sleep(nanoseconds: 1_100_000_000)
        #expect(!ready)
        session.cancel()
        #expect(await TestSupport.waitUntil { !session.isProcessRunning })
        try await Task.sleep(nanoseconds: 1_000_000_000)
        #expect(!ready && failure == nil)
        #expect(fixture.persistence.recentLaunches.isEmpty)
    }

    @Test("A resolved shortcut batch launches and persists without rereading after approval")
    func launchesResolvedShortcutBatch() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let shortcut = fixture.directoryURL.appendingPathComponent("video.webloc")
        // FakeMPV reads this reserved address as its success scenario.
        try TestSupport.writeWebloc(urlString: "https://fake-mpv.invalid/success", to: shortcut)
        let missing = fixture.directoryURL.appendingPathComponent("missing.mp4")
        let accepted = ["https://fake-mpv.invalid/success", "test:second"]
        var handoff = false
        var launchCount = 0
        var launchedSession: MPVLaunchSession?
        let model = LauncherViewModel(dependencies: historyDependencies(
            fixture: fixture,
            onLaunch: { launchedSession = $0; launchCount += 1 },
            onHandoff: { handoff = true }
        ))
        model.launch([shortcut.path, missing.path, accepted[1]])
        #expect(await TestSupport.waitUntil { model.isShowingPartialValidationAlert })
        #expect(launchedSession == nil && launchCount == 0)
        // Replacing the shortcut after validation must not replace the resolved
        // accepted target or trigger another read when the user approves.
        try TestSupport.writeWebloc(urlString: "https://fake-mpv.invalid/failure", to: shortcut)
        model.openRemainingItems()
        let session = try #require(launchedSession)
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(launchCount == 1)
        #expect(Array(session.launchArguments.dropFirst()) == ["--"] + accepted)
        #expect(fixture.persistence.recentLaunches.isEmpty)
        #expect(await TestSupport.waitUntil { handoff })
        #expect(fixture.persistence.recentLaunches.map(\.targets) == [accepted])
    }

    @Test("History reopening promotes only after success and preserves stored title evidence",
          arguments: ["success", "episode-filename", "episode-failed-first", "failure", "wait"])
    func reopensHistory(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let targets = ["integration://" + scenario, "test:second"]
        fixture.persistence.store(targets, titleSources: .init(metadataTitle: "Pilot", showName: "Example Show", season: "1", episode: "30"))
        fixture.persistence.store(["test:newest"], titleSources: .init(mediaTitle: "Newest"))
        let previous = fixture.persistence.recentLaunches
        var ready = false
        var launchedSession: MPVLaunchSession?
        let dependencies = historyDependencies(
            fixture: fixture, onLaunch: { launchedSession = $0 }, onHandoff: { ready = true }
        )
        let model = LauncherViewModel(dependencies: dependencies)
        model.reopenRecentLaunch(previous[1])
        #expect(await TestSupport.waitUntil { launchedSession != nil })
        let session = try #require(launchedSession)
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(fixture.persistence.recentLaunches == previous)
        if scenario == "wait" {
            model.cancelLaunch()
            #expect(await TestSupport.waitUntil { !session.isProcessRunning })
            #expect(!ready)
            #expect(fixture.persistence.recentLaunches == previous)
        } else if scenario == "failure" {
            #expect(await TestSupport.waitUntil {
                if case .failure = model.launchState { return true }
                return false
            })
            #expect(!ready)
            #expect(fixture.persistence.recentLaunches == previous)
        } else {
            #expect(await TestSupport.waitUntil { ready })
            let history = fixture.persistence.recentLaunches
            #expect(history.map(\.targets) == [targets, ["test:newest"]])
            #expect(history[1] == previous[0])
            #expect(history[0] == previous[1])
            #expect(history[0].displayTitle == "Example Show - S01E30 - Pilot")
        }
    }

    @Test("Reopen Most Recent preserves the newest batch without duplicates across repeated launches")
    func reopensMostRecentHistory() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.persistence.store(["test:older"])
        fixture.persistence.store(["integration://episode-failed-first", "test:second"],
            titleSources: .init(showName: "Example Show", season: "1", episode: "30"))
        let previous = fixture.persistence.recentLaunches
        var handoffCount = 0
        var sessions: [MPVLaunchSession] = []
        var identities: [MPVChildIdentity] = []
        let model = LauncherViewModel(dependencies: historyDependencies(
            fixture: fixture,
            onLaunch: { session in
                if let session {
                    sessions.append(session)
                    if let identity = MPVChildIdentity.capture(pid: session.processIdentifier) {
                        identities.append(identity)
                    }
                }
            },
            onHandoff: { handoffCount += 1 }
        ))
        defer {
            identities.forEach(cleanupChild)
            sessions.forEach { $0.cancel() }
        }
        for attempt in 1...2 {
            model.reopenMostRecentLaunch()
            #expect(await TestSupport.waitUntil { handoffCount == attempt })
            #expect(sessions.count == attempt)
            #expect(sessions.last?.launchArguments.suffix(2) == previous[0].targets[...])
            #expect(fixture.persistence.recentLaunches == previous)
        }
    }

    @Test("A reopened mixed batch stores only its accepted remainder and respects the history limit",
          arguments: ["new", "existing", "full-recent", "full-oldest"])
    func reopensValidRemainder(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let remainder = ["integration://episode-filename", "test:second"]
        let targets = [remainder[0], fixture.directoryURL.appendingPathComponent("missing.mkv").path, remainder[1]]
        let originalSources = MPVRecentTitle.Sources(mediaTitle: "Original batch title")
        if scenario == "full-recent" {
            for index in 0..<24 { fixture.persistence.store(["test:other-\(index)"]) }
        }
        fixture.persistence.store(targets, titleSources: originalSources)
        if scenario == "full-oldest" {
            for index in 0..<24 { fixture.persistence.store(["test:other-\(index)"]) }
        }
        if scenario == "existing" {
            fixture.persistence.store(remainder, titleSources: .init(mediaTitle: "Stored remainder title"))
        }
        let previous = fixture.persistence.recentLaunches
        let original = try #require(previous.first { $0.targets == targets })
        var ready = false
        var launchedSession: MPVLaunchSession?
        let model = LauncherViewModel(dependencies: historyDependencies(
            fixture: fixture, onLaunch: { launchedSession = $0 }, onHandoff: { ready = true }
        ))
        model.reopenRecentLaunch(original)
        #expect(await TestSupport.waitUntil { !model.isValidating })
        #expect(model.isShowingPartialValidationAlert)
        #expect(launchedSession == nil)
        #expect(fixture.persistence.recentLaunches == previous)
        model.openRemainingItems()
        let session = try #require(launchedSession)
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(Array(session.launchArguments.suffix(2)) == remainder)
        #expect(fixture.persistence.recentLaunches == previous)
        #expect(await TestSupport.waitUntil { ready })
        let history = fixture.persistence.recentLaunches
        let expectedTargets = Array(([remainder] + previous.map(\.targets).filter { $0 != remainder }).prefix(25))
        #expect(history.map(\.targets) == expectedTargets)
        #expect(history.first?.displayTitle == (scenario == "existing"
            ? "Stored remainder title" : "Example Show - S01E30"))
        if scenario == "full-oldest" {
            #expect(!history.contains { $0.targets == targets })
        } else {
            #expect(history.first { $0.targets == targets } == original)
        }
    }

    private func historyDependencies(
        fixture: Fixture,
        onLaunch: @escaping @MainActor (MPVLaunchSession?) -> Void,
        onHandoff: @escaping @MainActor () -> Void
    ) -> LauncherViewModel.Dependencies {
        LauncherViewModel.Dependencies(
            validatedTarget: MPVProcessManager.validatedTarget,
            launch: { targets, historyMode, onProgress, onReady, onFailure in
                let session = MPVProcessManager.launch(
                    validatedTargets: targets, historyMode: historyMode,
                    executableURL: fixture.rawExecutableURL,
                    playerBundleRoots: [fixture.directoryURL.appendingPathComponent("Players")],
                    persistenceOverride: fixture.persistence, onProgress: onProgress,
                    onReady: onReady, onFailure: onFailure
                )
                onLaunch(session)
                return session
            },
            recentLaunches: { fixture.persistence.recentLaunches },
            removeRecentLaunch: { fixture.persistence.remove($0) },
            clearRecentLaunches: { fixture.persistence.clear() },
            terminateApplication: onHandoff,
            activateApplication: {}
        )
    }

    @Test("Optional observer errors and large unrelated metadata cannot fail a loaded target",
          arguments: ["optional-observer-errors", "large-unrelated-metadata"])
    func optionalDisplayEvidence(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var ready = false
        var failure: MPVLaunchFailure?
        var sources = MPVRecentTitle.Sources()
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://" + scenario],
            environment: fixture.environment,
            onReady: { sources = $0; ready = true }, onFailure: { failure = $0 }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil { ready || failure != nil })
        #expect(ready && failure == nil)
        #expect(session.isProcessRunning)
        if scenario == "large-unrelated-metadata" {
            #expect(MPVRecentTitle.resolved(sources) == "Example Show - S01E30")
        }
    }

    @Test("Immediate exit drains buffered events", arguments: ["immediate-success", "immediate-failure"])
    func immediateExit(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var ready = false
        var failure: MPVLaunchFailure?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://" + scenario],
            environment: fixture.environment,
            onReady: { _ in ready = true }, onFailure: { failure = $0 }
        )
        try session.start()
        let token = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(token); session.cancel() }
        #expect(await TestSupport.waitUntil { ready || failure != nil })
        if scenario == "immediate-success" {
            #expect(ready && failure == nil)
        } else {
            #expect(!ready)
            #expect(failure?.details?.contains("final diagnostic") == true)
        }
    }

    @Test("Cancellation kills a child that permanently ignores SIGTERM", arguments: [false, true])
    func stubbornCancellation(_ appTermination: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://stubborn"],
            environment: fixture.environment,
            onReady: { _ in Issue.record("Unexpected success") },
            onFailure: { _ in Issue.record("Unexpected failure callback") }
        )
        try session.start()
        let token = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(token); session.cancel() }
        #expect(await TestSupport.waitUntil {
            FileManager.default.fileExists(atPath: fixture.argumentRecordURL.path + ".ready")
        })
        if appTermination { session.cancelForApplicationTermination() } else { session.cancel() }
        #expect(await TestSupport.waitUntil { !session.isProcessRunning })
    }

    @Test("A closed connection fails within a deadline without timing out connected media",
          arguments: ["disconnect", "disconnect-loaded", "slow-load"])
    func monitoringRecovery(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var ready = false
        var failure: MPVLaunchFailure?
        var progress: [MPVLaunchSession.Progress] = []
        var environment = fixture.environment
        environment["FAKE_MPV_SLOW_LOAD_SECONDS"] = "0.8"
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://" + scenario],
            environment: environment, connectionDeadlineNanoseconds: 500_000_000,
            onProgress: { progress.append($0) },
            onReady: { _ in ready = true }, onFailure: { failure = $0 }
        )
        try session.start()
        let token = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(token); session.cancel() }
        #expect(await TestSupport.waitUntil { ready || failure != nil })
        if scenario == "disconnect" {
            #expect(!ready)
            #expect(failure?.details?.contains("connection closed before any item loaded") == true)
            #expect(!session.isProcessRunning)
            #expect(progress == [.connected])
        } else {
            #expect(ready && failure == nil)
            #expect(progress == [.connected, .fileLoaded])
        }
    }

    @Test("Wrapper exec does not invalidate cancellation", arguments: ["cancel", "grace", "shutdown", "pending-shutdown"])
    func wrapperExecCancellation(_ action: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let replacement = fixture.directoryURL.appendingPathComponent("ReplacementMPV")
        try FileManager.default.copyItem(at: fixture.executableURL, to: replacement)
        var environment = fixture.environment
        environment["FAKE_MPV_EXEC_PATH"] = replacement.path
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://stubborn"],
            environment: environment, onReady: { _ in Issue.record("Unexpected ready") },
            onFailure: { _ in Issue.record("Unexpected failure callback") }
        )
        try session.start()
        let cleanupIdentity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupIdentity); session.cancel() }
        #expect(await TestSupport.waitUntil {
            FileManager.default.fileExists(atPath: fixture.argumentRecordURL.path + ".before-exec")
        })
        if action == "grace" || action == "pending-shutdown" { session.cancel() }
        let initialVersion = MPVLaunchSession.auditToken(for: session.processIdentifier)?.val.7
        try Data().write(to: URL(fileURLWithPath: fixture.argumentRecordURL.path + ".exec"))
        // Canceled sessions no longer connect IPC, so use the changed image token.
        let didExec = await TestSupport.waitUntil {
            FileManager.default.fileExists(atPath: fixture.argumentRecordURL.path + ".after-exec")
        }
        try #require(didExec)
        let newToken = try #require(MPVLaunchSession.auditToken(for: session.processIdentifier))
        #expect(newToken.val.7 != initialVersion)
        #expect(session.isProcessRunning)
        switch action {
        case "cancel": session.cancel()
        case "shutdown": session.cancelForApplicationTermination()
        case "pending-shutdown": MPVLaunchSession.terminatePendingChildren()
        default: break
        }
        let stopped = await TestSupport.waitUntil { !session.isProcessRunning }
        #expect(stopped)
    }

    @Test("Terminal failure stops the executable reached through a wrapper")
    func wrapperExecFailure() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let replacement = fixture.directoryURL.appendingPathComponent("ReplacementMPV")
        try FileManager.default.copyItem(at: fixture.executableURL, to: replacement)
        var environment = fixture.environment
        environment["FAKE_MPV_EXEC_PATH"] = replacement.path
        var failure: MPVLaunchFailure?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://terminal-late-load"],
            environment: environment, onReady: { _ in Issue.record("Unexpected ready") },
            onFailure: { failure = $0 }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil {
            FileManager.default.fileExists(atPath: fixture.argumentRecordURL.path + ".before-exec")
        })
        try Data().write(to: URL(fileURLWithPath: fixture.argumentRecordURL.path + ".exec"))
        #expect(await TestSupport.waitUntil { failure != nil })
        #expect(failure?.details?.contains("returned to idle") == true)
        #expect(!session.isProcessRunning)
    }

    @Test("A mismatched process birth time refuses signaling")
    func rejectsMismatchedIdentity() throws {
        let identity = try #require(MPVChildIdentity.capture(pid: getpid()))
        let stale = MPVChildIdentity(pid: identity.pid, birthTime: identity.birthTime + 1)
        // SIGCONT is harmless even if the guard regresses.
        #expect(stale.send(SIGCONT) == .exitedOrReplaced)
    }

    @Test("Unavailable or denied safe signaling reports a bounded terminal failure", arguments: ["unavailable", "denied", "missing-identity"])
    func unavailableSafeSignaling(_ mode: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var failures: [MPVLaunchFailure] = []
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL, targets: ["integration://terminal-late-load"],
            environment: fixture.environment,
            captureIdentity: { mode == "missing-identity" ? nil : MPVChildIdentity.capture(pid: $0) },
            signalChild: { _, _ in
                #expect(mode != "missing-identity")
                return mode == "denied" ? .failed(EPERM) : .unavailable
            },
            onReady: { _ in Issue.record("Unexpected ready") },
            onFailure: { failures.append($0) }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        #expect(await TestSupport.waitUntil { !failures.isEmpty })
        #expect(failures.count == 1)
        #expect(failures.first?.title == "mpv couldn’t be stopped")
        #expect(session.isProcessRunning)
    }

    @Test("Missing identity still permits graceful exit and silent cancellation", arguments: [false, true])
    func missingIdentityGracefulStop(_ cancel: Bool) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var failures: [MPVLaunchFailure] = []
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: [cancel ? "integration://wait" : "integration://failure"],
            environment: fixture.environment,
            captureIdentity: { _ in nil },
            signalChild: { _, _ in Issue.record("Signaled without original identity"); return .unavailable },
            onReady: { _ in Issue.record("Unexpected ready") },
            onFailure: { failures.append($0) }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(identity); session.cancel() }
        if cancel {
            #expect(await TestSupport.waitUntil { FileManager.default.fileExists(atPath: fixture.argumentRecordURL.path) })
            session.cancel()
        }
        #expect(await TestSupport.waitUntil { !session.isProcessRunning })
        if !cancel { #expect(await TestSupport.waitUntil { !failures.isEmpty }) }
        #expect(failures.count == (cancel ? 0 : 1))
        #expect(failures.first?.title != "mpv couldn’t be stopped")
    }

    private func cleanupChild(_ identity: MPVChildIdentity?) {
        guard let identity else { return }
        let result = identity.send(SIGKILL)
        #expect(result == .sent || result == .exitedOrReplaced)
    }

    private func assertMonitoringFailure(
        target: String,
        expectedDetail: String
    ) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var didBecomeReady = false
        var receivedFailure: MPVLaunchFailure?
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: [target],
            environment: fixture.environment,
            onReady: { _ in didBecomeReady = true },
            onFailure: { receivedFailure = $0 }
        )

        try session.start()
        let cleanupToken = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer { cleanupChild(cleanupToken); session.cancel() }
        let didFail = await TestSupport.waitUntil {
            receivedFailure != nil
        }

        #expect(didFail)
        #expect(!didBecomeReady)
        #expect(receivedFailure?.title == "Couldn’t complete the launch")
        #expect(receivedFailure?.message == "mpv Launcher couldn’t complete the launch for “\(RecentLaunchPresentation.targetLabel(target))”.")
        #expect(receivedFailure?.details?.contains(expectedDetail) == true)
        #expect(!session.isProcessRunning)
    }

    private func validatedTarget(
        _ value: String
    ) throws -> MPVProcessManager.ValidatedTarget {
        guard case .success(let target) =
                MPVProcessManager.validatedTarget(value) else {
            Issue.record("Expected a valid integration target")
            throw IntegrationFixtureError.invalidTarget
        }
        return target
    }

    @MainActor
    private struct Fixture {
        let directoryURL: URL
        let argumentRecordURL: URL
        let executableURL: URL
        let rawExecutableURL: URL
        let defaultsSuiteName: String
        let defaults: UserDefaults
        let persistence: MPVLaunchPersistence

        init() throws {
            directoryURL = try TestSupport.temporaryDirectory()
            argumentRecordURL = directoryURL.appendingPathComponent(
                "arguments.json"
            )
            rawExecutableURL = try #require(Self.findFakeMPV())
            executableURL = try MPVPlayerBundle.executable(
                for: rawExecutableURL,
                root: directoryURL.appendingPathComponent("Players")
            )
            defaultsSuiteName = "MPVLauncherIntegration.\(UUID().uuidString)"
            defaults = try #require(
                UserDefaults(suiteName: defaultsSuiteName)
            )
            defaults.removePersistentDomain(forName: defaultsSuiteName)
            persistence = MPVLaunchPersistence(defaults: defaults)
        }

        var environment: [String: String] {
            var environment = ProcessInfo.processInfo.environment
            environment["FAKE_MPV_ARGUMENT_RECORD"] = argumentRecordURL.path
            return environment
        }

        func recordedArguments() throws -> [String] {
            let data = try Data(contentsOf: argumentRecordURL)
            return try #require(
                JSONSerialization.jsonObject(with: data) as? [String]
            )
        }

        func cleanup() {
            defaults.removePersistentDomain(forName: defaultsSuiteName)
            TestSupport.removeTemporaryItem(directoryURL)
        }

        private static func findFakeMPV() -> URL? {
            let directories = [
                URL(fileURLWithPath: CommandLine.arguments[0])
                    .deletingLastPathComponent(),
                Bundle(for: TestBundleMarker.self).bundleURL.deletingLastPathComponent()
            ]

            for directory in directories {
                var current = directory
                for _ in 0..<8 {
                    let candidate = current.appendingPathComponent("FakeMPV")
                    if FileManager.default.isExecutableFile(
                        atPath: candidate.path
                    ) {
                        return candidate
                    }
                    current.deleteLastPathComponent()
                }
            }
            return nil
        }
    }
}

private enum IntegrationFixtureError: Error {
    case invalidTarget
}

private final class TestBundleMarker: NSObject {}
