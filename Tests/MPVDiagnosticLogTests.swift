import Foundation
import Testing
@testable import MPVLauncher

@Suite("MPV diagnostic logging")
struct MPVDiagnosticLogTests {
    @Test("Parses an IPC log message without interpreting its text")
    func parsesLogMessage() {
        let data = Data(
            #"""
            {"event":"log-message","prefix":"ytdl_hook","level":"error","text":"ERROR: Video unavailable\n"}
            """#.utf8
        )

        #expect(
            MPVLaunchSession.parseIPCEvent(data)
                == .logMessage(
                    prefix: "ytdl_hook",
                    level: "error",
                    text: "ERROR: Video unavailable\n"
                )
        )
    }

    @Test("Keeps only the newest configured number of lines")
    func boundsLineCount() {
        var log = MPVDiagnosticLogBuffer(
            maximumLineCount: 3,
            maximumByteCount: 1_000
        )

        log.append(prefix: "one", level: "warn", text: "first\n")
        log.append(prefix: "two", level: "error", text: "second\nthird\n")
        log.append(prefix: "four", level: "fatal", text: "fourth\n")

        #expect(
            log.renderedText
                == """
                [error] two: second
                [error] two: third
                [fatal] four: fourth
                """
        )
    }

    @Test("Keeps the rendered output within its byte limit")
    func boundsByteCount() {
        var log = MPVDiagnosticLogBuffer(
            maximumLineCount: 10,
            maximumByteCount: 12
        )

        log.append(prefix: nil, level: nil, text: "first\n")
        log.append(prefix: nil, level: nil, text: "second\n")
        log.append(prefix: nil, level: nil, text: "third\n")

        #expect(log.renderedText == "second\nthird")
        #expect((log.renderedText?.utf8.count ?? 0) <= 12)
    }

    @Test("Truncates one oversized diagnostic line to the byte limit")
    func truncatesSingleOversizedLine() {
        var log = MPVDiagnosticLogBuffer(
            maximumLineCount: 10,
            maximumByteCount: 5
        )

        log.append(prefix: nil, level: nil, text: "abcdefgh")

        #expect(log.renderedText == "defgh")
    }

    @Test("Multibyte diagnostic suffixes stay within bounds without replacement characters")
    func boundsMultibyteSuffix() {
        var log = MPVDiagnosticLogBuffer(maximumLineCount: 3, maximumByteCount: 5)
        log.append(prefix: nil, level: nil, text: "漢漢漢")
        #expect(log.renderedText == "漢")
        #expect(log.renderedText?.contains("\u{FFFD}") == false)
        log.append(prefix: nil, level: nil, text: "ok")
        #expect(log.renderedText == "ok")
        log.removeAll()
        log.append(prefix: nil, level: nil, text: "first\nlast")
        #expect(log.renderedText == "last")
    }

    @Test("Ignores blank diagnostic lines")
    func ignoresBlankLines() {
        var log = MPVDiagnosticLogBuffer()

        log.append(prefix: "fixture", level: "error", text: " \n\t\nreal\n")

        #expect(log.renderedText == "[error] fixture: real")
    }

    @Test("Combines the structured reason with human-readable diagnostics")
    func composesFailureDetails() {
        var log = MPVDiagnosticLogBuffer()
        log.append(
            prefix: "ffmpeg",
            level: "error",
            text: "Decoder not found\n"
        )

        #expect(
            MPVLaunchSession.composedFailureDetails(
                reason: "loading failed", diagnosticText: log.renderedText, startupOutputTail: nil
            )
                == """
                loading failed

                mpv diagnostics:
                [error] ffmpeg: Decoder not found
                """
        )
    }

    @Test("Preserves the structured reason when no log message arrived")
    func preservesReasonWithoutLog() {
        let log = MPVDiagnosticLogBuffer()

        #expect(
            MPVLaunchSession.composedFailureDetails(
                reason: "loading failed", diagnosticText: log.renderedText, startupOutputTail: nil
            )
                == "loading failed"
        )
    }

    @Test("Returns no details when no reason or diagnostic exists")
    func emptyDetailsAreNil() {
        let log = MPVDiagnosticLogBuffer()

        #expect(MPVLaunchSession.composedFailureDetails(
                reason: nil, diagnosticText: log.renderedText, startupOutputTail: nil
            ) == nil)
    }
}
