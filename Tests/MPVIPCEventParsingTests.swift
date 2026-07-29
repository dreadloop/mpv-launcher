import Foundation
import Testing
@testable import MPVLauncher

@Suite("MPV IPC event parsing")
struct MPVIPCEventParsingTests {
    @Test("Recognizes a file-loaded event")
    func parsesFileLoaded() {
        #expect(parse(#"{"event":"file-loaded"}"#) == .fileLoaded)
    }

    @Test("Recognizes a successful file-format probe")
    func parsesFileFormatProbe() {
        #expect(
            parse(#"{"request_id":1,"error":"success","data":"matroska"}"#)
                == .fileLoaded
        )
    }

    @Test("Recognizes idle probe and observed idle state")
    func parsesIdleStates() {
        #expect(
            parse(#"{"request_id":2,"error":"success","data":true}"#)
                == .idleWithoutLoadedFile
        )
        #expect(
            parse(
                #"{"event":"property-change","id":1,"name":"idle-active","data":true}"#
            ) == .idleWithoutLoadedFile
        )
    }

    @Test("Retains the optional MPV load error")
    func parsesLoadFailure() {
        #expect(
            parse(
                #"{"event":"end-file","reason":"error","file_error":"unsupported"}"#
            ) == .loadFailed("unsupported")
        )
        #expect(
            parse(#"{"event":"end-file","reason":"error"}"#)
                == .loadFailed(nil)
        )
    }

    @Test(
        "Ignores nonterminal and malformed messages",
        arguments: [
            #"{"event":"end-file","reason":"eof"}"#,
            #"{"event":"property-change","id":1,"name":"idle-active","data":false}"#,
            #"{"request_id":1,"error":"property unavailable"}"#,
            #"{"event":"unknown"}"#,
            #"not json"#
        ]
    )
    func ignoresUnrecognizedMessage(_ json: String) {
        #expect(parse(json) == nil)
    }

    private func parse(_ json: String) -> MPVLaunchSession.IPCEvent? {
        MPVLaunchSession.parseIPCEvent(Data(json.utf8))
    }
}
