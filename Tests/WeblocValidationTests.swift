import Foundation
import Darwin
import Testing
@testable import MPVLauncher

@Suite("Internet shortcut validation")
struct WeblocValidationTests {
    @Test(
        "Resolves XML and binary internet shortcuts",
        arguments: [
            PropertyListSerialization.PropertyListFormat.xml,
            .binary
        ]
    )
    @MainActor
    func resolvesValidWebloc(
        _ format: PropertyListSerialization.PropertyListFormat
    ) throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let file = directory.appendingPathComponent("Video.WEBLOC")
        try TestSupport.writeWebloc(
            urlString: " \nhttps://example.com/watch?v=1 \t",
            to: file,
            format: format
        )

        guard case .success(let target) =
                MPVProcessManager.validatedTarget(file.path) else {
            Issue.record("Expected a valid internet shortcut")
            return
        }
        #expect(target.original == file.path)
        #expect(target.resolved == "https://example.com/watch?v=1")
    }

    @Test("Accepts web, streaming, mpv, and file links", arguments: [
        "http://example.com/video", "HTTPS://example.com/video", "rtsp://camera.example.com/live",
        "rtmp://example.com/live", "rtmps://example.com/live", "mpv://https://example.com/video"
    ])
    @MainActor
    func acceptsMediaShortcutSchemes(_ url: String) throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let file = directory.appendingPathComponent("Link.webloc")
        try TestSupport.writeWebloc(urlString: url, to: file, format: .xml)

        let target = try MPVProcessManager.validatedTarget(file.path).get()
        #expect(target.resolved == url)
    }

    @Test("Rejects other link types in a shortcut", arguments: [
        "smb://server/share/video.mkv", "ftp://example.com/video", "memory://data", "lavf://file:/etc/passwd",
        "av://lavfi:testsrc", "fd://0", "custom:value", "example.com:8443/video"
    ])
    @MainActor
    func rejectsOtherShortcutSchemes(_ url: String) throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let file = directory.appendingPathComponent("Link.webloc")
        try TestSupport.writeWebloc(urlString: url, to: file, format: .xml)

        let failure = try #require(validationFailure(for: file))
        #expect(failure.title == "Unsupported internet shortcut")
        #expect(failure.details?.contains("“\(url.prefix { $0 != ":" }.lowercased()):”") == true)
    }

    @Test("Passes through a directory ending in webloc")
    @MainActor
    func acceptsWeblocDirectory() throws {
        let root = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(root) }
        let directory = root.appendingPathComponent(
            "Collection.webloc",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false
        )

        guard case .success(let target) =
                MPVProcessManager.validatedTarget(directory.path) else {
            Issue.record("Expected the directory to pass through")
            return
        }
        #expect(target.resolved == directory.path)
    }

    @Test("Rejects a malformed property list")
    @MainActor
    func rejectsMalformedWebloc() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let file = directory.appendingPathComponent("bad.webloc")
        try Data("not a plist".utf8).write(to: file)

        let failure = try #require(validationFailure(for: file))
        #expect(failure.title == "Invalid internet shortcut")
    }

    @Test(
        "Rejects unusable URL values",
        arguments: ["", " \n\t "]
    )
    @MainActor
    func rejectsEmptyURL(_ value: String) throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let file = directory.appendingPathComponent("empty.webloc")
        try TestSupport.writeWebloc(urlString: value, to: file)

        let failure = try #require(validationFailure(for: file))
        #expect(failure.title == "Invalid internet shortcut")
    }

    @Test("Rejects a non-string URL value")
    @MainActor
    func rejectsNonStringURL() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let file = directory.appendingPathComponent("number.webloc")
        try TestSupport.writeWebloc(urlString: 42, to: file)

        let failure = try #require(validationFailure(for: file))
        #expect(failure.title == "Invalid internet shortcut")
    }

    @Test("Rejects a shortcut larger than one mebibyte")
    @MainActor
    func rejectsOversizedWebloc() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let file = directory.appendingPathComponent("large.webloc")
        try Data(repeating: 0x20, count: 1_048_577).write(to: file)

        let failure = try #require(validationFailure(for: file))
        #expect(failure.title == "Internet shortcut is too large")
        #expect(failure.details == "mpv Launcher accepts .webloc files up to 1 MiB.")
    }

    @Test("Rejects a shortcut FIFO without waiting for a writer")
    func rejectsFIFO() async throws {
        let root = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(root) }
        let fifo = root.appendingPathComponent("pipe.webloc")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let result = await Task.detached {
            MPVProcessManager.validatedTarget(fifo.path)
        }.value
        guard case .failure(let failure) = result else { Issue.record("Accepted FIFO"); return }
        #expect(failure.title == "Invalid internet shortcut")
    }

    @Test("Symlinks to regular shortcuts remain supported")
    func shortcutSymlink() throws {
        let root = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(root) }
        let file = root.appendingPathComponent("original.webloc")
        let link = root.appendingPathComponent("link.webloc")
        try TestSupport.writeWebloc(urlString: "https://example.com/video", to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(try MPVProcessManager.validatedTarget(link.path).get().resolved == "https://example.com/video")
    }

    @Test("Shortcut file URLs use local authority and decoded-null validation",
          arguments: ["file://remote.example/tmp/video", "FILE:///tmp/a%00b"])
    func rejectsUnsafeShortcutFileURL(_ input: String) throws {
        let root = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(root) }
        let file = root.appendingPathComponent("unsafe.webloc")
        try TestSupport.writeWebloc(urlString: input, to: file)
        guard case .failure(let failure) = MPVProcessManager.validatedTarget(file.path) else {
            Issue.record("Accepted an unsafe shortcut file URL")
            return
        }
        #expect(failure.title == (input.contains("%00") ? "Invalid item" : "Invalid file URL"))
    }

    @Test("Shortcut file URLs accept a local mixed-case URL with spaces")
    func resolvesLocalShortcutFileURL() throws {
        let root = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(root) }
        let media = root.appendingPathComponent("a file.mp4")
        try Data().write(to: media)
        let shortcut = root.appendingPathComponent("local.webloc")
        try TestSupport.writeWebloc(urlString: "FILE://localhost\(media.path)", to: shortcut)
        let target = try MPVProcessManager.validatedTarget(shortcut.path).get()
        #expect(target.resolved == media.path)
    }

    @Test("Bounded shortcut reads continue through stable short reads")
    func boundedShortReads() throws {
        let chunks = [Data("ab".utf8), Data("cd".utf8), Data("ef".utf8), Data()]
        var next = 0
        var requests: [Int] = []
        let data = try MPVProcessManager.readBoundedShortcut(maximumSize: 6) { count in
            requests.append(count)
            defer { next += 1 }
            return chunks[next]
        }
        #expect(data == Data("abcdef".utf8))
        #expect(requests == [7, 5, 3, 1])
    }

    @Test("Bounded shortcut reads stop after the extra growth-detection byte")
    func boundedGrowthRead() throws {
        var calls = 0
        let data = try MPVProcessManager.readBoundedShortcut(maximumSize: 6) { count in
            calls += 1
            return Data(repeating: 65, count: min(count, 2))
        }
        #expect(data.count == 7)
        #expect(calls == 4)
    }

    @Test("Shortcut stability rejects changed size, timestamps, and incomplete data")
    func rejectsChangedShortcutSnapshot() {
        var before = stat()
        before.st_size = 6
        before.st_mtimespec = timespec(tv_sec: 100, tv_nsec: 200)
        before.st_ctimespec = timespec(tv_sec: 300, tv_nsec: 400)
        #expect(MPVProcessManager.isUnchangedShortcut(before: before, after: before, readByteCount: 6))
        #expect(!MPVProcessManager.isUnchangedShortcut(before: before, after: before, readByteCount: 5))
        var changed = before
        changed.st_size += 1
        #expect(!MPVProcessManager.isUnchangedShortcut(before: before, after: changed, readByteCount: 6))
        changed = before
        changed.st_mtimespec.tv_nsec += 1
        #expect(!MPVProcessManager.isUnchangedShortcut(before: before, after: changed, readByteCount: 6))
        changed = before
        changed.st_ctimespec.tv_sec += 1
        #expect(!MPVProcessManager.isUnchangedShortcut(before: before, after: changed, readByteCount: 6))
    }

    @MainActor
    private func validationFailure(for url: URL) -> MPVLaunchFailure? {
        guard case .failure(let failure) =
                MPVProcessManager.validatedTarget(url.path) else {
            return nil
        }
        return failure
    }
}
