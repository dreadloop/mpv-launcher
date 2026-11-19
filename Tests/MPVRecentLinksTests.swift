import Darwin
import Foundation
import Testing
@testable import MPVLauncher

@Suite("Dock menu URL links")
struct MPVRecentLinksTests {
    private let url = "https://user:password@example.com/watch?token=secret"

    @Test("Filenames display the label in the Dock", arguments: [
        ("Show - S01E02 - Who Are You?", "Show - S01E02 - Who Are You?"),
        ("example.com/watch/abc", "example.com:watch:abc"),
        ("Dune: Part Two", "Dune\u{A789} Part Two"),
        (".Hidden Name", "\u{2024}Hidden Name"),
        ("   ", "Link")
    ])
    func filenames(_ label: String, _ expected: String) {
        #expect(MPVRecentLinks.filename(for: label) == expected)
    }

    @Test("Long labels fit the menu and keep an episode code")
    func longLabels() {
        let episode = MPVRecentLinks.filename(for: String(repeating: "Show ", count: 20)
            + "- S03E03 - " + String(repeating: "Name ", count: 20))
        #expect(episode.count <= 64)
        #expect(episode.contains("… - S03E03 - "))
        #expect(episode.hasSuffix("…"))
        let movie = MPVRecentLinks.filename(for: String(repeating: "a", count: 40) + String(repeating: "b", count: 40))
        #expect(movie.count <= 64)
        #expect(movie.hasPrefix("aaa") && movie.hasSuffix("bbb") && movie.contains("…"))
        #expect(MPVRecentLinks.filename(for: String(repeating: "👩‍👩‍👧‍👦", count: 64)).utf8.count <= 255)
    }

    @Test("Links are private shortcuts that open as their exact URL")
    func writesPrivateShortcut() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let file = try #require(fixture.links.write(url: url, label: "Named: Video", renaming: false))

