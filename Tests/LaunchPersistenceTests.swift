import Foundation
import Testing
@testable import MPVLauncher

@Suite("Recently Opened persistence")
struct LaunchPersistenceTests {
    @Test("Stores and reads the complete current target array")
    @MainActor
    func storesCurrentTargets() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        fixture.store.store([
            "/tmp/one.mp4",
            "https://example.com/video?token=private"
        ])

        #expect(fixture.store.recentLaunches.first?.targets == [
            "/tmp/one.mp4",
            "https://example.com/video?token=private"
        ])
        #expect(fixture.store.recentLaunches == [
            .init(targets: [
                "/tmp/one.mp4",
                "https://example.com/video?token=private"
            ])
        ])
    }

    @Test("Filters empty current entries without falling back to legacy data")
    @MainActor
    func currentFormatTakesPrecedence() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(
            ["", "https://example.com/current"],
            forKey: MPVLaunchPersistence.lastTargetsKey
        )
        fixture.defaults.set(
            "https://example.com/legacy",
            forKey: MPVLaunchPersistence.lastTargetKey
        )

        #expect(
            fixture.store.recentLaunches.first?.targets
                == ["https://example.com/current"]
        )
    }

    @Test("Reads the legacy single-target format")
    @MainActor
    func readsLegacyTarget() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(
            "/tmp/legacy.mp4",
            forKey: MPVLaunchPersistence.lastTargetKey
        )

        #expect(fixture.store.recentLaunches.first?.targets == ["/tmp/legacy.mp4"])
    }

    @Test("Storing current targets removes legacy data")
    @MainActor
    func storeRemovesLegacyTarget() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(
            "/tmp/legacy.mp4",
            forKey: MPVLaunchPersistence.lastTargetKey
        )

        fixture.store.store(["/tmp/current.mp4"])

        #expect(fixture.defaults.object(
            forKey: MPVLaunchPersistence.lastTargetKey
        ) == nil)
        #expect(fixture.defaults.object(
            forKey: MPVLaunchPersistence.lastTargetsKey
        ) == nil)
    }

    @Test("Stores newest first, deduplicates batches, and preserves target order")
    @MainActor
    func storesBoundedDeduplicatedHistory() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        fixture.store.store(["test:first", "test:second"])
        fixture.store.store(["test:other"])
        fixture.store.store(["test:first", "test:second"])

        #expect(fixture.store.recentLaunches == [
            .init(targets: ["test:first", "test:second"]),
            .init(targets: ["test:other"])
        ])
    }

    @Test("Keeps only the ten newest batches")
    @MainActor
    func boundsHistory() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        for index in 0..<12 {
            fixture.store.store(["test:\(index)"])
        }

        #expect(fixture.store.recentLaunches.map(\.targets) ==
            (2..<12).reversed().map { ["test:\($0)"] }
        )
    }

    @Test("Sanitizes empty and duplicate decoded batches")
    @MainActor
    func sanitizesDecodedHistory() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let launches: [MPVLaunchPersistence.RecentLaunch] = [
            .init(targets: ["", "test:one"]),
            .init(targets: []),
            .init(targets: ["test:one"]),
            .init(targets: ["test:two"])
        ]
        fixture.defaults.set(
            try PropertyListEncoder().encode(launches),
            forKey: MPVLaunchPersistence.recentLaunchesKey
        )

        #expect(fixture.store.recentLaunches == [
            .init(targets: ["test:one"]),
            .init(targets: ["test:two"])
        ])
    }

    @Test("Falls back to legacy data when recent history is corrupt")
    @MainActor
    func corruptHistoryFallsBackToLegacy() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(
            Data("not a property list".utf8),
            forKey: MPVLaunchPersistence.recentLaunchesKey
        )
        fixture.defaults.set(
            ["test:legacy"],
            forKey: MPVLaunchPersistence.lastTargetsKey
        )

        #expect(fixture.store.recentLaunches == [
            .init(targets: ["test:legacy"])
        ])
    }

    @Test("Removes one batch and migrates legacy storage")
    @MainActor
    func removesIndividualBatch() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(
            ["test:legacy"],
            forKey: MPVLaunchPersistence.lastTargetsKey
        )
        fixture.store.store(["test:new"])

        fixture.store.remove(.init(targets: ["test:new"]))

        #expect(fixture.store.recentLaunches == [
            .init(targets: ["test:legacy"])
        ])
        #expect(fixture.store.recentLaunches.first?.targets == ["test:legacy"])
    }

    @Test("Clearing removes both persistence formats")
    @MainActor
    func clearsBothFormats() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(
            ["/tmp/current.mp4"],
            forKey: MPVLaunchPersistence.lastTargetsKey
        )
        fixture.defaults.set(
            "/tmp/legacy.mp4",
            forKey: MPVLaunchPersistence.lastTargetKey
        )
        fixture.store.store(["test:recent"])

        fixture.store.clear()

        #expect(fixture.store.recentLaunches.isEmpty)
        #expect(fixture.defaults.object(
            forKey: MPVLaunchPersistence.recentLaunchesKey
        ) == nil)
    }

    @Test("Optional titles round trip without changing target identity")
    @MainActor
    func titlePersistenceAndIdentity() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.store.store(["test:one"], title: "First Title")
        fixture.store.store(["test:two"], title: "Other Title")
        fixture.store.store(["test:one"], title: "Updated Title")
        #expect(fixture.store.recentLaunches.count == 2)
        #expect(fixture.store.recentLaunches.first?.title == "Updated Title")
        fixture.store.store(["test:one"])
        #expect(fixture.store.recentLaunches.first?.title == "Updated Title")
        fixture.store.remove(.init(targets: ["test:one"], title: "Stale Title"))
        #expect(fixture.store.recentLaunches.map(\.targets) == [["test:two"]])
    }

    @Test("Old entries and malformed optional titles remain readable")
    @MainActor
    func readsOptionalMetadata() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let entries: [[String: Any]] = [
            ["targets": ["test:old"]],
            ["targets": ["test:malformed"], "title": 42],
            ["targets": ["test:private"], "title": "https://user:password@example.com/?secret=1"]
        ]
        fixture.defaults.set(
            try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0),
            forKey: MPVLaunchPersistence.recentLaunchesKey
        )
        #expect(fixture.store.recentLaunches.map(\.targets) == entries.map { $0["targets"] as! [String] })
        #expect(fixture.store.recentLaunches.allSatisfy { $0.title == nil })
    }

    @Test("Malformed batches do not hide or narrow valid playlists")
    @MainActor
    func recoversIndependentBatches() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let entries: [Any] = [
            ["targets": ["test:one", "test:two"]],
            ["targets": 42], "broken", ["title": "No targets"],
            ["targets": ["test:partial", ""]],
            ["targets": ["test:last"]]
        ]
        fixture.defaults.set(
            try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0),
            forKey: MPVLaunchPersistence.recentLaunchesKey
        )
        #expect(fixture.store.recentLaunches.map(\.targets) == [["test:one", "test:two"], ["test:last"]])
    }

    @MainActor
    private struct Fixture {
        let suiteName: String
        let defaults: UserDefaults
        let store: MPVLaunchPersistence

        init() throws {
            suiteName = "MPVLauncherTests.\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suiteName))
            defaults.removePersistentDomain(forName: suiteName)
            store = MPVLaunchPersistence(defaults: defaults)
        }

        func cleanup() {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }
}
