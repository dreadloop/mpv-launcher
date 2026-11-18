import Foundation
import Testing
@testable import MPVLauncher

@Suite("Target normalization and validation")
struct TargetValidationTests {
    @Test("Trims whitespace and converts a file URL")
    @MainActor
    func normalizesFileURL() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let file = directory.appendingPathComponent("a file.mp4")
        try Data().write(to: file)

        let result = MPVProcessManager.validatedTarget(
            " \n\(file.absoluteString)\t "
        )
        let target = try #require(try success(result))

        #expect(target.resolved == file.path)
    }

    @Test("Exact paths and file URLs keep a filename's trailing space")
    @MainActor
    func preservesTrailingSpaceInFilename() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let spaced = directory.appendingPathComponent("movie.mkv ")
        try Data("spaced".utf8).write(to: spaced)
        try Data("plain".utf8).write(to: directory.appendingPathComponent("movie.mkv"))

        #expect(try #require(try success(MPVProcessManager.validatedTarget(spaced.path))).resolved == spaced.path)
        #expect(try #require(try success(MPVProcessManager.validatedTarget(spaced.absoluteString))).resolved == spaced.path)
    }

    @Test("Accepts local file URL schemes and authorities without losing spaces",
          arguments: ["file", "FILE", "FiLe"])
    func localFileURLVariants(_ scheme: String) throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let file = directory.appendingPathComponent("a file.mp4")
        try Data().write(to: file)
        for host in ["", "localhost", "LOCALHOST"] {
            let input = "\(scheme)://\(host)\(file.path)"
            let target = try MPVProcessManager.validatedTarget(input).get()
            #expect(target.resolved == file.path)
            #expect(target.original == input)
        }
    }

    @Test("Rejects file URL authorities that cannot name a local file",
          arguments: ["file://remote.example/tmp/video", "FILE://remote.example/tmp/video",
                      "file://user@localhost/tmp/video", "file://localhost:80/tmp/video", "file:relative"])
    func rejectsNonlocalFileURLs(_ input: String) {
        guard case .failure(let failure) = MPVProcessManager.validatedTarget(input) else {
            Issue.record("Accepted a nonlocal or malformed file URL")
            return
        }
        #expect(failure.title == "Invalid file URL")
    }

    @Test("URL entry points retain file authority for validation")
    func preservesURLAuthority() throws {
        let input = try #require(URL(string: "file://remote.example/tmp/video"))
        #expect(MPVProcessManager.inputTarget(from: input) == input.absoluteString)
        #expect(MPVProcessManager.normalizedTarget(input.absoluteString) == input.absoluteString)
    }

    @Test("Expands a leading tilde")
    @MainActor
    func expandsTilde() {
        let normalized = MPVProcessManager.normalizedTarget("~/video.mp4")
        #expect(normalized.hasPrefix(
            FileManager.default.homeDirectoryForCurrentUser.path
        ))
        #expect(normalized.hasSuffix("/video.mp4"))
    }

    @Test("Accepts an existing directory")
    @MainActor
    func acceptsDirectory() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }

        let target = try #require(
            try success(MPVProcessManager.validatedTarget(directory.path))
        )
        #expect(target.resolved == directory.path)
    }

    @Test("Reports missing local items without assuming their type")
    @MainActor
    func rejectsMissingPath() throws {
        let path = "/tmp/does-not-exist-\(UUID().uuidString).mp4"
        let failure = try #require(
            try failure(MPVProcessManager.validatedTarget(path))
        )
        #expect(failure.title == "Item not found")
        #expect(failure.details == path)
    }

    @Test("Reports a blocked parent folder as a permission problem")
    @MainActor
    func reportsBlockedParentAsUnreadable() throws {
        let directory = try TestSupport.temporaryDirectory()
        let blocked = directory.appendingPathComponent("blocked")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        let file = blocked.appendingPathComponent("movie.mkv")
        try Data().write(to: file)
        #expect(chmod(blocked.path, 0) == 0)
        defer {
            chmod(blocked.path, 0o700)
            TestSupport.removeTemporaryItem(directory)
        }

        let failure = try #require(try failure(MPVProcessManager.validatedTarget(file.path)))
        #expect(failure.title == "Item isn’t readable")
    }

    @Test("Rejects URLs with a space in the host or a line break",
          arguments: ["http://exa mple.com/a", "https://a.example/x\nhttps://b.example/y", "https://a.example/\tb"])
    @MainActor
    func rejectsMalformedURLText(_ input: String) throws {
        let normalized = MPVProcessManager.normalizedWebURLInput(input)
        let failure = try #require(try failure(MPVProcessManager.validatedTarget(normalized)))
        #expect(failure.title == "Invalid URL")
    }

    @Test("Format characters remain valid in URLs")
    @MainActor
    func acceptsFormatCharactersInURL() throws {
        let url = "https://example.com/a\u{200D}b\u{00AD}c"
        #expect(try #require(try success(MPVProcessManager.validatedTarget(url))).resolved == url)
    }

    @Test("Classifies a bare missing filename as an incomplete URL")
    @MainActor
    func rejectsBareMissingFilename() throws {
        let failure = try #require(
            try failure(MPVProcessManager.validatedTarget("video.mp4"))
        )
        #expect(failure.title == "Invalid URL")
        #expect(failure.details == "Choose an existing file or folder, or include a URL scheme such as https://.")
    }

    @Test(
        "Accepts complete URLs",
        arguments: [
            "https://example.com/video",
            "ftp://files.example.com/media",
            "rtsp://camera.example.com/live",
            "magnet:?xt=urn:btih:abc",
            "custom:value"
        ]
    )
    @MainActor
    func acceptsCompleteURL(_ value: String) throws {
        let target = try #require(
            try success(MPVProcessManager.validatedTarget(value))
        )
        #expect(target.original == value)
        #expect(target.resolved == value)
    }

    @Test(
        "Requires a host for network schemes",
        arguments: ["https:///video", "ftp:/file", "rtmp://", "rtsp:path"]
    )
    @MainActor
    func rejectsMissingNetworkHost(_ value: String) throws {
        let failure = try #require(
            try failure(MPVProcessManager.validatedTarget(value))
        )
        #expect(failure.title == "Invalid URL")
        #expect(failure.message == "The URL is missing a valid host name.")
    }

    @Test("Rejects empty input before URL classification")
    @MainActor
    func rejectsEmptyInput() throws {
        let failure = try #require(
            try failure(MPVProcessManager.validatedTarget(" \n\t "))
        )
        #expect(failure.title == "Nothing to open")
    }

    @Test("Anchors existing relative targets without resolving symlinks")
    func anchorsRelativeTarget() throws {
        let target = try MPVProcessManager.validatedTarget("./README.md").get()
        #expect(target.original == "./README.md")
        #expect(target.resolved == FileManager.default.currentDirectoryPath + "/./README.md")
    }

    @Test("Rejects raw and decoded null characters", arguments: ["https://example.com/a\0b", "file:///tmp/a%00b", "FILE:///tmp/a%00b", "/tmp/a\0b"])
    func rejectsNulls(_ value: String) {
        guard case .failure(let failure) = MPVProcessManager.validatedTarget(value) else {
            Issue.record("Accepted a null character"); return
        }
        #expect(failure.title == "Invalid item")
    }

    @MainActor
    private func success(
        _ result: Result<
            MPVProcessManager.ValidatedTarget,
            MPVLaunchFailure
        >
    ) throws -> MPVProcessManager.ValidatedTarget? {
        guard case .success(let value) = result else { return nil }
        return value
    }

    @MainActor
    private func failure(
        _ result: Result<
            MPVProcessManager.ValidatedTarget,
            MPVLaunchFailure
        >
    ) throws -> MPVLaunchFailure? {
        guard case .failure(let value) = result else { return nil }
        return value
    }
}
