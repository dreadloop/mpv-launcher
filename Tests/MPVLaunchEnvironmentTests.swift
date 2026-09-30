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
}
