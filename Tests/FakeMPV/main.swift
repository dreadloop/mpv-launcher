import Darwin
import Foundation

/// The launcher passes mpv's end of the control connection as an inherited
/// descriptor, the way real mpv receives it.
private func clientDescriptor(from arguments: [String]) -> Int32? {
    let prefix = "--input-ipc-client=fd://"
    return arguments.first { $0.hasPrefix(prefix) }
        .flatMap { Int32($0.dropFirst(prefix.count)) }
}

/// `.webloc` files may hold only ordinary media links, so shortcut tests name
/// a scenario with this reserved web address instead of `integration://`.
private let webScenarioPrefix = "https://fake-mpv.invalid/"

private func targets(from arguments: [String]) -> [String] {
    guard let separator = arguments.firstIndex(of: "--") else { return [] }
    return arguments.dropFirst(separator + 1).map {
        $0.hasPrefix(webScenarioPrefix) ? "integration://" + $0.dropFirst(webScenarioPrefix.count) : $0
    }
}

private func send(_ data: Data, to descriptor: Int32) {
    data.withUnsafeBytes { bytes in
        guard let baseAddress = bytes.baseAddress else { return }
        var sent = 0
        while sent < bytes.count {
            let result = Darwin.write(
                descriptor,
                baseAddress.advanced(by: sent),
                bytes.count - sent
            )
            if result < 0, errno == EINTR { continue }
            guard result > 0 else { return }
            sent += result
        }
    }
}

private func send(_ lines: [String], to descriptor: Int32) {
    send(
        Data((lines.joined(separator: "\n") + "\n").utf8),
        to: descriptor
    )
}


private func receiveMonitoringRequests(from descriptor: Int32) -> Bool {
    var timeout = timeval(tv_sec: 2, tv_usec: 0)
    _ = setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while data.filter({ $0 == 10 }).count < 20, data.count < 16_384 {
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        guard count > 0 else { return false }
        data.append(buffer, count: count)
    }
    let commands = data.split(separator: 10).compactMap { line -> String? in
        guard let object = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any],
              let command = object["command"] as? [Any] else { return nil }
        return command.map { String(describing: $0) }.joined(separator: " ")
    }
    return Set(commands) == Set([
        "request_log_messages warn", "observe_property 2 media-title",
        "observe_property 3 filename",
        "observe_property 4 metadata/by-key/title",
        "observe_property 5 metadata/by-key/show",
        "observe_property 6 metadata/by-key/show_name",
        "observe_property 7 metadata/by-key/tvshow",
        "observe_property 8 metadata/by-key/series",
        "observe_property 9 metadata/by-key/series_name",
        "observe_property 10 metadata/by-key/season_number",
        "observe_property 11 metadata/by-key/seasonnumber",
        "observe_property 12 metadata/by-key/season",
        "observe_property 13 metadata/by-key/episode_number",
        "observe_property 14 metadata/by-key/episodenumber",
        "observe_property 15 metadata/by-key/episode",
        "observe_property 16 user-data/media-identity",
        "get_property current-tracks/video/id", "get_property current-tracks/audio/id",
        "get_property idle-active", "observe_property 1 idle-active"
    ])
}

let arguments = Array(CommandLine.arguments.dropFirst())
if let recordPath = ProcessInfo.processInfo.environment[
    "FAKE_MPV_ARGUMENT_RECORD"
] {
    let data = try? JSONSerialization.data(withJSONObject: arguments)
    try? data?.write(to: URL(fileURLWithPath: recordPath))
}

