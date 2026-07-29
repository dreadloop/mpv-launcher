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

        fixture.store.clear()

        #expect(fixture.store.lastLaunchTargets.isEmpty)
        #expect(!fixture.store.canReopenLastLaunch)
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
