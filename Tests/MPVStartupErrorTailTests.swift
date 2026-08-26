import Foundation
import Testing
@testable import MPVLauncher

@Suite("MPV startup error tail")
struct MPVStartupErrorTailTests {
    @Test("Returns nil for a missing file")
    func missingFileYieldsNil() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }

        #expect(
            MPVLaunchSession.boundedStartupErrorTail(
                at: directory.appendingPathComponent("missing.log"),
                byteLimit: 128
            ) == nil
        )
    }

    @Test("Returns nil for an empty or blank file")
    func emptyOrBlankFileYieldsNil() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }

        let empty = directory.appendingPathComponent("empty.log")
        try Data().write(to: empty)
        #expect(
            MPVLaunchSession.boundedStartupErrorTail(at: empty, byteLimit: 128) == nil
        )

        let blank = directory.appendingPathComponent("blank.log")
        try Data("\n  \n\t\n".utf8).write(to: blank)
        #expect(
            MPVLaunchSession.boundedStartupErrorTail(at: blank, byteLimit: 128) == nil
        )
    }

    @Test("Reads short content and trims the trailing newline")
    func readsShortContent() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }

        let log = directory.appendingPathComponent("stderr.log")
        try Data("mpv: boom\nconfig error\n".utf8).write(to: log)

        #expect(
            MPVLaunchSession.boundedStartupErrorTail(at: log, byteLimit: 128)
                == "mpv: boom\nconfig error"
        )
    }

    @Test("Drops continuation bytes when a cut lands inside a multi-byte scalar")
    func dropsLeadingContinuationBytes() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }

        let log = directory.appendingPathComponent("stderr.log")
        try Data("abcdefghij漢字".utf8).write(to: log)

        // The window starts inside 漢; only 字 remains intact.
        #expect(
            MPVLaunchSession.boundedStartupErrorTail(at: log, byteLimit: 5) == "字"
        )
    }

    @Test("Keeps the suffix of content larger than the limit")
    func keepsSuffixWithinLimit() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }

        let log = directory.appendingPathComponent("stderr.log")
        let content = "HEAD" + String(repeating: "a", count: 100) + "TAIL"
        try Data(content.utf8).write(to: log)

        #expect(
            MPVLaunchSession.boundedStartupErrorTail(at: log, byteLimit: 6) == "aaTAIL"
        )
    }

    @Test("Strips replacement characters from a truncated trailing scalar")
    func stripsTruncatedTrailingScalar() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }

        let log = directory.appendingPathComponent("stderr.log")
        // Simulate output that was cut off mid-character on disk.
        var bytes = Data("abcdef".utf8)
        bytes.append(contentsOf: [0xF0, 0x9F, 0x98])
        try bytes.write(to: log)

        #expect(
            MPVLaunchSession.boundedStartupErrorTail(at: log, byteLimit: 128)
                == "abcdef"
        )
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

            MPV diagnostics:
            [error] fixture

            MPV startup output:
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
            MPV startup output:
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