// The gate guarantees that the launcher captures the wrapper identity before
// exec. Use argv directly, just like a native wrapper; never interpolate targets.
if let executable = ProcessInfo.processInfo.environment["FAKE_MPV_EXEC_PATH"],
   let record = ProcessInfo.processInfo.environment["FAKE_MPV_ARGUMENT_RECORD"] {
    signal(SIGTERM, SIG_IGN)
    alarm(15) // Last-resort fixture cleanup, including throwing test paths.
    try! Data().write(to: URL(fileURLWithPath: record + ".before-exec"))
    while !FileManager.default.fileExists(atPath: record + ".exec") {
        Thread.sleep(forTimeInterval: 0.01)
    }
    unsetenv("FAKE_MPV_EXEC_PATH")
    setenv("FAKE_MPV_DID_EXEC", "1", 1)
    let strings = ([executable] + arguments).map { strdup($0) }
    var argv = strings + [nil]
    _ = argv.withUnsafeMutableBufferPointer { execv(executable, $0.baseAddress!) }
    exit(6)
}

if ProcessInfo.processInfo.environment["FAKE_MPV_DID_EXEC"] == "1",
   targets(from: arguments).first == "integration://stubborn" {
    signal(SIGTERM, SIG_IGN)
    if let record = ProcessInfo.processInfo.environment["FAKE_MPV_ARGUMENT_RECORD"] {
        try! Data().write(to: URL(fileURLWithPath: record + ".after-exec"))
    }
    // No IPC dependency: cancellation may have closed the connection before exec.
    while true { pause() }
}

// These scenarios never answer on the control connection, reproducing failures
// where the launcher hears nothing and only standard error explains why.
switch targets(from: arguments).first {
case "integration://no-response":
    // A live child that never answers must hit the initial deadline.
    while true { pause() }
case "integration://stdout-crash":
    FileHandle.standardOutput.write(Data("mpv: unknown stdout option\n".utf8))
    exit(9)
case "integration://stderr-crash":
    FileHandle.standardError.write(Data(
        "mpv: unknown option '--broken-config-option'\n".utf8
    ))
    exit(9)
case "integration://stderr-flood":
    var flood = Data()
    flood.append(Data("fixture head marker must not survive\n".utf8))
    flood.append(Data(repeating: UInt8(ascii: "A"), count: 20_000))
    flood.append(Data("\nfixture final stderr line\n".utf8))
    FileHandle.standardError.write(flood)
    exit(8)
default:
    break
}

guard let client = clientDescriptor(from: arguments) else { exit(2) }
defer { Darwin.close(client) }

