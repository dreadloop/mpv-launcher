import Darwin
import Foundation
import Testing
@testable import MPVLauncher

@Suite("MPV startup error tail")
struct MPVStartupErrorTailTests {
    @Test("Empty and blank captured output has no display text")
    func emptyOutput() {
        #expect(MPVStartupOutputCapture.displayText(Data()) == nil)
        #expect(MPVStartupOutputCapture.displayText(Data(" \n\t".utf8)) == nil)
    }

    @Test("Output decoding retains a bounded UTF-8 suffix")
    func decodesBoundedTail() {
        let data = Data((String(repeating: "漢", count: 6000) + "final\n").utf8)
        let text = MPVStartupOutputCapture.displayText(data)
        #expect(text?.hasSuffix("final") == true)
        #expect(text?.contains("\u{FFFD}") == false)
        #expect((text?.utf8.count ?? 0) <= MPVStartupOutputCapture.tailByteLimit)
        #expect(MPVStartupOutputCapture.displayText(Data([65, 0xF0, 0x9F])) == "A")
        let malformed = Data(repeating: 0xFF, count: 20_000) + Data("final".utf8)
        #expect((MPVStartupOutputCapture.displayText(malformed)?.utf8.count ?? 0)
            <= MPVStartupOutputCapture.tailByteLimit)
    }

    @Test("Streaming capture keeps only a bounded tail and survives EOF")
    func boundedStreamingCapture() async throws {
        let capture = try MPVStartupOutputCapture()
        defer { capture.stop() }
        let descriptor = capture.writer.fileDescriptor
        #expect(fcntl(descriptor, F_GETFL) & O_NONBLOCK != 0)
        let data = [UInt8](repeating: 65, count: 4096)
        for _ in 0..<100 {
            let count = Darwin.write(descriptor, data, data.count)
            #expect(count >= 0 || errno == EAGAIN)
            try await Task.sleep(for: .milliseconds(1))
        }
        // Drain before writing the final marker, ensuring room in the socket.
        _ = capture.snapshot()
        let marker = Array("final startup line\n".utf8)
        #expect(Darwin.write(descriptor, marker, marker.count) == marker.count)
        capture.closeParentWriter()
        try await Task.sleep(for: .milliseconds(20))
        let text = capture.snapshot()
        #expect(text?.hasSuffix("final startup line") == true)
        #expect((text?.utf8.count ?? 0) <= MPVStartupOutputCapture.tailByteLimit)
        capture.stop()
        #expect(capture.snapshot() == nil)
    }

    @Test("Repeated writer close and teardown preserve a newly opened descriptor")
    func repeatedClosePreservesDescriptor() throws {
        var capture: MPVStartupOutputCapture? = try MPVStartupOutputCapture()
        let writerDescriptor = try #require(capture?.writer.fileDescriptor)
        #expect(writerDescriptor >= 0)
        capture?.closeParentWriter()
        // The next open can reuse the just-released writer number. Never use
        // dup2 to force reuse: unrelated concurrent tests own their descriptors.
        let replacement = Darwin.open("/dev/null", O_RDONLY | O_CLOEXEC)
        #expect(replacement >= 0)
        defer { if replacement >= 0 { Darwin.close(replacement) } }
        capture?.closeParentWriter()
        capture?.stop()
        capture?.stop()
        capture = nil
        #expect(fcntl(replacement, F_GETFD) >= 0)
    }

    @Test("Composes reason, diagnostics, and startup output in order")
    func composesAllSections() {
        #expect(
            MPVLaunchSession.composedFailureDetails(
                reason: "load failed",
                diagnosticText: "[error] fixture",
                startupOutputTail: "unknown option"
            ) == """
            load failed

            mpv diagnostics:
            [error] fixture

            mpv startup output:
            unknown option
            """
        )
    }

    @Test("Composes a startup-output-only details section")
    func composesStartupOutputOnly() {
        #expect(
            MPVLaunchSession.composedFailureDetails(
                reason: nil,
                diagnosticText: nil,
                startupOutputTail: "dyld: library not loaded"
            ) == """
            mpv startup output:
            dyld: library not loaded
            """
        )
    }

    @Test("Skips empty sections and returns nil without content")
    func skipsEmptySections() {
        #expect(
            MPVLaunchSession.composedFailureDetails(
                reason: "",
                diagnosticText: nil,
                startupOutputTail: "   "
            ) == nil
        )
        #expect(
            MPVLaunchSession.composedFailureDetails(
                reason: "only reason",
                diagnosticText: "",
                startupOutputTail: nil
            ) == "only reason"
        )
    }
}