        #expect(file.lastPathComponent == "Named\u{A789} Video")
        #expect(fixture.links.files() == [file.path])
        #expect(try mode(of: file) == 0o600)
        #expect(try mode(of: file.deletingLastPathComponent()) == 0o700)
        #expect(try mode(of: fixture.links.root) == 0o700)
        let values = try fixture.links.root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)

        let target = try MPVProcessManager.validatedTarget(file.path, recentLinks: fixture.links).get()
        #expect(target.resolved == url)
        // A rebuild can rename or delete the link before Retry.
        #expect(target.original == url)
    }

    @Test("A Dock link keeps a URL scheme that .webloc files may not use")
    func dockLinkKeepsAnyScheme() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let custom = "smb://server/share/video.mkv"
        let file = try #require(fixture.links.write(url: custom, label: "Share", renaming: false))

        let target = try MPVProcessManager.validatedTarget(file.path, recentLinks: fixture.links).get()
        #expect(target.resolved == custom)
    }

    @Test("Only files directly inside a link folder are treated as shortcuts")
    func ownership() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let file = try #require(fixture.links.write(url: url, label: "Video", renaming: false))
        let folder = file.deletingLastPathComponent()

        #expect(fixture.links.owns(file.path))
        #expect(!fixture.links.owns(folder.path))
        #expect(!fixture.links.owns(folder.appendingPathComponent("nested/Video").path))
        #expect(!fixture.links.owns(fixture.links.root.appendingPathComponent("short/Video").path))
        #expect(!fixture.links.owns("/tmp/Video"))
    }

    @Test("A shortcut outside the link folder needs its extension")
    func extensionlessFileElsewhere() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let outside = fixture.base.appendingPathComponent("Plain File")
        try Data("not media".utf8).write(to: outside)

        let target = try MPVProcessManager.validatedTarget(outside.path, recentLinks: fixture.links).get()
        #expect(target.resolved == outside.path)
    }

    @Test("Adding keeps a link's file, and rebuilding applies the current label")
    func renaming() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let original = try #require(fixture.links.write(url: url, label: "Old", renaming: false))

        #expect(fixture.links.write(url: url, label: "New", renaming: false) == original)
        let renamed = try #require(fixture.links.write(url: url, label: "New", renaming: true))
        #expect(renamed.lastPathComponent == "New")
        #expect(fixture.links.files() == [renamed.path])
    }

    @Test("Expected files detect stale links, and pruning removes them")
    func pruning() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let kept = try #require(fixture.links.write(url: url, label: "Kept", renaming: false))
        let old = try #require(fixture.links.write(url: "https://example.com/old", label: "Old", renaming: false))
        let expected = fixture.links.expectedFiles(for: [
            .file(URL(fileURLWithPath: "/media/one.mp4")), .link(url: url, label: "Kept")
        ])
        #expect(expected == [kept.path])
        #expect(fixture.links.files() != expected)

        fixture.links.prune(keeping: expected)

        #expect(fixture.links.files() == expected)
        #expect(!FileManager.default.fileExists(atPath: old.deletingLastPathComponent().path))
        fixture.links.prune(keeping: [])
        #expect(!FileManager.default.fileExists(atPath: fixture.links.root.path))
    }

    @Test("A replaced link folder is refused")
    func rejectsSymlinkedRoot() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let elsewhere = fixture.base.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fixture.links.root, withDestinationURL: elsewhere)

        #expect(fixture.links.write(url: url, label: "Video", renaming: false) == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    @Test("Cleanup never follows a replaced link folder")
    func cleanupIgnoresSymlinkedRoot() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let digest = String(repeating: "a", count: 64)
        let keptFile = fixture.base.appendingPathComponent("elsewhere/\(digest)/Keep")
        try FileManager.default.createDirectory(at: keptFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: keptFile)
        try FileManager.default.createSymbolicLink(at: fixture.links.root,
            withDestinationURL: fixture.base.appendingPathComponent("elsewhere"))

        #expect(fixture.links.files().isEmpty)
        fixture.links.prune(keeping: [])

        #expect(FileManager.default.fileExists(atPath: keptFile.path))
    }

    @Test("Cleanup leaves anything that isn't a link alone")
    func cleanupIgnoresForeignItems() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let link = try #require(fixture.links.write(url: url, label: "Video", renaming: false))
        let foreign = fixture.links.root.appendingPathComponent("My Folder/Keep")
        try FileManager.default.createDirectory(at: foreign.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: foreign)
        let outside = fixture.base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let outsideFile = outside.appendingPathComponent("Keep")
        try Data("mine".utf8).write(to: outsideFile)
        try FileManager.default.createSymbolicLink(
            at: fixture.links.root.appendingPathComponent(String(repeating: "b", count: 64)),
            withDestinationURL: outside
        )

        #expect(fixture.links.files() == [link.path])
        fixture.links.prune(keeping: [])

        #expect(!FileManager.default.fileExists(atPath: link.path))
        #expect(FileManager.default.fileExists(atPath: foreign.path))
        #expect(FileManager.default.fileExists(atPath: outsideFile.path))
    }

    @Test("Stray files in a link folder are not reused as the link")
    func ignoresStrayFiles() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let link = try #require(fixture.links.write(url: url, label: "Video", renaming: false))
        try Data().write(to: link.deletingLastPathComponent().appendingPathComponent(".DS_Store"))

        #expect(fixture.links.write(url: url, label: "Video", renaming: false) == link)
        #expect(fixture.links.files() == [link.path])
    }

    @Test("Link folders must be named by a lowercase digest")
    func ownershipRequiresDigest() {
        let links = MPVRecentLinks(root: URL(fileURLWithPath: "/tmp/Links.noindex"))
        #expect(links.owns("/tmp/Links.noindex/\(String(repeating: "a", count: 64))/Video"))
        #expect(!links.owns("/tmp/Links.noindex/\(String(repeating: "x", count: 64))/Video"))
        #expect(!links.owns("/tmp/Links.noindex/\(String(repeating: "A", count: 64))/Video"))
    }

    @Test("A rebuild is needed when link files or Dock entries are out of step")
    func rebuildDecision() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let documents: [MPVRecentDocument] = [.link(url: url, label: "Video")]
        let file = try #require(fixture.links.write(url: url, label: "Video", renaming: false))

        #expect(!fixture.links.needsRebuild(for: documents, listedPaths: [file.path, "/media/one.mp4"]))
        #expect(fixture.links.needsRebuild(for: documents, listedPaths: []))
        #expect(fixture.links.needsRebuild(for: [.link(url: url, label: "New")], listedPaths: [file.path]))
        #expect(fixture.links.needsRebuild(for: [], listedPaths: [file.path]))
    }

    private func mode(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attributes[.posixPermissions] as? Int)
    }

    private struct Fixture {
        let base: URL
        let links: MPVRecentLinks

        init() throws {
            base = FileManager.default.temporaryDirectory
                .appendingPathComponent("MPVRecentLinksTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            links = MPVRecentLinks(root: base.appendingPathComponent("Links.noindex", isDirectory: true))
        }

        func cleanup() { try? FileManager.default.removeItem(at: base) }
    }
}
