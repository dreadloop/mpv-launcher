import Foundation

enum MPVIPCMessages {
    private enum IPCRequestID {
        static let videoTrackProbe = 1
        static let idleStateProbe = 2
        static let audioTrackProbe = 3
        static let detachConfirmation = 900
    }

    private enum IPCObserverID {
        static let idleState = 1
        static let mediaTitle = 2
        static let filename = 3
        static let firstMetadataTag = 4
        static let mediaIdentity = firstMetadataTag + MPVRecentTitle.metadataKeys.count
    }

    // MPV's normal JSON messages are only a few kilobytes. One mebibyte
    // leaves ample room for future fields while preventing an unterminated
    // or corrupt message from growing memory without bound.
    static let maximumMessageSize = 1_048_576

    /// The display fields of an mpv script's `user-data/media-identity` record.
    /// Other keys are ignored. Strings are unsanitized until stored in Sources.
    struct MediaIdentity: Equatable, Sendable {
        var fullTitle: String?
        var shortTitle: String?
        var isPending = false
    }

    enum Event: Equatable, Sendable {
        case fileLoaded
        case fileStarted
        case mediaTitle(String?)
        case filename(String?)
        case metadataTag(key: String, value: String?)
        case mediaIdentity(MediaIdentity?)
        case idleWithoutLoadedFile
        case loadFailed(String?)
        case logMessage(prefix: String?, level: String?, text: String)
        case monitoringFailed(String)
    }

    static var monitoringRequests: Data {
        // The target is passed directly to MPV. These probes recover the current
        // state if a very fast load or failure completed before IPC connected.
        let requests: [[String: Any]] = [
            [
                "command": ["request_log_messages", "warn"]
            ],
            [
                "command": [
                    "observe_property", IPCObserverID.mediaTitle, "media-title"
                ]
            ],
            [
                "command": ["observe_property", IPCObserverID.filename, "filename"]
            ],
            // Do not probe file-format: mpv reports it once a demuxer opens,
            // even for a file that then fails with no playable track.
            [
                "command": ["get_property", "current-tracks/video/id"],
                "request_id": IPCRequestID.videoTrackProbe
            ],
            [
                "command": ["get_property", "current-tracks/audio/id"],
                "request_id": IPCRequestID.audioTrackProbe
            ],
            [
                "command": ["get_property", "idle-active"],
                "request_id": IPCRequestID.idleStateProbe
            ],
            [
                "command": [
                    "observe_property",
                    IPCObserverID.idleState,
                    "idle-active"
                ]
            ]
        ] + MPVRecentTitle.metadataKeys.enumerated().map { index, key in
            ["command": ["observe_property", IPCObserverID.firstMetadataTag + index,
                         "metadata/by-key/\(key)"]]
        } + [
            // Published only by an optional mpv script. Without it, mpv reports
            // the property without data, which the parser treats as no record.
            ["command": ["observe_property", IPCObserverID.mediaIdentity, "user-data/media-identity"]]
        ]

        return requests.compactMap(encoded).reduce(Data(), +)
    }

    /// Sent at handoff so mpv stops writing to a connection nobody reads.
    static var detachRequests: Data {
        let observers = Array(IPCObserverID.idleState...IPCObserverID.mediaIdentity)
        let commands: [[Any]] = [["disable_event", "all"], ["request_log_messages", "no"]]
            + observers.map { ["unobserve_property", $0] }
        let confirmation: [String: Any] = [
            "command": ["get_property", "pid"], "request_id": IPCRequestID.detachConfirmation
        ]
        return (commands.map { ["command": $0] } + [confirmation])
            .compactMap(encoded).reduce(Data(), +)
    }

    static let detachMarker =
        Array(#""request_id":\#(IPCRequestID.detachConfirmation)"#.utf8)

    /// Matches only a top-level reply, not a script value that nests the same key.
    static func isDetachConfirmation(_ line: Data) -> Bool {
        guard line.firstRange(of: detachMarker) != nil,
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return false }
        return object["request_id"] as? Int == IPCRequestID.detachConfirmation
    }

    private static func encoded(_ message: [String: Any]) -> Data? {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return nil }
        data.append(0x0A)
        return data
    }

    static func parse(_ data: Data) -> Event? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data),
            let event = object as? [String: Any]
        else {
            return nil
        }

        if let requestID = event["request_id"] as? Int,
           requestID == IPCRequestID.videoTrackProbe || requestID == IPCRequestID.audioTrackProbe {
            return event["error"] as? String == "success" && event["data"] is NSNumber
                ? .fileLoaded : nil
        }

        // mpv leaves idle before loading a submitted playlist. Before any
        // acceptance, returning to idle means no remaining entry is loading.
        if event["request_id"] as? Int == IPCRequestID.idleStateProbe {
            if event["error"] as? String == "success",
               event["data"] as? Bool == true {
                return .idleWithoutLoadedFile
            }
            return nil
        }

        if event["event"] as? String == "property-change",
           event["id"] as? Int == IPCObserverID.idleState,
           event["name"] as? String == "idle-active",
           event["data"] as? Bool == true {
            return .idleWithoutLoadedFile
        }

        if event["event"] as? String == "property-change",
           event["id"] as? Int == IPCObserverID.mediaTitle,
           event["name"] as? String == "media-title" {
            return .mediaTitle(event["data"] as? String)
        }
        if event["event"] as? String == "property-change",
           event["id"] as? Int == IPCObserverID.filename,
           event["name"] as? String == "filename" {
            return .filename(event["data"] as? String)
        }
        if event["event"] as? String == "property-change",
           let id = event["id"] as? Int,
           id >= IPCObserverID.firstMetadataTag,
           id < IPCObserverID.firstMetadataTag + MPVRecentTitle.metadataKeys.count {
            let key = MPVRecentTitle.metadataKeys[id - IPCObserverID.firstMetadataTag]
            guard event["name"] as? String == "metadata/by-key/\(key)" else { return nil }
            return .metadataTag(key: key, value: event["data"] as? String)
        }
        if event["event"] as? String == "property-change",
           event["id"] as? Int == IPCObserverID.mediaIdentity,
           event["name"] as? String == "user-data/media-identity" {
            // Null, absent, and non-object data all mean there is no record.
            guard let record = event["data"] as? [String: Any] else { return .mediaIdentity(nil) }
            return .mediaIdentity(MediaIdentity(
                fullTitle: record["full"] as? String,
                shortTitle: record["short"] as? String,
                isPending: record["pending"] as? Bool ?? false
            ))
        }
        if event["event"] as? String == "start-file" {
            return .fileStarted
        }

        if event["event"] as? String == "file-loaded" {
            return .fileLoaded
        } else if event["event"] as? String == "end-file",
                  event["reason"] as? String == "error" {
            return .loadFailed(event["file_error"] as? String)
        } else if event["event"] as? String == "log-message",
                  let text = event["text"] as? String,
                  !text.isEmpty {
            return .logMessage(
                prefix: event["prefix"] as? String,
                level: event["level"] as? String,
                text: text
            )
        }
        return nil
    }
}
