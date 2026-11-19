import Darwin
import Foundation
import Testing
@testable import MPVLauncher

@Suite(
    "Real mpv smoke",
    .serialized,
    .timeLimit(.minutes(1)),
    .enabled(if: ProcessInfo.processInfo.environment["MPV_LAUNCHER_REAL_MPV_TESTS"] == "1")
)
@MainActor
struct RealMPVSmokeTests {
    private enum Outcome {
        case ready
        case failed
    }

    @Test("A generated video is accepted")
    func acceptsPlayableMedia() async throws {
        let outcome = try await launch("av://lavfi:testsrc=duration=5:size=64x64:rate=5")
        #expect(outcome == .ready)
    }

    @Test("A subtitle-only file is rejected")
    func rejectsSubtitleOnlyFile() async throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let subtitles = directory.appendingPathComponent("subtitles.srt")
        try Data("1\n00:00:01,000 --> 00:00:02,000\nhello\n".utf8).write(to: subtitles)
        // The original race did not fail every time.
        for _ in 0..<5 {
            #expect(try await launch(subtitles.path) == .failed)
        }
    }

    @Test("A player started from / saves default screenshots in the home folder")
    func savesScreenshotInHomeFolder() async throws {
        var savedScreenshot = false
        let outcome = try await launch(
            "av://lavfi:testsrc=duration=5:size=64x64:rate=5",
            currentDirectoryPath: "/",
            prepare: { home in
                let scripts = home.appendingPathComponent("scripts")
                try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
                try Data("""
                mp.register_event("playback-restart", function() mp.commandv("screenshot", "video") end)
                """.utf8).write(to: scripts.appendingPathComponent("screenshot.lua"))
            },
            whileRunning: { home, _ in
                savedScreenshot = await TestSupport.waitUntil(timeoutNanoseconds: 5_000_000_000) {
                    let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
                    return names.contains { $0.hasPrefix("mpv-shot") }
                }
            }
        )
        #expect(outcome == .ready)
        #expect(savedScreenshot)
    }

    @Test("An oversized script update after a load leaves mpv running")
    func survivesOversizedMessageAfterLoad() async throws {
        var stayedRunning = false
        let outcome = try await launch(
            "av://lavfi:testsrc=duration=5:size=64x64:rate=5",
            prepare: { home in
                let scripts = home.appendingPathComponent("scripts")
                try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
                try Data("""
                mp.register_event("file-loaded", function()
                    mp.set_property_native("user-data/media-identity", {full = string.rep("x", 2000000)})
                end)
                """.utf8).write(to: scripts.appendingPathComponent("oversized.lua"))
            },
            whileRunning: { _, session in
                try? await Task.sleep(nanoseconds: 500_000_000)
                stayedRunning = session.isProcessRunning
            }
        )
        #expect(outcome == .ready)
        #expect(stayedRunning)
    }

    private func launch(
        _ target: String,
        currentDirectoryPath: String = FileManager.default.currentDirectoryPath,
        prepare: (URL) throws -> Void = { _ in },
        whileRunning: (URL, MPVLaunchSession) async -> Void = { _, _ in }
    ) async throws -> Outcome {
        let home = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(home) }
        try Data("vo=null\nao=null\npause=yes\n".utf8).write(to: home.appendingPathComponent("mpv.conf"))
        try prepare(home)
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["MPV_HOME"] = home.path
        var outcome: Outcome?
        let session = try MPVLaunchSession(
            executableURL: try #require(MPVProcessManager.findMPVURL()),
            targets: [target], environment: environment,
            currentDirectoryPath: currentDirectoryPath,
            onReady: { _ in outcome = .ready }, onFailure: { _ in outcome = .failed }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer {
            session.cancel()
            if let identity { _ = identity.send(SIGKILL) }
        }
        #expect(await TestSupport.waitUntil(timeoutNanoseconds: 10_000_000_000) { outcome != nil })
        if outcome == .ready { await whileRunning(home, session) }
        return try #require(outcome)
    }
}
