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
            title: "3 items — one.mkv",
            subtitle: "2 more items"
        ))
    }
    @Test("Media titles distinguish URL entries while keeping a redacted subtitle")
    func titledURL() {
        let description = RecentLaunchPresentation.description(for: .init(
            targets: ["https://user:password@example.com/watch?token=secret#chapter"],
            title: "A Distinct Movie"
        ))
        #expect(description.title == "A Distinct Movie")
        #expect(description.subtitle == "example.com/watch")
    }

    @Test("Batch titles retain the submitted item count")
    func titledBatch() {
        let description = RecentLaunchPresentation.description(for: .init(
            targets: ["test:one", "test:two"], title: "Accepted Movie"
        ))
        #expect(description.title == "2 items — Accepted Movie")
        #expect(description.subtitle == "1 more item")
    }

    @Test("Unsafe title fallbacks cannot bypass label redaction", arguments: [
        "https://user:password@example.com/?secret=1", "mpv://https://example.com/?token=secret",
        "/Users/private/movie", "~/private/movie", "watch?token=secret", "custom:payload", ""
    ])
    func rejectsUnsafeTitle(_ title: String) {
        #expect(MPVRecentTitle.sanitized(title) == nil)
        let description = RecentLaunchPresentation.description(for: .init(
            targets: ["https://example.com/watch?token=secret"], title: title
        ))
        #expect(description.title == "example.com/watch")
    }

    @Test("Titles are single-line bounded text")
    func boundsTitles() {
        #expect(MPVRecentTitle.sanitized("  A\n Movie\tTitle ") == "A Movie Title")
        #expect(MPVRecentTitle.sanitized("Dune: Part Two") == "Dune: Part Two")
        #expect(MPVRecentTitle.sanitized(String(repeating: "漢", count: 300))?.count == 200)
    }

    @Test("Legacy filename titles are cleaned without rewriting stored records")
    func legacyEpisodeTitle() {
        let launch = MPVLaunchPersistence.RecentLaunch(targets: ["https://example.com/opaque"],
            title: "Example.Show.S01E30.1080p.HDR.mkv")
        #expect(RecentLaunchPresentation.description(for: launch).title == "Example Show — S01E30")
        #expect(launch.title == "Example.Show.S01E30.1080p.HDR.mkv")
    }

    @Test("Single local targets can enrich a legacy bare episode; batches cannot")
    func legacyTargetEvidence() {
        let target = "/tmp/Example.Show.S01E30.1080p.mkv"
        #expect(RecentLaunchPresentation.description(for: .init(targets: [target], title: "S01E30"))
            .title == "Example Show — S01E30")
        #expect(RecentLaunchPresentation.description(for: .init(targets: [target, "test:other"], title: "S01E30"))
            .title == "2 items — S01E30")
    }

    @Test("Raw source evidence takes precedence over an older generated label")
    func recomputesFromSources() {
        let launch = MPVLaunchPersistence.RecentLaunch(targets: ["test:one"],
            title: "Old Generated Label", titleSources: .init(metadataTitle: "Descriptive Movie (2026)"))
        #expect(RecentLaunchPresentation.description(for: launch).title == "Descriptive Movie (2026)")
        let partial = MPVLaunchPersistence.RecentLaunch(targets: ["test:two"],
            title: "Legacy Title", titleSources: .init(season: "1"))
        #expect(RecentLaunchPresentation.description(for: partial).title == "Legacy Title")
    }

    @Test("Partial sources cannot replace a descriptive legacy title with a target filename")
    func weakSourcesPreserveLegacyTitle() {
        let target = "/tmp/Different.Movie.2026.1080p.mkv"
        let launch = MPVLaunchPersistence.RecentLaunch(targets: [target],
            title: "Descriptive Film", titleSources: .init(season: "1"))
        #expect(launch.displayTitle == "Descriptive Film")
        let episode = MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/Example.Show.S01E30.mkv"],
            title: "S01E30", titleSources: .init(season: "1"))
        #expect(episode.displayTitle == "Example Show — S01E30")
    }

    @Test("Legacy movie filename titles and single-target fallbacks are cleaned")
    func legacyMovieTitle() {
        let filename = "Disclosure.Day.2026.2160p.WEB-DL.H.265-FLUX.mkv"
        let launch = MPVLaunchPersistence.RecentLaunch(targets: ["https://example.com/opaque"], title: filename)
        #expect(RecentLaunchPresentation.description(for: launch).title == "Disclosure Day (2026)")
        #expect(launch.title == filename)
        #expect(RecentLaunchPresentation.description(for: .init(targets: ["/tmp/" + filename]))
            .title == "Disclosure Day (2026)")
        #expect(RecentLaunchPresentation.description(for: .init(targets: ["test:one", "test:two"], title: filename))
            .title == "2 items — Disclosure Day (2026)")
    }
}
