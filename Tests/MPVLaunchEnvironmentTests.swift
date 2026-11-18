import Foundation
import Testing
@testable import MPVLauncher

@Suite("MPV child environment")
@MainActor
struct MPVLaunchEnvironmentTests {
    @Test("Helper lookup never includes an empty PATH component", arguments: [
        nil, "", ":", "::", ":/usr/bin:/bin:", "/usr/bin::/bin"
    ] as [String?])
    func excludesImplicitWorkingDirectory(_ inherited: String?) {
        let path = MPVProcessManager.childSearchPath(inheriting: inherited)
        let components = path.split(separator: ":", omittingEmptySubsequences: false)
        #expect(!components.contains(""))
        #expect(components.prefix(3) == ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"])
        #expect(Array(components.dropFirst(3)) == (inherited ?? "").split(separator: ":"))
    }

    @Test("Child drops parent environment hints while preserving playback settings",
          arguments: [true, false])
    func childEnvironment(parentHasApplicationIdentity: Bool) async throws {
        let preserved = [
            "HOME": "/tmp/mpvl-environment-test",
            "PATH": "/opt/homebrew/bin:/usr/bin:/bin",
            "XDG_CONFIG_HOME": "/tmp/mpvl-environment-test/config",
            "MPV_HOME": "/tmp/mpvl-environment-test/mpv",
            "LANG": "en_US.UTF-8",
            "https_proxy": "http://127.0.0.1:12345"
        ]
        var environment = preserved
        if parentHasApplicationIdentity {
            environment["__CFBundleIdentifier"] = "com.user.mpvlauncher"
            environment["XPC_SERVICE_NAME"] = "application.com.user.mpvlauncher.fixture"
        }
        var receivedFailure: MPVLaunchFailure?
        var didBecomeReady = false
        // The fixture ignores mpv arguments and prints its actual inherited
        // environment, exercising the real Process boundary and output capture.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MPVEnvironment-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let executable = directory.appendingPathComponent("print-environment")
        try Data("#!/bin/sh\nexec /usr/bin/env\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let session = try MPVLaunchSession(
            executableURL: executable,
            targets: ["test:environment"],
            environment: environment,
            onReady: { _ in didBecomeReady = true },
            onFailure: { receivedFailure = $0 }
        )
        defer { session.cancelForApplicationTermination() }
        try session.start()
        let finished = await TestSupport.waitUntil { receivedFailure != nil }
        #expect(finished)
        #expect(!didBecomeReady)
        let output = try #require(receivedFailure?.details)
        #expect(!output.contains("__CFBundleIdentifier="))
        #expect(!output.contains("XPC_SERVICE_NAME="))
        let lines = Set(output.components(separatedBy: .newlines))
        for (key, value) in preserved {
            #expect(lines.contains("\(key)=\(value)"))
        }
        #expect(!session.isProcessRunning)
        #expect(!FileManager.default.fileExists(atPath: session.ipcDirectoryPath))
    }

    @Test("A child started from / runs in the home folder")
    func movesChildOutOfRoot() async throws {
        let fixture = try WorkingDirectoryFixture()
        defer { fixture.remove() }
        let lines = try await fixture.childLines(inherited: "/", home: fixture.home.path)
        #expect(lines.contains("CWD=\(try Self.physicalPath(fixture.home.path))"))
        #expect(lines.contains("PWD=\(fixture.home.path)"))
    }

    @Test("A child started from / stays there without a usable home folder",
          arguments: [HomeCase.missing, .file, .relative, .unset])
    func keepsRootWithoutUsableHome(_ homeCase: HomeCase) async throws {
        let fixture = try WorkingDirectoryFixture()
        defer { fixture.remove() }
        let current = FileManager.default.currentDirectoryPath
        let lines = try await fixture.childLines(inherited: "/", home: fixture.path(for: homeCase))
        #expect(lines.contains("CWD=\(try Self.physicalPath(current))"))
    }

    @Test("A child started elsewhere keeps that directory")
    func keepsOtherWorkingDirectory() async throws {
        let fixture = try WorkingDirectoryFixture()
        defer { fixture.remove() }
        let current = FileManager.default.currentDirectoryPath
        let lines = try await fixture.childLines(inherited: current, home: fixture.home.path)
        #expect(lines.contains("CWD=\(try Self.physicalPath(current))"))
    }

    enum HomeCase: Sendable, CaseIterable {
        case missing, file, relative, unset
    }

    private static func physicalPath(_ path: String) throws -> String {
        let resolved = try #require(realpath(path, nil))
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Runs a script through the real `Process` boundary. It exits without
    /// loading anything, so its output arrives in the failure details.
    private struct WorkingDirectoryFixture {
        let directory: URL
        let home: URL
        let executable: URL

        init() throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("MPVWorkingDirectory-\(UUID().uuidString)")
            home = directory.appendingPathComponent("home")
            executable = directory.appendingPathComponent("print-directory")
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try Data("#!/bin/sh\necho \"CWD=$(/bin/pwd -P)\"\necho \"PWD=$PWD\"\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }

        func path(for homeCase: HomeCase) -> String? {
            switch homeCase {
            case .missing: directory.appendingPathComponent("missing").path
            case .file: executable.path
            case .relative: "home"
            case .unset: nil
            }
        }

        @MainActor
        func childLines(inherited: String, home: String?) async throws -> Set<String> {
            var environment = ProcessInfo.processInfo.environment
            environment["HOME"] = home
            var failure: MPVLaunchFailure?
            let session = try MPVLaunchSession(
                executableURL: executable,
                targets: ["test:working-directory"],
                environment: environment,
                currentDirectoryPath: inherited,
                onReady: { _ in },
                onFailure: { failure = $0 }
            )
            defer { session.cancelForApplicationTermination() }
            try session.start()
            #expect(await TestSupport.waitUntil { failure != nil })
            return Set(try #require(failure?.details).components(separatedBy: .newlines))
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
