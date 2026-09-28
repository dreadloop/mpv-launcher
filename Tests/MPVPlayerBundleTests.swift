import Darwin
import Foundation
import Testing
@testable import MPVLauncher

@Suite("MPV player identity bundle")
struct MPVPlayerBundleTests {
    @Test("Default storage locations are distinct siblings in Application Support")
    func defaultStorageShape() throws {
        let roots = MPVPlayerBundle.defaultRoots
        #expect(roots.count == 2)
        let primary = try #require(roots.first)
        let secondary = try #require(roots.last)
        #expect(primary == MPVPlayerBundle.defaultRoot)
        #expect(primary.lastPathComponent == "MPV Launcher Players")
        #expect(secondary.lastPathComponent == "MPV Launcher Recovery Players")
        #expect(primary.deletingLastPathComponent() == secondary.deletingLastPathComponent())
        #expect(primary.deletingLastPathComponent().lastPathComponent == "Application Support")
        #expect(primary != secondary)
    }

    @Test("A freshly published verification failure stops the root without churn")
    func freshVerificationFailure() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let root = directory.appendingPathComponent("Players")
        let installed = URL(fileURLWithPath: "/usr/bin/true")
        var verifiedSlots: [URL] = []
        do {
            _ = try MPVPlayerBundle.prepare(for: installed, root: root) { slot, _ in
                verifiedSlots.append(slot)
                // Exercise a real corrupt plist after publication, without races.
                try Data("broken".utf8).write(to: slot.appendingPathComponent("mpv.app/Contents/Info.plist"))
                throw POSIXError(.EIO)
            }
            Issue.record("Expected preparation failure")
        } catch let error as MPVPlayerBundle.PreparationFailure {
            #expect(error.attempts.count == 1)
            #expect(error.attempts.first?.location == verifiedSlots.first)
        }
        #expect(verifiedSlots.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
        // A subsequent call can still bypass that damaged slot normally.
        let recovered = try MPVPlayerBundle.executable(for: installed, root: root)
        #expect(recovered.path.contains("-recovery-1/"))
    }

    @Test("Exhausted roots retain causes but render compact, relevant guidance")
    func compactDiagnostics() {
        let roots = [URL(fileURLWithPath: "/fixture/Primary"), URL(fileURLWithPath: "/fixture/Secondary")]
        let failure = MPVPlayerBundle.PreparationFailure(attempts: roots.map { root in
            .init(location: root, cause: MPVPlayerBundle.PreparationFailure(attempts: (0...32).map { index in
                .init(location: root.appendingPathComponent("slot-\(index)"), cause: POSIXError(.EACCES))
            }))
        })
        let message = failure.localizedDescription
        #expect(message.contains(roots[0].path))
        #expect(message.contains(roots[1].path))
        #expect(message.contains("30 additional unusable locations"))
        #expect(message.utf8.count < 2000)
        #expect(message.components(separatedBy: failure.recoverySuggestion).count == 2)
        #expect(!message.contains("cleanup"))
        #expect((failure.attempts[0].cause as? MPVPlayerBundle.PreparationFailure)?.attempts.count == 33)
        let fullDisk = MPVPlayerBundle.PreparationFailure(attempts: [.init(location: roots[0], cause: POSIXError(.ENOSPC))])
        #expect(fullDisk.recoverySuggestion.contains("Free disk space"))
        #expect(!fullDisk.recoverySuggestion.contains("cleanup"))
    }

    @Test("Slot identity includes deterministic metadata and the installed path")
    func metadataFingerprint() throws {
        let a = ["CFBundleName": "mpv", "CFBundleExecutable": "mpv"]
        let reordered = ["CFBundleExecutable": "mpv", "CFBundleName": "mpv"]
        let original = try MPVPlayerBundle.slotName(executablePath: "/bin/mpv", metadata: a)
        #expect(try MPVPlayerBundle.slotName(executablePath: "/bin/mpv", metadata: reordered) == original)
        #expect(try MPVPlayerBundle.slotName(executablePath: "/other/mpv", metadata: a) != original)
        var changed = a
        changed["CFBundleName"] = "Updated mpv"
        #expect(try MPVPlayerBundle.slotName(executablePath: "/bin/mpv", metadata: changed) != original)
    }

    @Test("Rejects modified metadata without overwriting it")
    func rejectsModifiedMetadata() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let root = directory.appendingPathComponent("Players")
        let installed = URL(fileURLWithPath: "/usr/bin/true")
        let executable = try MPVPlayerBundle.executable(for: installed, root: root)
        let info = executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Info.plist")
        let changed = try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Unexpected"],
            format: .xml, options: 0)
        try changed.write(to: info)
        #expect(try MPVPlayerBundle.executable(for: installed, root: root) != executable)
        #expect(try Data(contentsOf: info) == changed)
    }

    @Test("Rejects missing, non-executable, and directory targets accurately",
          arguments: ["missing", "permissions", "directory"])
    func invalidExecutable(kind: String) throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let target = directory.appendingPathComponent("mpv")
        if kind == "permissions" {
            try Data("fixture".utf8).write(to: target)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        } else if kind == "directory" {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        }
        do {
            _ = try MPVPlayerBundle.executable(for: target, root: directory.appendingPathComponent("Players"))
            Issue.record("Invalid executable was accepted")
        } catch {
            let message = error.localizedDescription
            #expect(message.contains(target.path))
            #expect(!message.contains("remove"))
            if kind == "permissions" { #expect(message.contains("executable permission")) }
            if kind == "directory" { #expect(message.contains("not a regular file")) }
            if kind == "missing" { #expect(message.contains("No such file")) }
        }
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("Players").path))
    }

    @Test("Reuses a separate mpv bundle linked to the installed executable")
    func createsAndReuses() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let root = directory.appendingPathComponent("Players")
        let installed = URL(fileURLWithPath: "/usr/bin/true")
        let executable = try MPVPlayerBundle.executable(for: installed, root: root)
        let infoURL = executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Info.plist")
        // A fixed historical timestamp catches in-place rewrites without sleeps;
        // inode identity also catches atomic replacement with identical contents.
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_000_000_000)],
            ofItemAtPath: infoURL.path
        )
        let before = try FileManager.default.attributesOfItem(atPath: infoURL.path)
        #expect(try MPVPlayerBundle.executable(for: installed, root: root) == executable)
        let after = try FileManager.default.attributesOfItem(atPath: infoURL.path)
        #expect(before[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber)
        #expect(before[.modificationDate] as? Date == after[.modificationDate] as? Date)
        #expect(executable.resolvingSymlinksInPath() == installed.resolvingSymlinksInPath())
        let bundle = try #require(Bundle(url: executable.deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()))
        #expect(bundle.object(forInfoDictionaryKey: "CFBundleName") as? String == "mpv")
        #expect(bundle.bundleIdentifier == "com.user.mpvlauncher.player")
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 1)
    }

    @Test("Keeps the package manager symlink so upgrades remain usable")
    func packageUpgrade() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let installed = directory.appendingPathComponent("installed-mpv")
        let manager = FileManager.default
        try manager.createSymbolicLink(atPath: installed.path, withDestinationPath: "/usr/bin/true")
        let root = directory.appendingPathComponent("Players")
        let executable = try MPVPlayerBundle.executable(for: installed, root: root)
        try manager.removeItem(at: installed)
        try manager.createSymbolicLink(atPath: installed.path, withDestinationPath: "/usr/bin/false")
        #expect(try MPVPlayerBundle.executable(for: installed, root: root) == executable)
        #expect(executable.resolvingSymlinksInPath().path == "/usr/bin/false")
    }

    @Test("Rejects a replaced player link without modifying it")
    func rejectsChangedExecutable() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let root = directory.appendingPathComponent("Players")
        let installed = URL(fileURLWithPath: "/usr/bin/true")
        let executable = try MPVPlayerBundle.executable(for: installed, root: root)
        try FileManager.default.removeItem(at: executable)
        try FileManager.default.createSymbolicLink(atPath: executable.path, withDestinationPath: "/usr/bin/false")
        #expect(try MPVPlayerBundle.executable(for: installed, root: root) != executable)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: executable.path) == "/usr/bin/false")
    }

    @Test("Rejects shared or symlinked bundle storage", arguments: [true, false])
    func rejectsUnsafeRoot(symlink: Bool) throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let root = directory.appendingPathComponent("Players")
        if symlink {
            try FileManager.default.createSymbolicLink(at: root, withDestinationURL: directory)
        } else {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: root.path)
        }
        #expect(throws: (any Error).self) {
            try MPVPlayerBundle.executable(for: URL(fileURLWithPath: "/usr/bin/true"), root: root)
        }
    }

    @Test("Concurrent preparation publishes one complete reusable bundle")
    func concurrentPreparation() async throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let root = directory.appendingPathComponent("Players")
        let damaged = try MPVPlayerBundle.executable(for: URL(fileURLWithPath: "/usr/bin/true"), root: root)
        try FileManager.default.removeItem(at: damaged)
        let results = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    try MPVPlayerBundle.executable(for: URL(fileURLWithPath: "/usr/bin/true"), root: root)
                }
            }
            var results: [URL] = []
            for try await url in group { results.append(url) }
            return results
        }
        #expect(Set(results).count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
    }

    @Test("Recovers occupied slots without changing them", arguments: ["missing", "permissions", "file", "dangling"])
    func recovery(kind: String) throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let root = directory.appendingPathComponent("Players")
        let installed = URL(fileURLWithPath: "/usr/bin/true")
        let original = try MPVPlayerBundle.executable(for: installed, root: root)
        let slot = original.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let manager = FileManager.default
        if kind == "missing" { try manager.removeItem(at: original) }
        if kind == "permissions" {
            try manager.setAttributes([.posixPermissions: 0o777], ofItemAtPath: slot.path)
        }
        if kind == "file" || kind == "dangling" {
            try manager.removeItem(at: slot)
            if kind == "file" { try Data("preserve".utf8).write(to: slot) }
            else { try manager.createSymbolicLink(atPath: slot.path, withDestinationPath: "/nonexistent-mpvl") }
        }
        let recovered = try MPVPlayerBundle.executable(for: installed, root: root)
        #expect(recovered.path.contains("-recovery-1/"))
        let info = recovered.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Info.plist")
        let before = try manager.attributesOfItem(atPath: info.path)
        #expect(try MPVPlayerBundle.executable(for: installed, root: root) == recovered)
        let after = try manager.attributesOfItem(atPath: info.path)
        #expect(before[.systemFileNumber] as? NSNumber == after[.systemFileNumber] as? NSNumber)
        #expect(before[.modificationDate] as? Date == after[.modificationDate] as? Date)
        #expect(try manager.contentsOfDirectory(atPath: root.path).count == 2)
        #expect(try manager.destinationOfSymbolicLink(atPath: recovered.path) == installed.path)
        if kind == "file" { #expect(try Data(contentsOf: slot) == Data("preserve".utf8)) }
        if kind == "dangling" { #expect(try manager.destinationOfSymbolicLink(atPath: slot.path) == "/nonexistent-mpvl") }
        if kind == "missing" { #expect(!manager.fileExists(atPath: original.path)) }
        if kind == "permissions" {
            #expect(try manager.attributesOfItem(atPath: slot.path)[.posixPermissions] as? NSNumber == 0o777)
        }
    }

    @Test("Ordered roots recover from blocked or exhausted storage", arguments: [false, true])
    func secondary(exhausted: Bool) throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let first = directory.appendingPathComponent("First")
        let second = directory.appendingPathComponent("Second")
        let installed = URL(fileURLWithPath: "/usr/bin/true")
        if exhausted {
            for _ in 0...32 {
                let executable = try MPVPlayerBundle.executable(for: installed, root: first)
                try FileManager.default.removeItem(at: executable)
            }
        } else { try Data("blocked".utf8).write(to: first) }
        let recovered = try MPVPlayerBundle.executable(for: installed, roots: [first, second])
        #expect(recovered.path.hasPrefix(second.path + "/"))
        #expect(try MPVPlayerBundle.executable(for: installed, roots: [first, second]) == recovered)
        #expect(throws: MPVPlayerBundle.PreparationFailure.self) {
            try MPVPlayerBundle.executable(for: installed, roots: [])
        }
        do {
            _ = try MPVPlayerBundle.executable(for: installed, roots: [first, second.appendingPathComponent("mpv.app/invalid")])
            Issue.record("Expected both roots to fail")
        } catch {
            #expect(error.localizedDescription.contains(first.path))
            #expect(error.localizedDescription.contains(second.path))
        }
    }

}
