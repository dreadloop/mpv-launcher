import Foundation
import Testing
@testable import MPVLauncher

@Suite("Recent title resolution")
struct MPVRecentTitleTests {
    @Test("Episode release names become show and episode", arguments: [
        ("Star.Trek.Strange.New.Worlds.S03E01.2160p.HDR.H.265-FLUX.mkv", "Star Trek Strange New Worlds — S03E01"),
        ("Example_Show_s1e2_720p.mkv", "Example Show — S01E02"),
        ("Example.Show.1x03.WEB-DL.mkv", "Example Show — S01E03"),
        ("Example.Show.S01E01E02.1080p.mkv", "Example Show — S01E01E02"),
        ("Example.Show.S01E01-E03.mkv", "Example Show — S01E01-03"),
        ("Example.Show.1x01-03.mkv", "Example Show — S01E01-03"),
        ("Example Show (2020) S00E101.mkv", "Example Show (2020) — S00E101"),
        ("Show — S02E03", "Show — S02E03"),
        ("日本の番組.S02E03.mkv", "日本の番組 — S02E03")
    ])
    func episodeNames(_ input: String, _ expected: String) {
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: input)) == expected)
        #expect(MPVRecentTitle.resolved(.init(filename: input)) == expected)
    }

    @Test("Descriptive titles retain punctuation and outrank filenames", arguments: [
        "Disclosure Day (2026)", "Dune: Part Two", "Dr. No (1962)", "Mr. Robot", "A Song — Live",
        "AC/DC", "AC/DC: Live at Donington", "AC/DC — Live"
    ])
    func preservesTitles(_ title: String) {
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: title,
            filename: "Other.Show.S01E01.1080p.mkv")) == title)
    }

    @Test("A filename supplies a missing show only for a matching episode")
    func fillsBareEpisode() {
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: "S01E30",
            filename: "Example.Show.S01E30.1080p.mkv")) == "Example Show — S01E30")
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: "S01E30",
            filename: "Other.Show.S02E30.mkv")) == "S01E30")
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: "S01E01E02",
            filename: "Other.Show.S01E01.mkv")) == "S01E01E02")
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: "S01E30",
            filename: "75574620a", showName: "Example Show")) == "Example Show — S01E30")
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: "S01E30",
            filename: "75574620a")) == "S01E30")
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: "S01E30",
            metadataTitle: "Example Show — S01E30")) == "Example Show — S01E30")
    }

    @Test("Explicit structured television tags supply show and episode")
    func usesMetadata() {
        let sources = MPVRecentTitle.Sources.metadata([
            "SHOW": "Example Show", "SEASON_NUMBER": "1", "EPISODE_NUMBER": "30",
            "TITLE": "Episode Name", "comment": "https://private.example/?secret=1"
        ])
        #expect(MPVRecentTitle.resolved(sources) == "Example Show — S01E30")
        #expect(sources.metadataTitle == "Episode Name")
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: "S01E30", showName: "Wrong Show",
            season: "2", episode: "30")) == "S01E30")
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: "Movie (2026)", showName: "Album")) == "Movie (2026)")
        #expect(MPVRecentTitle.Sources.metadata(["album": "Album"]).showName == nil)
    }

    @Test("Unsafe evidence cannot be cleaned into a display title", arguments: [
        "https://user:password@example.com/Show.S01E01.mkv?secret=1",
        "Show.S01E01.mkv?secret=1", "/private/Show.S01E01.mkv",
        "C:\\private\\Show.S01E01.mkv", "mpv://https://example.com/video",
        "custom:payload", "user@example.com", "www.example.com", "watch%3aSecret",
        "private/Show.S01E01.mkv", "private/folder/movie", "~/private/movie", "../private/movie"
    ])
    func rejectsPrivateCandidates(_ text: String) {
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: text, filename: text,
            metadataTitle: text, showName: text)) == nil)
    }

    @Test("Ambiguous and unsupported episode tokens stay intact", arguments: [
        "XS01E01Y", "Show.S100E01.mkv", "Show.S01E1234.mkv",
        "Show.S01E01-E02-E03.mkv", "Show.S01E01-02-03.mkv",
        "A review of S01E01 from last year", "Movie 1917 (2019)"
    ])
    func conservativeParsing(_ text: String) {
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: text)) == text)
    }

    @Test("Movie release filenames keep title and available year", arguments: [
        ("Disclosure.Day.2026.2160p.ATV.WEB-DL.DDP5.1.DV.HDR.H.265-FLUX.mkv", "Disclosure Day (2026)"),
        ("Disclosure.Day.2026.UHD.BluRay.2160p.TrueHD.Atmos.7.1.DV.HDR10P.HEVC.HYBRID.REMUX-FraMeSToR.mkv", "Disclosure Day (2026)"),
        ("Movie.Title.2026.2160p.BluRay.HDR10+.HEVC.HYBRID-Group.mkv", "Movie Title (2026)"),
        ("Movie_Title_2026_1080p_BluRay_x264-GROUP.MP4", "Movie Title (2026)"),
        ("Movie.Title.1080p.BluRay.x265-GROUP.mkv", "Movie Title"),
        ("Movie.Title.WEB-DL.mkv", "Movie Title"),
        ("Movie.Title.x265-GROUP.mkv", "Movie Title"),
        ("Movie.Title.mkv", "Movie Title"),
        ("Movie Title (2026).mkv", "Movie Title (2026)"),
        ("Movie.Title.[2026].mkv", "Movie Title (2026)"),
        ("Movie.Title.2026.mkv", "Movie Title 2026"),
        ("2001.A.Space.Odyssey.1968.2160p.BluRay.mkv", "2001 A Space Odyssey (1968)"),
        ("1917.2019.1080p.WEB-DL.mkv", "1917 (2019)"),
        ("Blade.Runner.2049.2017.1080p.mkv", "Blade Runner 2049 (2017)"),
        ("Class.of.1984.mkv", "Class of 1984"),
        ("1917.mkv", "1917"),
        ("2001.A.Space.Odyssey.mkv", "2001 A Space Odyssey"),
        ("Dr. No (1962).mkv", "Dr. No (1962)"),
        ("Spider-Man.No.Way.Home.2021.1080p.mkv", "Spider-Man No Way Home (2021)"),
        ("日本の映画.2026.1080p.mkv", "日本の映画 (2026)"),
        ("Movie.Title.2026.2160p.WEB-DL.x265-GROUP", "Movie Title (2026)"),
        ("A.Guide.to.1080p.Video.mkv", "A Guide to 1080p Video"),
        ("Movies.in.4K.2026.1080p.WEB-DL.mkv", "Movies in 4K (2026)"),
        ("Movies.in.UHD.2026.1080p.WEB-DL.mkv", "Movies in UHD (2026)"),
        ("The.HYBRID.2026.1080p.WEB-DL.mkv", "The HYBRID (2026)"),
        ("Movie.Title.2026.UHD.BluRay.Unknown.Words.mkv", "Movie Title 2026 UHD BluRay Unknown Words")
    ])
    func movieFilenames(_ filename: String, _ expected: String) {
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: filename)) == expected)
        #expect(MPVRecentTitle.resolved(.init(filename: filename)) == expected)
        #expect(MPVRecentTitle.resolved(.init(metadataTitle: filename)) == expected)
    }

    @Test("Movie cleanup keeps descriptive metadata and ambiguous names", arguments: [
        "Disclosure Day (2026)", "2001: A Space Odyssey", "A Guide to 1080p Video",
        "Movies in 4K", "The Web", "Music.Track.2026.flac", "Movie.Title.2026.pdf",
        "1080p.mkv", "69cfcabdf123456789.mkv", "Show.S01E01-02-03.1080p.mkv"
    ])
    func conservativeMovies(_ title: String) {
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: title,
            filename: "Different.Movie.2026.1080p.mkv")) == title)
    }

    @Test("Matching filename-derived media titles defer to embedded movie metadata")
    func filenameDerivedMediaTitle() {
        let filename = "Disclosure.Day.2026.UHD.BluRay.2160p.TrueHD.Atmos.7.1.DV.HDR10P.HEVC.HYBRID.REMUX-FraMeSToR.mkv"
        let reportedTitle = "Disclosure Day 2026 UHD BluRay 2160p TrueHD Atmos 7 1 DV HDR10P HEVC HYBRID"
        for mediaTitle in [reportedTitle, filename] {
            #expect(MPVRecentTitle.resolved(.init(mediaTitle: mediaTitle, filename: filename,
                metadataTitle: "Disclosure Day (2026)")) == "Disclosure Day (2026)")
            #expect(MPVRecentTitle.resolved(.init(mediaTitle: mediaTitle, filename: filename))
                == "Disclosure Day (2026)")
            #expect(MPVRecentTitle.resolved(.init(mediaTitle: mediaTitle, filename: filename,
                metadataTitle: "Disclosure Day: Extended Edition")) == "Disclosure Day: Extended Edition")
        }
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: "My chosen title", filename: filename,
            metadataTitle: "Disclosure Day (2026)")) == "My chosen title")
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: reportedTitle,
            filename: "Other.Movie.2026.1080p.mkv", metadataTitle: "Disclosure Day (2026)")) == reportedTitle)
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: reportedTitle,
            metadataTitle: "Disclosure Day (2026)")) == reportedTitle)
    }

    @Test("Spaced embedded release names clean only when they identify the same movie", arguments: [
        "Disclosure Day 2026 1080p WEB-DL",
        "Disclosure Day 2026 UHD BluRay 2160p TrueHD Atmos 7 1 DV HDR10P HEVC HYBRID",
        "Disclosure Day 2026 720p BluRay x264-GROUP"
    ])
    func spacedEmbeddedReleaseName(_ metadataTitle: String) {
        let filename = "Disclosure.Day.2026.UHD.BluRay.2160p.TrueHD.Atmos.7.1.DV.HDR10P.HEVC.HYBRID.REMUX-FraMeSToR.mkv"
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: filename, filename: filename,
            metadataTitle: metadataTitle)) == "Disclosure Day (2026)")
    }

    @Test("Independent embedded prose retains technical words", arguments: [
        "A Guide to 1080p", "Movies in 4K", "Movies in UHD", "A Guide to HDR10P",
        "Disclosure Day: Extended Edition", "Different Film 2025 1080p WEB-DL",
        "Disclosure Day 2026 1080p Unknown Words"
    ])
    func independentEmbeddedTitle(_ metadataTitle: String) {
        let filename = "Disclosure.Day.2026.1080p.WEB-DL.mkv"
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: filename, filename: filename,
            metadataTitle: metadataTitle)) == metadataTitle)
    }

    @Test("Episode and rejected embedded metadata preserve the matching movie fallback", arguments: [
        "S01E30", "Other Show — S02E03", "Other.Show.S01E30.mkv",
        "https://user:password@example.com/movie?token=secret", "", "/private/movie"
    ])
    func conflictingEmbeddedTitle(_ metadataTitle: String) {
        let filename = "Disclosure.Day.2026.1080p.WEB-DL.mkv"
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: filename, filename: filename,
            metadataTitle: metadataTitle)) == "Disclosure Day (2026)")
    }

    @Test("Unsafe movie release evidence cannot bypass redaction", arguments: [
        "Movie.Title.2026.1080p.mkv?token=secret", "/private/Movie.Title.2026.1080p.mkv",
        "https://user:pass@example.com/Movie.Title.2026.1080p.mkv"
    ])
    func privateMovieFilename(_ filename: String) {
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: filename, filename: filename)) == nil)
    }

    @Test("Sources and final labels are bounded and single line")
    func boundedEvidence() {
        let sources = MPVRecentTitle.Sources(mediaTitle: String(repeating: "漢", count: 2000),
            filename: String(repeating: "a", count: 2000), showName: " A\n Show\t ",
            season: "9999", episode: "one")
        #expect(sources.mediaTitle?.count == 1024)
        #expect(sources.filename?.count == 1024)
        #expect(sources.showName == "A Show")
        #expect(sources.season == nil && sources.episode == nil)
        #expect(MPVRecentTitle.resolved(sources)?.count == 200)
        #expect(MPVRecentTitle.Sources(mediaTitle: String(repeating: "a", count: 2000) + "?secret=1").mediaTitle == nil)
    }

    @Test("Target evidence extracts only a media basename")
    func targetEvidence() {
        #expect(MPVRecentTitle.filename(fromTarget: "https://user:pass@example.com/Show.S01E01.mkv?secret=1") == "Show.S01E01.mkv")
        #expect(MPVRecentTitle.filename(fromTarget: "mpv://https://example.com/Show.S01E01.mkv") == "Show.S01E01.mkv")
        #expect(MPVRecentTitle.filename(fromTarget: "https://example.com/75574620a?filename=Secret.Show.S01E01.mkv") == nil)
        #expect(MPVRecentTitle.filename(fromTarget: "/tmp/Show.S01E01") == nil)
        #expect(MPVRecentTitle.filename(fromTarget: "Movie.Title.2026.1080p.mkv") == nil)
        #expect(MPVRecentTitle.filename(fromTarget: "./Movie.Title.2026.1080p.mkv") == nil)
        #expect(MPVRecentTitle.filename(fromTarget: "~/Movies/Movie.Title.2026.1080p.mkv") == nil)
        #expect(MPVRecentTitle.filename(fromTarget: "file:///tmp/Movie.Title.2026.1080p.mkv") == "Movie.Title.2026.1080p.mkv")
        #expect(MPVRecentTitle.filename(fromTarget: "custom:private.mkv") == nil)
    }
}
