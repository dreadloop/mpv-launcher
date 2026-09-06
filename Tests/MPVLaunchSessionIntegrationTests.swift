import Darwin
import Foundation
import Testing
@testable import MPVLauncher

@Suite("MPV launch session integration", .serialized)
@MainActor
struct MPVLaunchSessionIntegrationTests {
    @Test("Uses a private socket, preserves arguments, and completes on load")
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
        try assertPrivateDirectory(at: session.ipcDirectoryPath)
        #expect(!FileManager.default.fileExists(
            atPath: session.ipcDirectoryPath + "/stderr.log"
        ))
        #expect(Array(session.launchArguments.dropFirst()) == ["--"] + targets)

        try session.start()
        let processID = session.processIdentifier
        let becameReady = await TestSupport.waitUntil {
            didBecomeReady
        }

        #expect(becameReady)
        #expect(receivedFailure == nil)
        #expect(session.isProcessRunning)
        #expect(!FileManager.default.fileExists(
            atPath: session.ipcDirectoryPath
        ))

        let recorded = try fixture.recordedArguments()
        #expect(Array(recorded.dropFirst()) == ["--"] + targets)
        Darwin.kill(processID, SIGTERM)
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
        let didFail = await TestSupport.waitUntil {
            receivedFailure != nil
        }

        #expect(didFail)
        #expect(!didBecomeReady)
        #expect(receivedFailure?.title == "MPV Couldn’t Open This Target")
        #expect(receivedFailure?.details?.contains("fixture load failed") == true)
        #expect(receivedFailure?.details?.contains("fixture diagnostic") == true)
        #expect(!session.isProcessRunning)
        #expect(!FileManager.default.fileExists(
            atPath: session.ipcDirectoryPath
        ))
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
        #expect(!FileManager.default.fileExists(
            atPath: session.ipcDirectoryPath
        ))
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
        let didFail = await TestSupport.waitUntil {
            receivedFailure != nil
        }

        #expect(didFail)
        let failure = try #require(receivedFailure)
        #expect(failure.title == "MPV Couldn’t Open This Target")
        #expect(failure.message.contains("exited with status 9"))
        #expect(failure.details?.contains("unknown") == true)
        #expect(failure.details?.contains("MPV startup output:") == true)
        #expect(failure.details?.contains("MPV diagnostics:") != true)
        #expect(!session.isProcessRunning)
        #expect(!FileManager.default.fileExists(
            atPath: session.ipcDirectoryPath
        ))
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
        #expect(!FileManager.default.fileExists(
            atPath: session.ipcDirectoryPath
        ))
    }

    @Test("The process manager remembers only after observed acceptance")
    func managerStoresAcceptedBatch() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let target = try validatedTarget("integration://title")
        var didBecomeReady = false
        var receivedFailure: MPVLaunchFailure?

        let launchedSession = MPVProcessManager.launch(
            validatedTargets: [target],
            executableURL: fixture.executableURL,
            persistenceOverride: fixture.persistence,
            onReady: { didBecomeReady = true },
            onFailure: { receivedFailure = $0 }
        )
        let session = try #require(launchedSession)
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
        #expect(fixture.persistence.recentLaunches.first?.title == "A Distinct Movie Title")
        Darwin.kill(session.processIdentifier, SIGTERM)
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
            executableURL: fixture.executableURL,
            persistenceOverride: fixture.persistence,
            onReady: {},
            onFailure: { receivedFailure = $0 }
        )
        _ = try #require(launchedSession)
        let didFail = await TestSupport.waitUntil {
            receivedFailure != nil
        }

        #expect(didFail)
        #expect(
            fixture.persistence.recentLaunches.first?.targets
                == ["integration://previous"]
        )
    }

    @Test("Terminal failure cannot be reversed by load or readiness fallback",
          arguments: ["terminal-late-load", "terminal-after-load"])
    func terminalFailureWins(_ scenario: String) async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        var readyCount = 0
        var failures: [MPVLaunchFailure] = []
        let session = try MPVLaunchSession(
            executableURL: fixture.executableURL,
            targets: ["integration://" + scenario],
            environment: fixture.environment,
            onReady: { _ in readyCount += 1 },
            onFailure: { failures.append($0) }
        )
        try session.start()
        let finished = await TestSupport.waitUntil { !failures.isEmpty }
        #expect(finished)
        #expect(readyCount == 0)
        #expect(failures.count == 1)
        #expect(!session.isProcessRunning)
        #expect(failures.first?.details?.contains(
            scenario == "terminal-late-load" ? "returned to idle" : "oversized"
        ) == true)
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
        defer { if session.isProcessRunning { Darwin.kill(session.processIdentifier, SIGTERM) } }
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
        #expect(!FileManager.default.fileExists(atPath: session.ipcDirectoryPath))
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
            onReady: { title = $0; ready = true },
            onFailure: { _ in Issue.record("Unexpected failure") }
        )
        try session.start()
        defer { if session.isProcessRunning { Darwin.kill(session.processIdentifier, SIGTERM) } }
        let finished = await TestSupport.waitUntil { ready }
        #expect(finished)
        switch scenario {
        case "title": #expect(title == "A Distinct Movie Title")
        case "title-next-file": #expect(title == "Accepted Movie")
        default: #expect(title == nil)
        }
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
        let didFail = await TestSupport.waitUntil {
            receivedFailure != nil
        }

        #expect(didFail)
        #expect(!didBecomeReady)
        #expect(receivedFailure?.details?.contains(expectedDetail) == true)
        #expect(!session.isProcessRunning)
        #expect(!FileManager.default.fileExists(
            atPath: session.ipcDirectoryPath
        ))
    }

    private func assertPrivateDirectory(at path: String) throws {
        var info = stat()
        #expect(Darwin.lstat(path, &info) == 0)
        #expect(info.st_uid == geteuid())
        #expect((info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR))
        #expect((info.st_mode & mode_t(0o077)) == 0)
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
        let defaultsSuiteName: String
        let defaults: UserDefaults
        let persistence: MPVLaunchPersistence

        init() throws {
            directoryURL = try TestSupport.temporaryDirectory()
            argumentRecordURL = directoryURL.appendingPathComponent(
                "arguments.json"
            )
            executableURL = try #require(Self.findFakeMPV())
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
            let sourceRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            let directCandidates = [
                sourceRoot.appendingPathComponent(
                    ".build/out/Products/Debug/FakeMPV"
                ),
                sourceRoot.appendingPathComponent(
                    ".build/debug/FakeMPV"
                )
            ]
            if let direct = directCandidates.first(where: {
                FileManager.default.isExecutableFile(atPath: $0.path)
            }) {
                return direct
            }

            let directories = [
                URL(fileURLWithPath: CommandLine.arguments[0])
                    .deletingLastPathComponent(),
                Bundle.main.bundleURL.deletingLastPathComponent()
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
