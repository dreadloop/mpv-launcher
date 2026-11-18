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

    @Test("Ignores obsolete keys when current history is absent or corrupt", arguments: [false, true])
    @MainActor
    func ignoresObsoleteKeys(_ corrupt: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set(["test:old-batch"], forKey: "lastMPVLaunchTargets")
        fixture.defaults.set("test:old-single", forKey: "lastMPVLaunchTarget")
        if corrupt {
            fixture.defaults.set(Data("not a property list".utf8),
                forKey: MPVLaunchPersistence.recentLaunchesKey)
        }
        #expect(fixture.store.recentLaunches.isEmpty)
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

    @Test("Keeps only the 25 newest batches")
    @MainActor
    func boundsHistory() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }

        for index in 0..<27 {
            fixture.store.store(["test:\(index)"])
        }

        #expect(fixture.store.recentLaunches.map(\.targets) ==
            (2..<27).reversed().map { ["test:\($0)"] }
        )
    }

    @Test("Reading stored history keeps only the 25 newest batches")
    @MainActor
    func boundsDecodedHistory() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let launches = (0..<27).reversed().map {
            MPVLaunchPersistence.RecentLaunch(targets: ["test:\($0)"])
        }
        let data = try PropertyListEncoder().encode(launches)
        fixture.defaults.set(data, forKey: MPVLaunchPersistence.recentLaunchesKey)

        #expect(fixture.store.recentLaunches == Array(launches.prefix(25)))
        #expect(fixture.defaults.data(forKey: MPVLaunchPersistence.recentLaunchesKey) == data)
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

    @Test("Removal and clearing operate on current batches")
    @MainActor
    func removesAndClearsHistory() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.store.store(["test:one", "test:two"])
        fixture.store.store(["test:new"])
        fixture.store.remove(.init(targets: ["test:new"]))
        #expect(fixture.store.recentLaunches == [.init(targets: ["test:one", "test:two"])])
        fixture.store.clear()
        #expect(fixture.store.recentLaunches.isEmpty)
        #expect(fixture.defaults.object(forKey: MPVLaunchPersistence.recentLaunchesKey) == nil)
    }

    @Test("An accepted batch adds its files and URLs, first item first")
    @MainActor
    func addsAcceptedItemsToRecentDocuments() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.store.store([
            "/media/one.mp4",
            "https://example.com/video?token=private",
            "file:///media/two.mp4",
            "/media/one.mp4"
        ])

        #expect(fixture.documents.added == [[
            .file(URL(fileURLWithPath: "/media/one.mp4")),
            .link(url: "https://example.com/video?token=private", label: "example.com/video"),
            .file(URL(fileURLWithPath: "/media/two.mp4"))
        ]])
        #expect(fixture.documents.replaced.isEmpty)
    }

    @Test("A single URL uses its row title, and batch URLs use their own labels")
    @MainActor
    func labelsRecentLinks() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.store.store(["https://example.com/one"], titleSources: .init(mediaTitle: "Named Video"))
        fixture.store.store(["https://example.com/a", "https://example.com/b"],
            titleSources: .init(mediaTitle: "Accepted Item"))

        #expect(fixture.documents.added == [
            [.link(url: "https://example.com/one", label: "Named Video")],
            [.link(url: "https://example.com/a", label: "example.com/a"),
             .link(url: "https://example.com/b", label: "example.com/b")]
        ])
    }

    @Test("Removing a batch rebuilds recent documents from remaining history")
    @MainActor
    func removalRebuildsRecentDocuments() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.store.store(["/media/old.mp4", "/media/shared.mp4"])
        fixture.store.store(["https://example.com/video"])
        fixture.store.store(["/media/shared.mp4", "/media/new.mp4"])
        fixture.store.store(["https://example.com/removed"])

        fixture.store.remove(.init(targets: ["https://example.com/removed"]))

        #expect(fixture.documents.replaced == [[
            .file(URL(fileURLWithPath: "/media/shared.mp4")),
            .file(URL(fileURLWithPath: "/media/new.mp4")),
            .link(url: "https://example.com/video", label: "example.com/video"),
            .file(URL(fileURLWithPath: "/media/old.mp4"))
        ]])
    }

    @Test("Removing an item with no Dock entry leaves recent documents alone")
    @MainActor
    func unlistedRemovalKeepsRecentDocuments() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.store.store(["/media/one.mp4"])
        fixture.store.store(["relative/item.mp4"])

        fixture.store.remove(.init(targets: ["relative/item.mp4"]))

        #expect(fixture.documents.replaced.isEmpty)
    }

    @Test("Clearing history empties recent documents")
    @MainActor
    func clearingEmptiesRecentDocuments() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.store.store(["/media/one.mp4"])

        fixture.store.clear()

        #expect(fixture.documents.replaced == [[]])
    }

    @Test("Reconciling offers the complete history")
    @MainActor
    func reconcilesRecentDocuments() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.store.store(["https://example.com/old"])
        fixture.store.store(["/media/new.mp4"])

        fixture.store.reconcileRecentDocuments()

        #expect(fixture.documents.reconciled == [[
            .file(URL(fileURLWithPath: "/media/new.mp4")),
            .link(url: "https://example.com/old", label: "example.com/old")
        ]])
    }

    @Test("Clearing purges obsolete private targets without reading or migrating them", arguments: [false, true])
    @MainActor
    func clearsObsoletePrivateTargets(_ hasCurrentHistory: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.defaults.set("https://example.com/old?token=private", forKey: "lastMPVLaunchTarget")
        fixture.defaults.set(["/private/old.mkv"], forKey: "lastMPVLaunchTargets")
        fixture.defaults.set("unchanged", forKey: "unrelatedSetting")
        if hasCurrentHistory { fixture.store.store(["test:current"]) }
        #expect(fixture.store.recentLaunches.map(\.targets) == (hasCurrentHistory ? [["test:current"]] : []))
        #expect(fixture.defaults.string(forKey: "lastMPVLaunchTarget") != nil)
        #expect(fixture.defaults.stringArray(forKey: "lastMPVLaunchTargets") != nil)
        fixture.store.clear()
        fixture.store.clear()
        #expect(fixture.store.recentLaunches.isEmpty)
        #expect(fixture.defaults.object(forKey: MPVLaunchPersistence.recentLaunchesKey) == nil)
        #expect(fixture.defaults.object(forKey: "lastMPVLaunchTarget") == nil)
        #expect(fixture.defaults.object(forKey: "lastMPVLaunchTargets") == nil)
        #expect(fixture.defaults.string(forKey: "unrelatedSetting") == "unchanged")
    }

    @Test("Title sources round trip without changing target identity")
    @MainActor
    func sourcePersistenceAndIdentity() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.store.store(["test:one"], titleSources: .init(mediaTitle: "First Title"))
        fixture.store.store(["test:two"], titleSources: .init(mediaTitle: "Other Title"))
        fixture.store.store(["test:one"], titleSources: .init(mediaTitle: "Updated Title"))
        #expect(fixture.store.recentLaunches.count == 2)
        #expect(fixture.store.recentLaunches.first?.displayTitle == "Updated Title")
        fixture.store.store(["test:one"])
        #expect(fixture.store.recentLaunches.first?.displayTitle == "Updated Title")
        fixture.store.remove(.init(targets: ["test:one"], titleSources: .init(mediaTitle: "Stale Title")))
        #expect(fixture.store.recentLaunches.map(\.targets) == [["test:two"]])
    }

    @Test("Removed title fields do not affect labels, targets, or order")
    @MainActor
    func ignoresRemovedTitleField() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let entries: [[String: Any]] = [
            ["targets": ["https://example.com/opaque"], "title": "Old Movie Title"],
            ["targets": ["/tmp/Example.Show.S01E30.mkv"], "title": "Wrong Show"],
            ["targets": ["test:current"], "title": "Old Title",
                "titleSources": ["mediaTitle": "Current Title"]],
            ["targets": ["test:malformed"], "title": 42]
        ]
        let originalData = try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0)
        fixture.defaults.set(originalData, forKey: MPVLaunchPersistence.recentLaunchesKey)
        let launches = fixture.store.recentLaunches
        #expect(launches.map(\.targets) == entries.map { $0["targets"] as! [String] })
        #expect(launches.map(\.displayTitle) == [nil, "Example Show - S01E30", "Current Title", nil])
        #expect(fixture.defaults.data(forKey: MPVLaunchPersistence.recentLaunchesKey) == originalData)
    }

    @Test("New records encode only targets and optional title sources")
    @MainActor
    func encodesCurrentFieldsOnly() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        fixture.store.store(["test:one"], titleSources: .init(mediaTitle: "Movie"))
        fixture.store.store(["test:two"])
        let data = try #require(fixture.defaults.data(forKey: MPVLaunchPersistence.recentLaunchesKey))
        let records = try #require(PropertyListSerialization.propertyList(from: data, format: nil)
            as? [[String: Any]])
        #expect(Set(records[0].keys) == ["targets"])
        #expect(Set(records[1].keys) == ["targets", "titleSources"])
    }

    @Test("Existing movie source records regain clean labels without rewriting history")
    @MainActor
    func existingMovieSourceLabel() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let filename = "Disclosure.Day.2026.UHD.BluRay.2160p.TrueHD.Atmos.7.1.DV.HDR10P.HEVC.HYBRID.REMUX-FraMeSToR.mkv"
        let target = "https://example.com/playback/" + filename + "?token=private#chapter"
        let entries: [[String: Any]] = [["targets": [target], "titleSources": [
            "mediaTitle": "Disclosure Day 2026 UHD BluRay 2160p TrueHD Atmos 7 1 DV HDR10P HEVC HYBRID",
            "filename": filename, "metadataTitle": "Disclosure Day (2026)"
        ]], ["targets": ["test:other"]]]
        let data = try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0)
        fixture.defaults.set(data, forKey: MPVLaunchPersistence.recentLaunchesKey)
        let launches = fixture.store.recentLaunches
        let launch = try #require(launches.first)
        let description = RecentLaunchPresentation.description(for: launch)
        #expect(description.title == "Disclosure Day (2026)")
        #expect(description.subtitle?.hasPrefix("example.com/playback/Disclosure.Day.") == true)
        #expect(description.subtitle?.contains("private") == false)
        #expect(description.subtitle?.contains("chapter") == false)
        #expect(launches.map(\.targets) == [[target], ["test:other"]])
        #expect(fixture.defaults.data(forKey: MPVLaunchPersistence.recentLaunchesKey) == data)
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

    @Test("Source evidence survives storage, duplicate launches, and removal")
    @MainActor
    func sourcePersistence() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let targets = ["https://example.com/opaque?secret=1"]
        let sources = MPVRecentTitle.Sources(mediaTitle: "S01E30", filename: "Example.Show.S01E30.1080p.mkv")
        fixture.store.store(targets, titleSources: sources)
        let launch = try #require(fixture.store.recentLaunches.first)
        #expect(launch.titleSources == sources)
        #expect(launch.displayTitle == "Example Show - S01E30")
        fixture.store.store(targets, titleSources: .init())
        #expect(fixture.store.recentLaunches.first == launch)
        fixture.store.store(targets, titleSources: .init(mediaTitle: "Updated Movie"))
        #expect(fixture.store.recentLaunches.first?.displayTitle == "Updated Movie")
        #expect(fixture.store.recentLaunches.first?.titleSources == .init(mediaTitle: "Updated Movie"))
        fixture.store.remove(launch)
        #expect(fixture.store.recentLaunches.isEmpty)
    }

    @Test("Malformed and unsafe optional source fields preserve history")
    @MainActor
    func malformedSources() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let entries: [[String: Any]] = [
            ["targets": ["test:one"], "titleSources": 42],
            ["targets": ["test:two"], "titleSources": ["mediaTitle": 42,
                "filename": "Example.Show.S01E30.mkv", "showName": "https://secret.example/", "season": "9999"]]
        ]
        fixture.defaults.set(try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0),
            forKey: MPVLaunchPersistence.recentLaunchesKey)
        let launches = fixture.store.recentLaunches
        #expect(launches.count == 2)
        #expect(launches[0].displayTitle == nil)
        #expect(launches[1].displayTitle == "Example Show - S01E30")
        #expect(launches[1].titleSources?.showName == nil)
        #expect(launches[1].titleSources?.season == nil)
    }

    @Test("Unresolvable updates do not retain partial evidence or displace a title")
    @MainActor
    func ignoresWeakSourceUpdates() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let target = ["/tmp/Different.Movie.2026.1080p.mkv"]
        fixture.store.store(target, titleSources: .init(mediaTitle: "Descriptive Film"))
        fixture.store.store(target, titleSources: .init(season: "1"))
        let launch = try #require(fixture.store.recentLaunches.first)
        #expect(launch.titleSources == .init(mediaTitle: "Descriptive Film"))
        #expect(launch.displayTitle == "Descriptive Film")
        fixture.store.store(["test:new"], titleSources: .init(season: "1"))
        #expect(fixture.store.recentLaunches.first?.titleSources == nil)
        let sources = MPVRecentTitle.Sources(mediaTitle: "Captured Title", filename: "Captured.File.mkv")
        fixture.store.store(target, titleSources: sources)
        fixture.store.store(target, titleSources: .init(episode: "2"))
        #expect(fixture.store.recentLaunches.first?.titleSources == sources)
    }

    @Test("Construction and storage preserve slash titles and reject path titles")
    @MainActor
    func titleSanitizationAtConstruction() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        #expect(MPVLaunchPersistence.RecentLaunch(targets: ["test:one"], titleSources: .init(mediaTitle: "/private/movie")).displayTitle == nil)
        fixture.store.store(["test:one"], titleSources: .init(mediaTitle: "AC/DC: Live at Donington"))
        #expect(fixture.store.recentLaunches.first?.displayTitle == "AC/DC: Live at Donington")
    }

    @Test("History without identity titles decodes unchanged and is not rewritten on read")
    @MainActor
    func historyWithoutIdentityTitles() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let entries: [[String: Any]] = [
            ["targets": ["/tmp/Example.Show.S01E30.mkv"],
             "titleSources": ["mediaTitle": "S01E30", "filename": "Example.Show.S01E30.mkv"]],
            ["targets": ["test:identity"],
             "titleSources": ["mediaTitle": "Pilot", "fullTitle": "Example Show - S01E30 - Who Are You?",
                              "shortTitle": 42]]
        ]
        let originalData = try PropertyListSerialization.data(fromPropertyList: entries, format: .binary, options: 0)
        fixture.defaults.set(originalData, forKey: MPVLaunchPersistence.recentLaunchesKey)
        let launches = fixture.store.recentLaunches
        #expect(launches[0].titleSources == .init(mediaTitle: "S01E30", filename: "Example.Show.S01E30.mkv"))
        #expect(launches[0].displayTitle == "Example Show - S01E30")
        // A malformed identity field drops only that field.
        #expect(launches[1].titleSources == .init(mediaTitle: "Pilot", fullTitle: "Example Show - S01E30 - Who Are You?"))
        #expect(launches[1].displayTitle == "Example Show - S01E30 - Who Are You?")
        #expect(fixture.defaults.data(forKey: MPVLaunchPersistence.recentLaunchesKey) == originalData)
    }

    @Test("Identity titles round trip, and records without them omit the keys")
    @MainActor
    func identityTitlesRoundTrip() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let identity = MPVRecentTitle.Sources(
            mediaTitle: "Pilot", fullTitle: "Example Show - S01E02 - Who Are You?", shortTitle: "Example Show - S01E02"
        )
        fixture.store.store(["test:identity"], titleSources: identity)
        fixture.store.store(["test:plain"], titleSources: .init(mediaTitle: "Plain Movie"))
        fixture.store.store(["test:full-only"], titleSources: .init(fullTitle: "Movie (2020)"))
        #expect(fixture.store.recentLaunches.map(\.titleSources) == [
            .init(fullTitle: "Movie (2020)"), .init(mediaTitle: "Plain Movie"), identity
        ])
        let data = try #require(fixture.defaults.data(forKey: MPVLaunchPersistence.recentLaunchesKey))
        let records = try #require(PropertyListSerialization.propertyList(from: data, format: nil)
            as? [[String: Any]])
        #expect(Set((records[1]["titleSources"] as? [String: Any] ?? [:]).keys) == ["mediaTitle"])
        #expect(Set((records[2]["titleSources"] as? [String: Any] ?? [:]).keys)
            == ["mediaTitle", "fullTitle", "shortTitle"])
    }

    @MainActor
    private final class RecentDocumentsRecorder {
        var added: [[MPVRecentDocument]] = []
        var replaced: [[MPVRecentDocument]] = []
        var reconciled: [[MPVRecentDocument]] = []
    }

    @MainActor
    private struct Fixture {
        let suiteName: String
        let defaults: UserDefaults
        let store: MPVLaunchPersistence
        let documents = RecentDocumentsRecorder()

        init() throws {
            suiteName = "MPVLauncherTests.\(UUID().uuidString)"
            defaults = try #require(UserDefaults(suiteName: suiteName))
            defaults.removePersistentDomain(forName: suiteName)
            let documents = documents
            store = MPVLaunchPersistence(
                defaults: defaults,
                recentDocuments: MPVRecentDocumentList(
                    add: { documents.added.append($0) },
                    replace: { documents.replaced.append($0) },
                    reconcile: { documents.reconciled.append($0) }
                )
            )
        }

        func cleanup() {
            defaults.removePersistentDomain(forName: suiteName)
        }
    }
}
