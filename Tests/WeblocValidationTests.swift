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
        #expect(target.displayName == "https://example.com/watch?v=1")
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
        #expect(failure.details == "MPV Launcher accepts .webloc files up to 1 MB.")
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

    @MainActor
    private func validationFailure(for url: URL) -> MPVLaunchFailure? {
        guard case .failure(let failure) =
                MPVProcessManager.validatedTarget(url.path) else {
            return nil
        }
        return failure
    }
}
