import Darwin
import Foundation

private func socketPath(from arguments: [String]) -> String? {
    let prefix = "--input-ipc-server="
    return arguments.first { $0.hasPrefix(prefix) }
        .map { String($0.dropFirst(prefix.count)) }
}

private func targets(from arguments: [String]) -> [String] {
    guard let separator = arguments.firstIndex(of: "--") else { return [] }
    return Array(arguments.dropFirst(separator + 1))
}

private func makeServer(at path: String) -> Int32? {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return nil }

    var address = sockaddr_un()
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)
    guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
        Darwin.close(descriptor)
        return nil
    }

    path.withCString { source in
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            destination.initializeMemory(as: UInt8.self, repeating: 0)
            destination.baseAddress?.copyMemory(
                from: source,
                byteCount: path.utf8.count
            )
        }
    }

    let didBind = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            Darwin.bind(
                descriptor,
                $0,
                socklen_t(MemoryLayout<sockaddr_un>.size)
            )
        }
    } == 0
    guard didBind, Darwin.listen(descriptor, 1) == 0 else {
        Darwin.close(descriptor)
        return nil
    }
    return descriptor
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

let arguments = Array(CommandLine.arguments.dropFirst())
if let recordPath = ProcessInfo.processInfo.environment[
    "FAKE_MPV_ARGUMENT_RECORD"
] {
    let data = try? JSONSerialization.data(withJSONObject: arguments)
    try? data?.write(to: URL(fileURLWithPath: recordPath))
}

// These scenarios exit before creating an IPC socket, reproducing failures
// where the launcher never connects and only standard error explains why.
switch targets(from: arguments).first {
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

guard let path = socketPath(from: arguments),
      let server = makeServer(at: path) else {
    exit(2)
}
defer {
    Darwin.close(server)
    Darwin.unlink(path)
}

let client = Darwin.accept(server, nil, nil)
guard client >= 0 else { exit(3) }
defer { Darwin.close(client) }

let scenario = targets(from: arguments).first ?? ""
switch scenario {
case "integration://success":
    send([
        #"{"event":"log-message","prefix":"fixture","level":"warn","text":"harmless startup warning\n"}"#,
        #"{"event":"file-loaded"}"#
    ], to: client)
case "integration://terminal-late-load", "integration://terminal-after-load":
    signal(SIGTERM, SIG_IGN)
    if scenario == "integration://terminal-late-load" {
        send([
            #"{"request_id":2,"error":"success","data":true}"#,
            #"{"event":"file-loaded"}"#
        ], to: client)
    } else {
        send([#"{"event":"file-loaded"}"#], to: client)
        var oversized = Data(repeating: 0x20, count: 1_048_577)
        oversized.append(0x0A)
        send(oversized, to: client)
    }
    Thread.sleep(forTimeInterval: 1.2)
    exit(0)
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
