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
        #expect(receivedFailure?.title == "Nothing to open")
    }

    @Test("A batch above the process argument limit fails before launch")
    func rejectsOversizedBatch() throws {
        guard case .success(let target) = MPVProcessManager.validatedTarget("test:item") else {
            Issue.record("Expected a valid synthetic target")
            return
        }
        var receivedFailure: MPVLaunchFailure?
        let session = MPVProcessManager.launch(
            validatedTargets: Array(repeating: target, count: MPVProcessManager.maximumTargetCount + 1),
            executableURL: URL(fileURLWithPath: "/nonexistent/mpv"),
            onReady: { Issue.record("Unexpected readiness") },
            onFailure: { receivedFailure = $0 }
        )
        #expect(session == nil)
        #expect(receivedFailure?.title == "Too many items")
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
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let missingExecutable = directory.appendingPathComponent("broken-mpv")
        try Data("#!/nonexistent-mpvl-interpreter-\(UUID().uuidString)\n".utf8).write(to: missingExecutable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: missingExecutable.path)
        var receivedFailure: MPVLaunchFailure?
        var didBecomeReady = false

        let session = MPVProcessManager.launch(
            validatedTargets: [target],
            executableURL: missingExecutable,
            playerBundleRoots: [directory.appendingPathComponent("Players")],
            persistenceOverride: persistence,
            onReady: { didBecomeReady = true },
            onFailure: { receivedFailure = $0 }
        )

        #expect(session == nil)
        #expect(!didBecomeReady)
        #expect(receivedFailure?.title == "mpv couldn’t start")
        #expect(receivedFailure?.details?.isEmpty == false)
        #expect(persistence.recentLaunches.first?.targets == ["test:previous"])
    }

    @Test("Bundle preparation failures identify storage and preserve history", arguments: [false, true])
    func preparationFailure(accessDenied: Bool) throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let root = directory.appendingPathComponent("BlockedStorage")
        if accessDenied {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        } else {
            try Data("do not overwrite".utf8).write(to: root)
        }
        defer {
            if accessDenied { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        }
        let suite = "MPVPreparationFailure.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let persistence = MPVLaunchPersistence(defaults: defaults)
        persistence.store(["test:previous"])
        guard case .success(let target) = MPVProcessManager.validatedTarget("test:prepare") else {
            Issue.record("Invalid fixture target"); return
        }
        var failure: MPVLaunchFailure?
        var ready = false
        let session = MPVProcessManager.launch(validatedTargets: [target],
            executableURL: URL(fileURLWithPath: "/usr/bin/true"), playerBundleRoots: [root],
            persistenceOverride: persistence, onReady: { ready = true }, onFailure: { failure = $0 })
        #expect(session == nil)
        #expect(!ready)
        #expect(failure?.title == "Couldn’t prepare mpv")
        #expect(failure?.details?.contains(root.path) == true)
        #expect(persistence.recentLaunches.first?.targets == ["test:previous"])
        if accessDenied {
            #expect(failure?.details?.contains("Permission denied") == true)
            #expect(failure?.details?.contains("Check access permissions at the reported storage locations.") == true)
            #expect(failure?.details?.localizedCaseInsensitiveContains("cleanup") == false)
            #expect(failure?.details?.localizedCaseInsensitiveContains("repinning") == false)
        } else {
            #expect(try String(contentsOf: root, encoding: .utf8) == "do not overwrite")
        }
    }

    @Test("A real spawn failure cleans the session IPC directory")
    func spawnFailureCleansIPC() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let executable = directory.appendingPathComponent("broken")
        try Data("#!/nonexistent-mpvl-interpreter-\(UUID().uuidString)\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let bundled = try MPVPlayerBundle.executable(for: executable, root: directory.appendingPathComponent("Players"))
        let session = try MPVLaunchSession(executableURL: bundled, targets: ["test:spawn"], environment: [:],
            onReady: { _ in Issue.record("Unexpected readiness") }, onFailure: { _ in })
        #expect(FileManager.default.fileExists(atPath: session.ipcDirectoryPath))
        #expect(throws: (any Error).self) { try session.start() }
        #expect(!session.isProcessRunning)
        #expect(!FileManager.default.fileExists(atPath: session.ipcDirectoryPath))
    }

}
