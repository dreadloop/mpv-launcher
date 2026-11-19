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
            whileRunning: { _, pid in
                try? await Task.sleep(nanoseconds: 500_000_000)
                stayedRunning = kill(pid, 0) == 0
            }
        )
        #expect(outcome == .ready)
        #expect(stayedRunning)
    }

    @Test("mpv keeps playing after the launcher lets go of its connection")
    func keepsPlayingAfterHandoff() async throws {
        var stayedRunning = false
        let outcome = try await launch(
            "av://lavfi:testsrc=duration=30:size=64x64:rate=5",
            whileRunning: { _, pid in
                // mpv quits when its control connection closes.
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                stayedRunning = kill(pid, 0) == 0
            }
        )
        #expect(outcome == .ready)
        #expect(stayedRunning)
    }

    @Test("mpv still quits normally after handoff", arguments: [false, true])
    func quitsAfterHandoff(withOversizedUpdate: Bool) async throws {
        var exited = false
        let outcome = try await launch(
            "av://lavfi:testsrc=duration=30:size=64x64:rate=5",
            prepare: { home in
                guard withOversizedUpdate else { return }
                let scripts = home.appendingPathComponent("scripts")
                try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
                try Data("""
                mp.register_event("file-loaded", function()
                    mp.set_property_native("user-data/media-identity", {full = string.rep("x", 2000000)})
                end)
                """.utf8).write(to: scripts.appendingPathComponent("oversized.lua"))
            },
            whileRunning: { _, pid in
                // mpv waits for its control thread before quitting, so a thread
                // stuck writing to the launcher's end would keep it alive.
                try? await Task.sleep(nanoseconds: 500_000_000)
                kill(pid, SIGTERM)
                exited = await TestSupport.waitUntil(timeoutNanoseconds: 4_000_000_000) { kill(pid, 0) != 0 }
            }
        )
        #expect(outcome == .ready)
        #expect(exited)
    }

    @Test("A configured input-ipc-server socket works in the launched player")
    func keepsConfiguredSocket() async throws {
        var answered = false
        // Unix socket paths are limited to 104 bytes, too short for a test folder.
        let socketPath = "/tmp/mpvl-test-\(UUID().uuidString.prefix(8)).sock"
        defer { unlink(socketPath) }
        let outcome = try await launch(
            "av://lavfi:testsrc=duration=30:size=64x64:rate=5",
            prepare: { home in try Self.appendConfig("input-ipc-server=\(socketPath)\n", in: home) },
            whileRunning: { _, pid in
                _ = await TestSupport.waitUntil { FileManager.default.fileExists(atPath: socketPath) }
                answered = Self.socketReportsPID(at: socketPath, pid: pid)
            }
        )
        #expect(outcome == .ready)
        #expect(answered)
    }

    @Test("A fast load with automatic track selection off is still accepted")
    func acceptsLoadWithoutSelectedTracks() async throws {
        let outcome = try await launch(
            "av://lavfi:testsrc=duration=5:size=64x64:rate=5",
            prepare: { home in try Self.appendConfig("track-auto-selection=no\n", in: home) }
        )
        #expect(outcome == .ready)
    }

    @Test("mpv's helper processes do not inherit its connection descriptor")
    func helpersDoNotInheritConnection() async throws {
        var reports: [String] = []
        let outcome = try await launch(
            "av://lavfi:testsrc=duration=30:size=64x64:rate=5",
            prepare: { home in
                let scripts = home.appendingPathComponent("scripts")
                try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
                // Each helper records the descriptors it holds.
                let list = home.appendingPathComponent("list.sh")
                try Data("#!/bin/sh\n/usr/sbin/lsof -a -p $$ -d 0-255 -F ftn | tr '\\n' ' ' > \"$1\"\n".utf8).write(to: list)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: list.path)
                try Data("""
                local home = os.getenv("MPV_HOME")
                mp.register_event("file-loaded", function()
                    mp.command_native({name = "subprocess", playback_only = false,
                        args = {home .. "/list.sh", home .. "/subprocess.txt"}})
                    mp.commandv("run", home .. "/list.sh", home .. "/run.txt")
                end)
                """.utf8).write(to: scripts.appendingPathComponent("helpers.lua"))
            },
            whileRunning: { home, _ in
                _ = await TestSupport.waitUntil(timeoutNanoseconds: 5_000_000_000) {
                    ["subprocess.txt", "run.txt"].allSatisfy {
                        FileManager.default.fileExists(atPath: home.appendingPathComponent($0).path)
                    }
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
                reports = ["subprocess.txt", "run.txt"].map {
                    ((try? String(contentsOf: home.appendingPathComponent($0), encoding: .utf8)) ?? "missing")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        )
        #expect(outcome == .ready)
        // subprocess helpers get /dev/null and pipes. run helpers share mpv's
        // standard streams, as they always have, but never its descriptor 3.
        func socketDescriptors(_ report: String) -> [String] {
            let fields = report.split(separator: " ")
            return fields.indices.compactMap { index in
                fields[index].hasPrefix("f") && fields.indices.contains(index + 1)
                    && fields[index + 1] == "tunix" ? String(fields[index].dropFirst()) : nil
            }
        }
        #expect(reports.count == 2)
        #expect(reports.first.map(socketDescriptors) == [])
        #expect(reports.last.map(socketDescriptors).map { Set($0).isSubset(of: ["0", "1", "2"]) } == true)
    }

    private static func appendConfig(_ text: String, in home: URL) throws {
        let config = home.appendingPathComponent("mpv.conf")
        let handle = try FileHandle(forWritingTo: config)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
    }

    private static func socketReportsPID(at path: String, pid: pid_t) -> Bool {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutableBytes(of: &address.sun_path) { path.utf8CString.withUnsafeBytes($0.copyBytes) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        } == 0
        guard connected else { return false }
        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        let request = Data(#"{"command":["get_property","pid"],"request_id":1}"#.utf8 + [0x0A])
        _ = request.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        guard count > 0 else { return false }
        return String(decoding: buffer.prefix(count), as: UTF8.self).contains(#""data":\#(pid)"#)
    }

    /// Ends the session before `whileRunning`, as the launcher exits after handoff.
    private func launch(
        _ target: String,
        currentDirectoryPath: String = FileManager.default.currentDirectoryPath,
        prepare: (URL) throws -> Void = { _ in },
        whileRunning: (URL, pid_t) async -> Void = { _, _ in }
    ) async throws -> Outcome {
        let home = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(home) }
        try Data("vo=null\nao=null\npause=yes\n".utf8).write(to: home.appendingPathComponent("mpv.conf"))
        try prepare(home)
        var environment = ProcessInfo.processInfo.environment
        environment["HOME"] = home.path
        environment["MPV_HOME"] = home.path
        var outcome: Outcome?
        var identity: MPVChildIdentity?
        var pid: pid_t = 0
        do {
            let session = try MPVLaunchSession(
                executableURL: try #require(MPVProcessManager.findMPVURL()),
                targets: [target], environment: environment,
                currentDirectoryPath: currentDirectoryPath,
                onReady: { _ in outcome = .ready }, onFailure: { _ in outcome = .failed }
            )
            try session.start()
            pid = session.processIdentifier
            identity = MPVChildIdentity.capture(pid: pid)
            #expect(await TestSupport.waitUntil(timeoutNanoseconds: 10_000_000_000) { outcome != nil })
            if outcome == nil { session.cancel() }
        }
        defer { if let identity { _ = identity.send(SIGKILL) } }
        if outcome == .ready { await whileRunning(home, pid) }
        return try #require(outcome)
    }
}
