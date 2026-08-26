import Foundation
import Testing
@testable import MPVLauncher

@Suite("Reopen Last persistence")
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

        #expect(fixture.store.lastLaunchTargets == [
            "/tmp/one.mp4",
            "https://example.com/video?token=private"
        ])
        #expect(fixture.store.canReopenLastLaunch)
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
            fixture.store.lastLaunchTargets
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

        #expect(fixture.store.lastLaunchTargets == ["/tmp/legacy.mp4"])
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
        #expect(fixture.store.lastLaunchTargets == ["test:legacy"])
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

        #expect(fixture.store.lastLaunchTargets.isEmpty)
        #expect(!fixture.store.canReopenLastLaunch)
        #expect(fixture.defaults.object(
            forKey: MPVLaunchPersistence.recentLaunchesKey
        ) == nil)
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
