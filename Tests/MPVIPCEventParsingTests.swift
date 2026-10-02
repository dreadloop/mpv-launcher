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
            #"{"request_id":0,"error":"property not found"}"#,
            #"{"error":"invalid parameter","request_id":4}"#,
            #"{"event":"property-change","id":-9223372036854775808,"name":"metadata/by-key/title"}"#,
            #"{"event":"unknown"}"#,
            #"not json"#
        ]
    )
    func ignoresUnrecognizedMessage(_ json: String) {
        #expect(parse(json) == nil)
    }

    @Test("Filename and metadata observations retain only safe display evidence")
    func titleEvidence() {
        #expect(parse(#"{"event":"property-change","id":3,"name":"filename","data":"Example.Show.S01E30.mkv"}"#)
            == .filename("Example.Show.S01E30.mkv"))
        #expect(parse(#"{"event":"property-change","id":5,"name":"metadata/by-key/show","data":"Example Show"}"#)
            == .metadataTag(key: "show", value: "Example Show"))
        #expect(parse(#"{"event":"property-change","id":4,"name":"metadata/by-key/title","data":null}"#)
            == .metadataTag(key: "title", value: nil))
        #expect(parse(#"{"event":"property-change","id":5,"name":"metadata/by-key/comment","data":"private"}"#) == nil)
        #expect(parse(#"{"event":"property-change","id":4,"name":"metadata","data":{}}"#) == nil)
        #expect(parse(#"{"event":"property-change","id":2,"name":"filename","data":"Wrong observer"}"#) == nil)
    }

    private func parse(_ json: String) -> MPVLaunchSession.IPCEvent? {
        MPVLaunchSession.parseIPCEvent(Data(json.utf8))
    }
}
