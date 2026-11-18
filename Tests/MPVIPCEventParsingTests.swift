import Foundation
import Testing
@testable import MPVLauncher

@Suite("MPV IPC event parsing")
struct MPVIPCEventParsingTests {
    @Test("Recognizes a file-loaded event")
    func parsesFileLoaded() {
        #expect(parse(#"{"event":"file-loaded"}"#) == .fileLoaded)
    }

    @Test("A selected audio or video track recovers an early load", arguments: [1, 3])
    func parsesSelectedTrackProbe(_ requestID: Int) {
        #expect(parse(#"{"request_id":\#(requestID),"error":"success","data":1}"#) == .fileLoaded)
        #expect(parse(#"{"request_id":\#(requestID),"error":"success","data":null}"#) == nil)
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

    @Test("A media identity record supplies only its display fields")
    func mediaIdentityRecord() {
        let json = #"{"event":"property-change","id":16,"name":"user-data/media-identity","data":"#
            + #"{"kind":"episode","name":"Example Show","season":3,"episode":3,"code":"S03E03","#
            + #""episode_title":"Who Are You?","imdb_id":"tt0000000","source":"id","canonical":true,"#
            + #""pending":false,"full":"Example Show - S03E03 - Who Are You?","short":"Example Show - S03E03"}}"#
        #expect(parse(json) == .mediaIdentity(.init(
            fullTitle: "Example Show - S03E03 - Who Are You?", shortTitle: "Example Show - S03E03"
        )))
        #expect(parse(#"{"event":"property-change","id":16,"name":"user-data/media-identity","data":{"full":"Movie (2020)","pending":true}}"#)
            == .mediaIdentity(.init(fullTitle: "Movie (2020)", isPending: true)))
    }

    @Test("Null, absent, and non-object identity data mean there is no record", arguments: [
        #"{"event":"property-change","id":16,"name":"user-data/media-identity","data":null}"#,
        #"{"event":"property-change","id":16,"name":"user-data/media-identity"}"#,
        #"{"event":"property-change","id":16,"name":"user-data/media-identity","data":"Example Show"}"#,
        #"{"event":"property-change","id":16,"name":"user-data/media-identity","data":["Example Show"]}"#,
        #"{"event":"property-change","id":16,"name":"user-data/media-identity","data":7}"#
    ])
    func absentMediaIdentity(_ json: String) {
        #expect(parse(json) == .mediaIdentity(nil))
    }

    @Test("Malformed identity fields are dropped without discarding the record")
    func malformedMediaIdentityFields() {
        #expect(parse(#"{"event":"property-change","id":16,"name":"user-data/media-identity","data":{"full":42,"short":"Example Show - S01E02","pending":"yes"}}"#)
            == .mediaIdentity(.init(shortTitle: "Example Show - S01E02")))
        #expect(parse(#"{"event":"property-change","id":16,"name":"user-data/media-identity","data":{}}"#)
            == .mediaIdentity(.init()))
        #expect(parse(#"{"event":"property-change","id":16,"name":"user-data/other","data":{"full":"Wrong"}}"#) == nil)
        #expect(parse(#"{"event":"property-change","id":2,"name":"user-data/media-identity","data":{"full":"Wrong"}}"#) == nil)
    }

    @Test("Oversized identity strings are bounded when stored")
    func oversizedMediaIdentity() throws {
        let long = String(repeating: "Name ", count: 60_000)
        let event: [String: Any] = ["event": "property-change", "id": 16, "name": "user-data/media-identity",
                                    "data": ["full": long, "short": long, "pending": false]]
        let parsed = MPVLaunchSession.parseIPCEvent(try JSONSerialization.data(withJSONObject: event))
        guard case .mediaIdentity(let identity?) = parsed else {
            Issue.record("Expected an identity record")
            return
        }
        let sources = MPVRecentTitle.Sources(fullTitle: identity.fullTitle, shortTitle: identity.shortTitle)
        #expect(sources.fullTitle?.count == 200)
        #expect(sources.shortTitle?.count == 200)
    }

    private func parse(_ json: String) -> MPVLaunchSession.IPCEvent? {
        MPVLaunchSession.parseIPCEvent(Data(json.utf8))
    }
}
