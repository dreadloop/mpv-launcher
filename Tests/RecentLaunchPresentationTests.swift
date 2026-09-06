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

}
