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
            onReady: { didBecomeReady = true },
            onFailure: { receivedFailure = $0 }
        )
        try assertPrivateDirectory(at: session.ipcDirectoryPath)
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
            onReady: { didBecomeReady = true },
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
            onReady: { didBecomeReady = true },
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

    @Test("The process manager remembers only after observed acceptance")
    func managerStoresAcceptedBatch() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let target = try validatedTarget("integration://success")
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
                == ["integration://success"]
        )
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
            onReady: { didBecomeReady = true },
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