guard receiveMonitoringRequests(from: client) else { exit(4) }
// Real mpv answers every command; the first reply shows the launcher it is live.
send([#"{"request_id":0,"error":"success"}"#], to: client)

/// Answers the confirmation request the launcher sends at handoff, as mpv does.
@Sendable private func confirmDetach(after received: Data, to client: Int32) -> Bool {
    guard received.firstRange(of: Data(#""request_id":900"#.utf8)) != nil else { return false }
    send([#"{"request_id":900,"error":"success","data":1}"#], to: client)
    return true
}

let scenarioName = targets(from: arguments).first ?? ""
// These scenarios read the connection themselves, as mpv's single IPC thread does.
let answersDetachInline = [
    "integration://handoff-keepalive", "integration://oversized-after-load",
    "integration://oversized-unterminated-after-load"
].contains(scenarioName)
if !answersDetachInline {
    Thread.detachNewThread {
        var received = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(client, &buffer, buffer.count)
            guard count > 0 else { return }
            received.append(buffer, count: count)
            if confirmDetach(after: received, to: client) { return }
        }
    }
}

let scenario = targets(from: arguments).first ?? ""
switch scenario {
case "integration://partial-success", "integration://partial-success-exit":
    send([
        #"{"event":"end-file","reason":"error","file_error":"first entry failed"}"#,
        #"{"event":"start-file"}"#,
        #"{"event":"property-change","id":2,"name":"media-title","data":"Accepted Second Item"}"#,
        #"{"event":"file-loaded"}"#
    ], to: client)
    if scenario == "integration://partial-success-exit" { exit(2) }
case "integration://stubborn":
    signal(SIGTERM, SIG_IGN)
    if let record = ProcessInfo.processInfo.environment["FAKE_MPV_ARGUMENT_RECORD"] {
        try? Data().write(to: URL(fileURLWithPath: record + ".ready"))
    }
    while true { pause() }
case "integration://demuxer-without-tracks":
    // Real mpv opens a subtitle-only file, selects no audio or video, then fails.
    send([
        #"{"request_id":1,"error":"property unavailable"}"#,
        #"{"request_id":3,"error":"property unavailable"}"#,
        #"{"event":"start-file"}"#,
        #"{"event":"end-file","reason":"error","file_error":"no audio or video data played"}"#
    ], to: client)
    exit(2)
case "integration://loaded-before-connection":
    send([#"{"request_id":1,"error":"property unavailable"}"#, #"{"request_id":3,"error":"success","data":1}"#], to: client)
case "integration://immediate-success":
    send([#"{"event":"file-loaded"}"#], to: client)
    exit(0)
case "integration://immediate-failure":
    send([#"{"event":"log-message","level":"error","text":"final diagnostic"}"#], to: client)
    exit(7)
case "integration://disconnect", "integration://disconnect-loaded":
    if scenario.hasSuffix("disconnect-loaded") {
        send([#"{"event":"file-loaded"}"#], to: client)
    }
    Darwin.shutdown(client, SHUT_RDWR)
    while true { pause() }
case "integration://spawn-state":
    // Record what the child inherited, then load so the launch completes.
    var descriptors: [String: String] = [:]
    for descriptor in Int32(0)..<256 where fcntl(descriptor, F_GETFD) != -1 {
        var info = stat()
        fstat(descriptor, &info)
        descriptors[String(descriptor)] = (info.st_mode & S_IFMT) == S_IFSOCK ? "socket" : "other"
    }
    var ignored: [Int] = []
    for number in Int32(1)..<32 {
        var action = sigaction()
        sigaction(number, nil, &action)
        if unsafeBitCast(action.__sigaction_u.__sa_handler, to: Int.self) == 1 { ignored.append(Int(number)) }
    }
    var blocked = sigset_t()
    sigprocmask(SIG_BLOCK, nil, &blocked)
    let state: [String: Any] = [
        "descriptors": descriptors, "ignored": ignored, "blocked": Int(blocked),
        "groupLeader": getpgrp() == getpid(), "directory": FileManager.default.currentDirectoryPath
    ]
    if let record = ProcessInfo.processInfo.environment["FAKE_MPV_ARGUMENT_RECORD"] {
        try? JSONSerialization.data(withJSONObject: state).write(to: URL(fileURLWithPath: record + ".spawn"))
    }
    send([#"{"event":"file-loaded"}"#], to: client)
case "integration://handoff-keepalive":
    // Real mpv quits when its connection closes. Record whether that happens
    // after handoff, and what the launcher said before leaving.
    send([#"{"event":"file-loaded"}"#], to: client)
    var received = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    var timeout = timeval(tv_sec: 3, tv_usec: 0)
    _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var sawEndOfFile = false
    var confirmed = false
    while true {
        let count = Darwin.read(client, &buffer, buffer.count)
        if count == 0 { sawEndOfFile = true; break }
        guard count > 0 else { break }
        received.append(buffer, count: count)
        if !confirmed { confirmed = confirmDetach(after: received, to: client) }
    }
    if let record = ProcessInfo.processInfo.environment["FAKE_MPV_ARGUMENT_RECORD"] {
        let result: [String: Any] = ["endOfFile": sawEndOfFile, "received": String(decoding: received, as: UTF8.self)]
        try? JSONSerialization.data(withJSONObject: result).write(to: URL(fileURLWithPath: record + ".keepalive"))
    }
    while true { pause() }
case "integration://slow-load":
    let delay = ProcessInfo.processInfo.environment["FAKE_MPV_SLOW_LOAD_SECONDS"].flatMap(TimeInterval.init)
    Thread.sleep(forTimeInterval: delay ?? 5.5)
    send([#"{"event":"file-loaded"}"#], to: client)
case "integration://success":
    send([
        #"{"event":"log-message","prefix":"fixture","level":"warn","text":"harmless startup warning\n"}"#,
        #"{"event":"file-loaded"}"#
    ], to: client)
case "integration://terminal-late-load":
    signal(SIGTERM, SIG_IGN)
    send([
        #"{"request_id":2,"error":"success","data":true}"#,
        #"{"event":"file-loaded"}"#
    ], to: client)
    while true { pause() }
case "integration://oversized-after-load", "integration://oversized-unterminated-after-load":
    // Like mpv's IPC thread, this write blocks until the launcher reads the
    // rest. The launcher stops at 1 MiB, so finishing needs its handoff drain.
    send([#"{"event":"file-loaded"}"#], to: client)
    var oversized = Data(repeating: 0x20, count: 2_100_000)
    if scenario == "integration://oversized-after-load" { oversized.append(0x0A) }
    send(oversized, to: client)
    if let record = ProcessInfo.processInfo.environment["FAKE_MPV_ARGUMENT_RECORD"] {
        try? Data().write(to: URL(fileURLWithPath: record + ".write-finished"))
    }
    var received = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while !confirmDetach(after: received, to: client) {
        let count = Darwin.read(client, &buffer, buffer.count)
        guard count > 0 else { break }
        received.append(buffer, count: count)
    }
    while true { pause() }
case "integration://title", "integration://unsafe-title":
    let title = scenario == "integration://title"
        ? "A Distinct Movie Title"
        : "https://user:password@example.com/watch?token=secret"
    let titleEvent = try! JSONSerialization.data(withJSONObject: [
        "event": "property-change", "id": 2, "name": "media-title", "data": title
    ])
    send(titleEvent + Data([0x0A]), to: client)
    send([#"{"event":"file-loaded"}"#], to: client)
case "integration://title-next-file":
    send([
        #"{"event":"property-change","id":2,"name":"media-title","data":"Accepted Movie"}"#,
        #"{"event":"file-loaded"}"#,
        #"{"event":"start-file"}"#,
        #"{"event":"property-change","id":2,"name":"media-title","data":"Not Yet Loaded"}"#
    ], to: client)
case "integration://episode-filename", "integration://episode-late", "integration://episode-next-file", "integration://episode-immediate-exit", "integration://episode-unload":
    send([
        #"{"event":"start-file"}"#,
        #"{"event":"property-change","id":2,"name":"media-title","data":"S01E30"}"#
    ], to: client)
    if scenario == "integration://episode-late" {
        send([#"{"event":"file-loaded"}"#], to: client)
        Thread.sleep(forTimeInterval: 0.1)
    }
    send([
        #"{"event":"property-change","id":3,"name":"filename","data":"Example.Show.S01E30.1080p.mkv"}"#,
        #"{"event":"property-change","id":4,"name":"metadata/by-key/title","data":"S01E30"}"#
    ], to: client)
    if scenario != "integration://episode-late" {
        send([#"{"event":"file-loaded"}"#], to: client)
    }
    if scenario == "integration://episode-next-file" {
        send([
            #"{"event":"start-file"}"#,
            #"{"event":"property-change","id":2,"name":"media-title","data":"S02E01"}"#,
            #"{"event":"property-change","id":3,"name":"filename","data":"Wrong.Show.S02E01.mkv"}"#,
            #"{"event":"property-change","id":5,"name":"metadata/by-key/show","data":"Wrong Show"}"#,
            #"{"event":"property-change","id":10,"name":"metadata/by-key/season_number","data":"2"}"#,
            #"{"event":"property-change","id":13,"name":"metadata/by-key/episode_number","data":"1"}"#,
            #"{"event":"file-loaded"}"#
        ], to: client)
    }
    if scenario == "integration://episode-unload" {
        send([
            #"{"event":"property-change","id":2,"name":"media-title","data":null}"#,
            #"{"event":"property-change","id":3,"name":"filename","data":null}"#,
            #"{"event":"property-change","id":4,"name":"metadata/by-key/title","data":null}"#,
            #"{"event":"property-change","id":5,"name":"metadata/by-key/show","data":null}"#,
            #"{"event":"property-change","id":6,"name":"metadata/by-key/show_name","data":null}"#,
            #"{"event":"property-change","id":7,"name":"metadata/by-key/tvshow","data":null}"#,
            #"{"event":"property-change","id":8,"name":"metadata/by-key/series","data":null}"#,
            #"{"event":"property-change","id":9,"name":"metadata/by-key/series_name","data":null}"#,
            #"{"event":"property-change","id":10,"name":"metadata/by-key/season_number","data":null}"#,
            #"{"event":"property-change","id":11,"name":"metadata/by-key/seasonnumber","data":null}"#,
            #"{"event":"property-change","id":12,"name":"metadata/by-key/season","data":null}"#,
            #"{"event":"property-change","id":13,"name":"metadata/by-key/episode_number","data":null}"#,
            #"{"event":"property-change","id":14,"name":"metadata/by-key/episodenumber","data":null}"#,
            #"{"event":"property-change","id":15,"name":"metadata/by-key/episode","data":null}"#
        ], to: client)
        exit(0)
    }
    if scenario == "integration://episode-immediate-exit" { exit(0) }
case "integration://episode-failed-first":
    send([
        #"{"event":"start-file"}"#,
        #"{"event":"property-change","id":2,"name":"media-title","data":"S02E01"}"#,
        #"{"event":"property-change","id":3,"name":"filename","data":"Wrong.Show.S02E01.mkv"}"#,
        #"{"event":"property-change","id":5,"name":"metadata/by-key/show","data":"Wrong Show"}"#,
        #"{"event":"property-change","id":10,"name":"metadata/by-key/season_number","data":"2"}"#,
        #"{"event":"property-change","id":13,"name":"metadata/by-key/episode_number","data":"1"}"#,
        #"{"event":"end-file","reason":"error","file_error":"first entry failed"}"#,
        #"{"event":"start-file"}"#,
        #"{"event":"property-change","id":2,"name":"media-title","data":"S01E30"}"#,
        #"{"event":"file-loaded"}"#
    ], to: client)
case "integration://episode-metadata":
    send([
        #"{"event":"start-file"}"#,
        #"{"event":"property-change","id":2,"name":"media-title","data":"Episode Name"}"#,
        #"{"event":"property-change","id":3,"name":"filename","data":"opaque"}"#,
        #"{"event":"property-change","id":5,"name":"metadata/by-key/show","data":"Example Show"}"#,
        #"{"event":"property-change","id":10,"name":"metadata/by-key/season_number","data":"1"}"#,
        #"{"event":"property-change","id":13,"name":"metadata/by-key/episode_number","data":"30"}"#,
        #"{"event":"file-loaded"}"#
    ], to: client)
case "integration://optional-observer-errors":
    send([
        #"{"request_id":0,"error":"property not found"}"#,
        #"{"event":"property-change","id":5,"name":"metadata/by-key/show"}"#,
        #"{"event":"file-loaded"}"#,
        #"{"request_id":0,"error":"property unavailable"}"#,
        #"{"request_id":4,"error":"invalid parameter"}"#
    ], to: client)
case "integration://large-unrelated-metadata":
    send([#"{"event":"file-loaded"}"#], to: client)
    // Serve scalar observations from a legitimate map that exceeds the IPC
    // bound. The request contract forbids observing the complete map.
    var tags = ["show": "Example Show", "season_number": "1", "episode_number": "30"]
    for index in 0..<300 { tags["comment\(index)"] = String(repeating: "x", count: 4096) }
    let keys = ["title", "show", "show_name", "tvshow", "series", "series_name",
                "season_number", "seasonnumber", "season", "episode_number", "episodenumber", "episode"]
    for (index, key) in keys.enumerated() {
        let event: [String: Any] = ["event": "property-change", "id": 4 + index,
                                  "name": "metadata/by-key/\(key)", "data": tags[key] as Any? ?? NSNull()]
        send(try! JSONSerialization.data(withJSONObject: event) + Data([0x0A]), to: client)
    }
case "integration://identity-resolves", "integration://identity-pending",
     "integration://identity-settled", "integration://identity-next-file", "integration://identity-cancel":
    func identity(_ episodeTitle: String, pending: Bool) -> Data {
        let record: [String: Any] = [
            "kind": "episode", "name": "Example Show", "season": 1, "episode": 2, "code": "S01E02",
            "episode_title": episodeTitle, "source": "metadata", "canonical": !pending, "pending": pending,
            "full": "Example Show - S01E02 - \(episodeTitle)", "short": "Example Show - S01E02"
        ]
        let event: [String: Any] = ["event": "property-change", "id": 16,
                                    "name": "user-data/media-identity", "data": record]
        return try! JSONSerialization.data(withJSONObject: event) + Data([0x0A])
    }
    send([#"{"event":"start-file"}"#], to: client)
    send(identity("Provisional Name", pending: scenario != "integration://identity-settled"), to: client)
    send([
        #"{"event":"property-change","id":2,"name":"media-title","data":"Example.Show.S01E02.mkv"}"#,
        #"{"event":"file-loaded"}"#
    ], to: client)
    // The launcher's no-window fallback reaches readiness after 750 ms.
    Thread.sleep(forTimeInterval: 1.0)
    if scenario == "integration://identity-resolves" {
        send(identity("Who Are You?", pending: false), to: client)
    } else if scenario == "integration://identity-next-file" {
        send([
            #"{"event":"property-change","id":16,"name":"user-data/media-identity","data":null}"#,
            #"{"event":"start-file"}"#
        ], to: client)
        send(identity("Next Item", pending: false), to: client)
    }
case "integration://stderr-after-handoff":
    // An inherited, ordinary SIGPIPE disposition must remain safe even after
    // the launcher has closed its read end and is no longer draining output.
    signal(SIGPIPE, SIG_DFL)
    send([#"{"event":"file-loaded"}"#], to: client)
    let bytes = [UInt8](repeating: 65, count: 4096)
    var finalError: Int32 = 0
    var stdoutError: Int32 = 0
    for _ in 0..<300 {
        let count = Darwin.write(STDERR_FILENO, bytes, bytes.count)
        if count < 0 {
            finalError = errno
            if errno == EPIPE { break }
        }
        Thread.sleep(forTimeInterval: 0.01)
    }
    if Darwin.write(STDOUT_FILENO, bytes, bytes.count) < 0 { stdoutError = errno }
    if let record = ProcessInfo.processInfo.environment["FAKE_MPV_ARGUMENT_RECORD"] {
        var info = stat()
        _ = fstat(STDERR_FILENO, &info)
        let result = ["error": Int(finalError), "stdoutError": Int(stdoutError), "isSocket": (info.st_mode & S_IFMT) == S_IFSOCK ? 1 : 0]
        try? JSONSerialization.data(withJSONObject: result)
            .write(to: URL(fileURLWithPath: record + ".stderr-result"))
    }
case "integration://failure":
    send([
        #"{"event":"end-file","reason":"error","file_error":"fixture load failed"}"#,
        #"{"event":"log-message","prefix":"fixture","level":"error","text":"fixture diagnostic\n"}"#,
        #"{"event":"property-change","id":1,"name":"idle-active","data":true}"#
    ], to: client)
case "integration://failure-output-only":
    FileHandle.standardOutput.write(Data("Failed to recognize file format.\n".utf8))
    send([#"{"event":"property-change","id":1,"name":"idle-active","data":true}"#], to: client)
case "integration://oversized-message":
    var data = Data(repeating: 0x20, count: 1_048_577)
    data.append(0x0A)
    send(data, to: client)
case "integration://oversized-unterminated":
    send(Data(repeating: 0x20, count: 1_048_577), to: client)
default:
    break
}

Thread.sleep(forTimeInterval: 10)
