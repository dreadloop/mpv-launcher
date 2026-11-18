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

    private func launch(_ target: String) async throws -> Outcome {
        let home = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(home) }
        try Data("vo=null\nao=null\npause=yes\n".utf8).write(to: home.appendingPathComponent("mpv.conf"))
        var environment = ProcessInfo.processInfo.environment
        environment["MPV_HOME"] = home.path
        var outcome: Outcome?
        let session = try MPVLaunchSession(
            executableURL: try #require(MPVProcessManager.findMPVURL()),
            targets: [target], environment: environment,
            onReady: { _ in outcome = .ready }, onFailure: { _ in outcome = .failed }
        )
        try session.start()
        let identity = MPVChildIdentity.capture(pid: session.processIdentifier)
        defer {
            session.cancel()
            if let identity { _ = identity.send(SIGKILL) }
        }
        #expect(await TestSupport.waitUntil(timeoutNanoseconds: 10_000_000_000) { outcome != nil })
        return try #require(outcome)
    }
}
