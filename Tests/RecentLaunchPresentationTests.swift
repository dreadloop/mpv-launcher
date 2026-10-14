import Foundation
import Testing
@testable import MPVLauncher

@Suite("Recent launch presentation")
struct RecentLaunchPresentationTests {
    @Test("Local targets use only their final path component")
    func labelsLocalTarget() {
        #expect(
            RecentLaunchPresentation.targetLabel(
                "/Users/example/Private Folder/Movie.mkv"
            ) == "Movie.mkv"
        )
    }

    @Test("Network labels omit credentials, queries, and fragments")
    func sanitizesNetworkLabel() {
        let label = RecentLaunchPresentation.targetLabel(
            "https://user:password@example.com/private/movie?token=secret#chapter"
        )

        #expect(label == "example.com/private/movie")
        #expect(!label.contains("user"))
        #expect(!label.contains("secret"))
        #expect(!label.contains("chapter"))
    }

    @Test("Wrapped MPV URLs sanitize the nested network URL")
    func sanitizesWrappedURL() {
        let label = RecentLaunchPresentation.targetLabel(
            "mpv://https://example.com/watch/video?token=secret"
        )

        #expect(label == "mpv://example.com/watch/video")
        #expect(!label.contains("secret"))
    }

    @Test("Opaque custom URLs do not expose their payload")
    func sanitizesOpaqueURL() {
        #expect(
            RecentLaunchPresentation.targetLabel(
                "custom:private-payload?token=secret"
            ) == "custom://…"
        )
    }

    @Test("Batch descriptions summarize the remaining item count")
    func describesBatch() {
        let description = RecentLaunchPresentation.description(
            for: .init(targets: [
                "/tmp/one.mkv",
                "https://example.com/two",
                "/tmp/three.mkv"
            ])
        )

        #expect(description == .init(
            title: "3 items - one.mkv",
            subtitle: "2 more items"
        ))
    }
    @Test("Media titles distinguish URL entries while keeping a redacted subtitle")
    func titledURL() {
        let description = RecentLaunchPresentation.description(for: .init(
            targets: ["https://user:password@example.com/watch?token=secret#chapter"],
            titleSources: .init(mediaTitle: "A Distinct Movie")
        ))
        #expect(description.title == "A Distinct Movie")
        #expect(description.subtitle == "example.com/watch")
    }

    @Test("Batch titles retain the submitted item count")
    func titledBatch() {
        let description = RecentLaunchPresentation.description(for: .init(
            targets: ["test:one", "test:two"], titleSources: .init(mediaTitle: "Accepted Movie")
        ))
        #expect(description.title == "2 items - Accepted Movie")
        #expect(description.subtitle == "1 more item")
    }

    @Test("Unsafe title fallbacks cannot bypass label redaction", arguments: [
        "https://user:password@example.com/?secret=1", "mpv://https://example.com/?token=secret",
        "/Users/private/movie", "~/private/movie", "watch?token=secret", "custom:payload", ""
    ])
    func rejectsUnsafeTitle(_ title: String) {
        #expect(MPVRecentTitle.sanitized(title) == nil)
        for mode in MPVRecentTitle.DisplayMode.allCases {
            let description = RecentLaunchPresentation.description(for: .init(
                targets: ["https://example.com/watch?token=secret"],
                titleSources: .init(mediaTitle: title, filename: title, metadataTitle: title)
            ), mode: mode)
            #expect(description == .init(title: "example.com/watch", subtitle: nil))
        }
    }

    @Test("Titles are single-line bounded text")
    func boundsTitles() {
        #expect(MPVRecentTitle.sanitized("  A\n Movie\tTitle ") == "A Movie Title")
        #expect(MPVRecentTitle.sanitized("Dune: Part Two") == "Dune: Part Two")
        #expect(MPVRecentTitle.sanitized(String(repeating: "漢", count: 300))?.count == 200)
    }

    @Test("Filename sources supply readable labels without rewriting evidence")
    func filenameSources() {
        let sources = MPVRecentTitle.Sources(mediaTitle: "Example.Show.S01E30.1080p.HDR.mkv")
        let launch = MPVLaunchPersistence.RecentLaunch(targets: ["https://example.com/opaque"],
            titleSources: sources)
        #expect(RecentLaunchPresentation.description(for: launch).title == "Example Show - S01E30")
        #expect(launch.titleSources == sources)
    }

    @Test("Single local targets supply missing filename evidence; batches cannot")
    func singleTargetEvidence() {
        let target = "/tmp/Example.Show.S01E30.1080p.mkv"
        let sources = MPVRecentTitle.Sources(mediaTitle: "S01E30")
        #expect(RecentLaunchPresentation.description(for: .init(targets: [target], titleSources: sources))
            .title == "Example Show - S01E30")
        #expect(RecentLaunchPresentation.description(for: .init(targets: [target, "test:other"], titleSources: sources))
            .title == "2 items - S01E30")
    }

    @Test("Partial metadata falls back to a single filename or a redacted target")
    func partialMetadata() {
        let sources = MPVRecentTitle.Sources(season: "1")
        #expect(MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/Example.Show.S01E30.mkv"],
            titleSources: sources).displayTitle == "Example Show - S01E30")
        let description = RecentLaunchPresentation.description(for: .init(
            targets: ["https://user:password@example.com/opaque?secret=1"], titleSources: sources))
        #expect(description.title == "example.com/opaque")
    }

    @Test("Descriptive source titles retain precedence over target-derived filenames")
    func sourcePrecedence() {
        let launch = MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/Different.Movie.2026.1080p.mkv"],
            titleSources: .init(mediaTitle: "Descriptive Film", season: "1"))
        #expect(launch.displayTitle == "Descriptive Film")
    }

    @Test("Movie filename sources and single-target fallbacks are cleaned")
    func movieSources() {
        let filename = "Disclosure.Day.2026.2160p.WEB-DL.H.265-FLUX.mkv"
        let sources = MPVRecentTitle.Sources(filename: filename)
        let launch = MPVLaunchPersistence.RecentLaunch(targets: ["https://example.com/opaque"], titleSources: sources)
        #expect(launch.displayTitle == "Disclosure Day (2026)")
        #expect(launch.titleSources == sources)
        #expect(RecentLaunchPresentation.description(for: .init(targets: ["/tmp/" + filename]))
            .title == "Disclosure Day (2026)")
        #expect(RecentLaunchPresentation.description(for: .init(targets: ["test:one", "test:two"], titleSources: sources))
            .title == "2 items - Disclosure Day (2026)")
    }

    @Test("Script titles are shortened independently while preserving stored evidence", arguments: [
        ("Show - S01E02 - Pilot", "Show - S01E02"),
        ("Show — S01E02 — Pilot", "Show - S01E02"),
        ("Show - S01E02-E04 - Pilot", "Show - S01E02-04")
    ])
    func scriptTitles(_ reported: String, _ expected: String) throws {
        let sources = MPVRecentTitle.Sources(mediaTitle: reported)
        let launch = MPVLaunchPersistence.RecentLaunch(targets: ["https://example.com/opaque?token=secret"],
            titleSources: sources)
        #expect(RecentLaunchPresentation.description(for: launch) == .init(title: expected, subtitle: "example.com/opaque"))
        #expect(launch.titleSources == sources)
        let encoded = try JSONEncoder().encode(launch)
        let decoded = try JSONDecoder().decode(MPVLaunchPersistence.RecentLaunch.self, from: encoded)
        #expect(decoded == launch)
        #expect(decoded.displayTitle == expected)
        let batch = MPVLaunchPersistence.RecentLaunch(targets: ["test:one", "test:two"], titleSources: sources)
        #expect(RecentLaunchPresentation.description(for: batch).title == "2 items - " + expected)
    }

    @Test("Expanded release rules improve existing records without changing their sources")
    func expandedReleaseSources() {
        let filename = "Movie.2020.Extended.[1080p].[BluRay].[GROUP].mkv"
        let sources = MPVRecentTitle.Sources(mediaTitle: filename, filename: filename)
        let launch = MPVLaunchPersistence.RecentLaunch(targets: ["https://example.com/opaque"], titleSources: sources)
        #expect(launch.displayTitle == "Movie (2020)")
        #expect(launch.titleSources == sources)
        #expect(launch.targets == ["https://example.com/opaque"])
        #expect(MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/" + filename]).displayTitle == "Movie (2020)")
        let descriptive = MPVLaunchPersistence.RecentLaunch(targets: launch.targets,
            titleSources: .init(mediaTitle: "My Extended Edition", filename: filename))
        #expect(descriptive.displayTitle == "My Extended Edition")
    }

    @Test("Disabling parsing preserves captured episode and movie wording", arguments: [
        ("Show - S01E02 - Pilot", "Show - S01E02"),
        ("Show.S01E02.1080p.WEB-DL.mkv", "Show - S01E02"),
        ("Movie.2020.1080p.BluRay.x264-GROUP.mkv", "Movie (2020)")
    ])
    func switchesTitleFormatting(_ captured: String, _ parsed: String) {
        let sources = MPVRecentTitle.Sources(mediaTitle: captured, metadataTitle: "Embedded title")
        let launch = MPVLaunchPersistence.RecentLaunch(
            targets: ["https://example.com/watch?token=secret#chapter"], titleSources: sources
        )
        #expect(RecentLaunchPresentation.description(for: launch).title == parsed)
        #expect(RecentLaunchPresentation.description(for: launch, mode: .mediaTitle)
            == .init(title: captured, subtitle: "example.com/watch"))
        #expect(RecentLaunchPresentation.description(for: launch).title == parsed)
        #expect(launch.titleSources == sources)
    }

    @Test("Unparsed labels keep descriptive titles and use safe source fallbacks")
    func unparsedSourcePrecedence() {
        let filename = "Show.S01E02.1080p.mkv"
        let target = "/tmp/" + filename
        let sources = MPVRecentTitle.Sources(
            mediaTitle: "Pilot", filename: filename, metadataTitle: "Embedded Pilot",
            showName: "Show", season: "1", episode: "2"
        )
        let launch = MPVLaunchPersistence.RecentLaunch(targets: [target], titleSources: sources)
        #expect(launch.displayTitle == "Show - S01E02")
        #expect(launch.displayTitle(mode: .mediaTitle) == "Pilot")
        #expect(MPVRecentTitle.resolved(.init(filename: filename, metadataTitle: "Embedded Pilot"),
            mode: .mediaTitle) == "Embedded Pilot")
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: "https://example.com/?secret=1", filename: filename),
            mode: .mediaTitle) == filename)
        #expect(RecentLaunchPresentation.description(for: .init(targets: [target]), mode: .mediaTitle)
            == .init(title: filename, subtitle: nil))
        #expect(RecentLaunchPresentation.description(for: .init(targets: [target, "test:other"],
            titleSources: .init(filename: "Accepted.S01E03.mkv")), mode: .mediaTitle)
            == .init(title: "2 items - Accepted.S01E03.mkv", subtitle: "1 more item"))
        #expect(RecentLaunchPresentation.description(for: .init(targets: [target, "test:other"],
            titleSources: .init(showName: "Show", season: "1", episode: "2")), mode: .mediaTitle)
            == .init(title: "2 items - " + filename, subtitle: "1 more item"))
    }

    @Test("Unparsed titles remain sanitized and bounded before display")
    func boundsUnparsedTitles() {
        var sources = MPVRecentTitle.Sources()
        sources.mediaTitle = "  Pilot\n  Title\t "
        #expect(MPVRecentTitle.resolved(sources, mode: .mediaTitle) == "Pilot Title")
        sources.mediaTitle = String(repeating: "漢", count: 300)
        #expect(MPVRecentTitle.resolved(sources, mode: .mediaTitle)?.count == 200)
        sources.mediaTitle = String(repeating: "漢", count: 300) + "?token=secret"
        #expect(MPVRecentTitle.resolved(sources, mode: .mediaTitle) == nil)
    }

    @Test("Filename mode uses local submitted names even when captured names differ", arguments: [
        ("/tmp/Submitted.Movie.2020.1080p.mkv", "Submitted.Movie.2020.1080p.mkv"),
        ("file:///tmp/Playlist%20Name.m3u", "Playlist Name.m3u"),
        ("/tmp/Series Folder", "Series Folder")
    ])
    func submittedFilenames(_ target: String, _ expected: String) {
        let sources = MPVRecentTitle.Sources(mediaTitle: "Pilot", filename: "Accepted.S01E02.mkv",
            showName: "Show", season: "1", episode: "2")
        let launch = MPVLaunchPersistence.RecentLaunch(targets: [target], titleSources: sources)
        #expect(RecentLaunchPresentation.description(for: launch, mode: .filename)
            == .init(title: expected, subtitle: nil))
        #expect(launch.displayTitle(mode: .mediaTitle) == "Pilot")
        #expect(launch.displayTitle(mode: .smartTitle) == "Show - S01E02")
        #expect(launch.titleSources == sources)
    }

    @Test("Network filename mode uses safe filenames and redacted URL fallbacks")
    func networkFilenames() {
        let target = "mpv://https://user:password@example.com/watch?token=secret#chapter"
        let sources = MPVRecentTitle.Sources(mediaTitle: "Descriptive Movie", filename: "Movie.2020.1080p.mkv")
        let launch = MPVLaunchPersistence.RecentLaunch(targets: [target], titleSources: sources)
        #expect(RecentLaunchPresentation.description(for: launch, mode: .filename)
            == .init(title: "Movie.2020.1080p.mkv", subtitle: "mpv://example.com/watch"))
        #expect(RecentLaunchPresentation.description(for: .init(targets: [target],
            titleSources: .init(mediaTitle: "Descriptive Movie")), mode: .filename)
            == .init(title: "mpv://example.com/watch", subtitle: nil))
        #expect(RecentLaunchPresentation.description(for: .init(targets: [
            "https://example.com/Movie.2020.1080p.mkv?token=secret"
        ]), mode: .filename).title == "Movie.2020.1080p.mkv")
    }

    @Test("Filename batches describe the first submitted target without borrowing accepted metadata")
    func filenameBatches() {
        let sources = MPVRecentTitle.Sources(mediaTitle: "Accepted Title", filename: "Accepted.mkv")
        let launch = MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/First.mkv", "/tmp/Second.mkv"],
            titleSources: sources)
        #expect(RecentLaunchPresentation.description(for: launch, mode: .filename)
            == .init(title: "2 items - First.mkv", subtitle: "1 more item"))
        let networkBatch = MPVLaunchPersistence.RecentLaunch(targets: [
            "https://user:password@example.com/watch?token=secret", "/tmp/Second.mkv"
        ], titleSources: sources)
        #expect(RecentLaunchPresentation.description(for: networkBatch, mode: .filename)
            == .init(title: "2 items - example.com/watch", subtitle: "1 more item"))
        #expect(RecentLaunchPresentation.description(for: networkBatch, mode: .mediaTitle).title
            == "2 items - Accepted Title")
    }
}
