import Foundation
import Testing
@testable import MPVLauncher

@Suite("Recent title resolution", .timeLimit(.minutes(1)))
struct MPVRecentTitleTests {
    // Pin the parser's calendar input so release fixtures do not age out.
    private func resolve(_ sources: MPVRecentTitle.Sources, currentYear: Int = 2026) -> String? {
        MPVRecentTitle.resolved(sources, currentYear: currentYear)
    }

    @Test("Episode release names become show and episode", arguments: [
        ("Star.Trek.Strange.New.Worlds.S03E01.2160p.HDR.H.265-FLUX.mkv", "Star Trek Strange New Worlds - S03E01"),
        ("Example_Show_s1e2_720p.mkv", "Example Show - S01E02"),
        ("Example.Show.1x03.WEB-DL.mkv", "Example Show - S01E03"),
        ("Example.Show.S01E01E02.1080p.mkv", "Example Show - S01E01E02"),
        ("Example.Show.S01E01-E03.mkv", "Example Show - S01E01-E03"),
        ("Example.Show.1x01-03.mkv", "Example Show - S01E01-E03"),
        ("Example Show (2020) S00E101.mkv", "Example Show (2020) - S00E101"),
        ("Show — S02E03", "Show - S02E03"),
        ("Show - S01E02 - Pilot", "Show - S01E02 - Pilot"),
        ("Show – S01E02 – Pilot", "Show - S01E02 - Pilot"),
        ("Show — S01E02 — Pilot", "Show - S01E02 - Pilot"),
        ("Show - S01E02-E04 - Pilot", "Show - S01E02-E04 - Pilot"),
        ("Show - S01E02 - Part 2.mkv", "Show - S01E02 - Part 2"),
        ("Show.S01E02 - Pilot.mkv", "Show - S01E02 - Pilot"),
        ("Show - S01E02 - 1080p WEB-DL.mkv", "Show - S01E02"),
        ("Show - S01E02 - HDR.mkv", "Show - S01E02 - HDR"),
        ("Show - S01E02 - Pilot [1080p].mkv", "Show - S01E02 - Pilot"),
        ("Show - S01E02 - Pilot [GROUP].mkv", "Show - S01E02 - Pilot [GROUP]"),
        ("Show.1x02x03.mkv", "Show - S01E02E03"),
        ("Show.1x02-1x04.mkv", "Show - S01E02-E04"),
        ("Show.S01E02v2.mkv", "Show - S01E02"),
        ("Show.1x02v2.mkv", "Show - S01E02"),
        ("Show.[S01E02].Pilot.mkv", "Show - S01E02 - Pilot"),
        ("Show (S01E02) Pilot.mkv", "Show - S01E02 - Pilot"),
        ("S.W.A.T.S01E02.Pilot.mkv", "S.W.A.T. - S01E02 - Pilot"),
        ("Dr. Who S01E02.mkv", "Dr. Who - S01E02"),
        ("Show.S01E02-1080p.WEB-DL.mkv", "Show - S01E02"),
        ("Show.S01E02-EAC3.mkv", "Show - S01E02"),
        ("日本の番組.S02E03.mkv", "日本の番組 - S02E03"),
        ("[Group] Garden Folk 1x06 [1ABC05] The Device [WEB-DL Disney+] [1080p].mkv", "Garden Folk - S01E06 - The Device"),
        ("[Group] Show.S01E02.Pilot.mkv", "Show - S01E02 - Pilot"),
        ("[Group] S01E02.Pilot.mkv", "[Group] - S01E02 - Pilot"),
        ("Show.S03E07.Radio.DV.HDR.2160p.ATVP.WEB.DL.DDPA5.1.H.265-GROUP.mkv", "Show - S03E07 - Radio"),
        ("Show.S01E02.Pilot.1080p.WEB-DL.(GROUP).mkv", "Show - S01E02 - Pilot"),
        ("Show.S01E02.Pilot.1280x720.WEB-DL.mkv", "Show - S01E02 - Pilot"),
        ("Show.1x2.mkv", "Show - S01E02"),
        ("Show.1x02x3.mkv", "Show - S01E02E03"),
        ("Show.[S01E02.Pilot.1080p.mkv", "Show - S01E02 - Pilot")
    ])
    func episodeNames(_ input: String, _ expected: String) {
        #expect(resolve(.init(mediaTitle: input)) == expected)
        #expect(resolve(.init(filename: input)) == expected)
    }

    @Test("A premiere year after a show name is shown in parentheses", arguments: [
        ("Some.Show.2021.S04E06.Pilot.1080p.WEB-DL.H.264-GROUP.mkv", "Some Show (2021) - S04E06 - Pilot"),
        ("Some Show [2021] S04E06.mkv", "Some Show (2021) - S04E06"),
        ("Some Show {2021} S04E06.mkv", "Some Show (2021) - S04E06"),
        ("Some Show (2021) - S04E06 - Pilot", "Some Show (2021) - S04E06 - Pilot"),
        ("T.E.A.M.2017.S01E01.mkv", "T.E.A.M. (2017) - S01E01"),
        ("1923.S01E01.mkv", "1923 - S01E01"),
        ("Some.Show.2099.S01E01.mkv", "Some Show 2099 - S01E01"),
        ("Some Show (2021] S04E06.mkv", "Some Show (2021] - S04E06")
    ])
    func showYears(_ input: String, _ expected: String) {
        #expect(resolve(.init(mediaTitle: input)) == expected)
        #expect(resolve(.init(filename: input)) == expected)
    }

    @Test("Descriptive titles retain punctuation and outrank filenames", arguments: [
        "Disclosure Day (2026)", "Dune: Part Two", "Dr. No (1962)", "Mr. Robot", "A Song — Live",
        "AC/DC", "AC/DC: Live at Donington", "AC/DC — Live"
    ])
    func preservesTitles(_ title: String) {
        #expect(resolve(.init(mediaTitle: title,
            filename: "Other.Show.S01E01.1080p.mkv")) == title)
    }

    @Test("A filename supplies a missing show only for a matching episode")
    func fillsBareEpisode() {
        #expect(resolve(.init(mediaTitle: "S01E30",
            filename: "Example.Show.S01E30.1080p.mkv")) == "Example Show - S01E30")
        #expect(resolve(.init(mediaTitle: "S01E30",
            filename: "Other.Show.S02E30.mkv")) == "S01E30")
        #expect(resolve(.init(mediaTitle: "S01E01E02",
            filename: "Other.Show.S01E01.mkv")) == "S01E01E02")
        #expect(resolve(.init(mediaTitle: "S01E30",
            filename: "75574620a", showName: "Example Show")) == "Example Show - S01E30")
        #expect(resolve(.init(mediaTitle: "S01E30",
            filename: "75574620a")) == "S01E30")
        #expect(resolve(.init(mediaTitle: "S01E30",
            metadataTitle: "Example Show — S01E30")) == "Example Show - S01E30")
    }

    @Test("Explicit structured television tags supply show and episode")
    func usesMetadata() {
        let sources = MPVRecentTitle.Sources.metadata([
            "SHOW": "Example Show", "SEASON_NUMBER": "1", "EPISODE_NUMBER": "30",
            "TITLE": "Episode Name", "comment": "https://private.example/?secret=1"
        ])
        #expect(resolve(sources) == "Example Show - S01E30 - Episode Name")
        #expect(sources.metadataTitle == "Episode Name")
        #expect(resolve(.init(mediaTitle: "S01E30", showName: "Wrong Show",
            season: "2", episode: "30")) == "S01E30")
        #expect(resolve(.init(mediaTitle: "Movie (2026)", showName: "Album")) == "Movie (2026)")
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
        #expect(resolve(.init(mediaTitle: text, filename: text,
            metadataTitle: text, showName: text)) == nil)
    }

    @Test("Ambiguous and unsupported episode tokens stay intact", arguments: [
        "XS01E01Y", "Show.S100E01.mkv", "Show.S01E1234.mkv",
        "Show.S01E01-E02-E03.mkv", "Show.S01E01-02-03.mkv",
        "A review of S01E01 from last year", "Movie 1917 (2019)",
        "Show.S01E04-E02.mkv", "Show.S01E02-E02.mkv", "Show.S01E02-E.mkv",
        "Show.S01E02.S02E03.mkv", "Show.S01E02.S02E03.1080p.mkv",
        "Show.1x02-2x03.mkv", "Show.S01E01E02-E04.mkv",
        "Show.S01E01E04-E03.mkv", "Show.S01E02v0.mkv", "Show.S01E02v02.mkv",
        "Show.S01E02v2E03.mkv", "Show.S01E02-E04E05.mkv", "Show.S01E02-E04-06.mkv",
        "Show.S01E02-E04-1x06.mkv", "Show.S01E.Pilot.1080p.mkv",
        "Show.S01E02foo.1080p.mkv",
        "My review of S01E02 - notes", "Show - S01E02 -", "Show.S01E02.Pilot"
    ])
    func conservativeParsing(_ text: String) {
        #expect(resolve(.init(mediaTitle: text)) == text)
        #expect(resolve(.init(filename: text)) == text)
    }

    @Test("Movie release filenames keep title and available year", arguments: [
        ("Disclosure.Day.2026.2160p.ATV.WEB-DL.DDP5.1.DV.HDR.H.265-FLUX.mkv", "Disclosure Day (2026)"),
        ("Disclosure.Day.2026.UHD.BluRay.2160p.TrueHD.Atmos.7.1.DV.HDR10P.HEVC.HYBRID.REMUX-FraMeSToR.mkv", "Disclosure Day (2026)"),
        ("Movie.Title.2026.2160p.BluRay.HDR10+.HEVC.HYBRID-Group.mkv", "Movie Title (2026)"),
        // DDPA and DDA mark Dolby Digital (Plus) with Atmos.
        ("Movie.Title.2026.2160p.ATVP.WEB.DL.DDPA5.1.H.265-GROUP.mkv", "Movie Title (2026)"),
        ("Movie.Title.1080p.WEB-DL.DDA5.1.H.264-GROUP.mkv", "Movie Title"),
        ("Movie_Title_2026_1080p_BluRay_x264-GROUP.MP4", "Movie Title (2026)"),
        ("Movie.Title.1080p.BluRay.x265-GROUP.mkv", "Movie Title"),
        ("Movie.Title.WEB-DL.mkv", "Movie Title"),
        ("Movie.2020.Extended.1080p.BluRay.mkv", "Movie (2020)"),
        ("Movie.2020.KOREAN.1080p.BluRay.mkv", "Movie (2020)"),
        ("Movie.2020.[1080p].[WEB-DL].[GROUP].mkv", "Movie (2020)"),
        ("Movie.2020.DTS.mkv", "Movie (2020)"),
        ("Movie.2020.Directors.Cut.1080p.BluRay.mkv", "Movie (2020)"),
        ("Movie.2020.Director's.Cut.1080p.BluRay.mkv", "Movie (2020)"),
        ("Movie.2020.Unrated.1080p.BluRay.ENG.Sub.mkv", "Movie (2020)"),
        ("Movie.2020.Remastered.1080p.BluRay.Sub.ENG.mkv", "Movie (2020)"),
        ("Movie.2020.LIMITED.1080p.BluRay.FLAC-GROUP.mkv", "Movie (2020)"),
        ("Movie.2020.1080p.WEB-DL.(GROUP).mkv", "Movie (2020)"),
        ("Movie.2020.1080p.WEB-DL.{GROUP}.mkv", "Movie (2020)"),
        ("Movie.2020.BDRemux.1080i.[2xUKR_ENG].[GROUP].mkv", "Movie (2020)"),
        ("Film.2021.[YTS.MX].mp4", "Film (2021)"),
        ("Movie {2020} [1080p].mkv", "Movie (2020)"),
        ("Movie.2020.HDRip.XviD.AC3-EVO.avi", "Movie (2020)"),
        ("Movie.2020.1080p.WEB-DL.English.mkv", "Movie (2020)"),
        ("S.W.A.T.2003.1080p.BluRay.mkv", "S.W.A.T. (2003)"),
        ("S.W.A.T.mkv", "S.W.A.T"),
        ("The.Extended.1080p.mkv", "The Extended"),
        ("The.KOREAN.1080p.mkv", "The KOREAN"),
        ("Movie.2020.Extended.1080p.Unknown.Words.mkv", "Movie 2020 Extended 1080p Unknown Words"),
        ("Movie.2020.1080p.Sub.Words.mkv", "Movie 2020 1080p Sub Words"),
        ("Movie.2020.2160p.DV.HDR.BluRay.Remux.Group.mkv", "Movie (2020)"),
        ("Movie.2020.1080p.Group.mkv", "Movie (2020)"),
        ("Movie_2020_1080p_BluRay_Group.mkv", "Movie (2020)"),
        ("Movie.Title.1080p.BluRay.Group.mkv", "Movie Title"),
        ("Movie.2020.BluRay.Group.Word.mkv", "Movie 2020 BluRay Group Word"),
        ("Movie.2020.BluRay.123.mkv", "Movie 2020 BluRay 123"),
        ("Movie.2020.Group.mkv", "Movie 2020 Group"),
        ("The.BluRay.Experiment.mkv", "The BluRay Experiment"),
        ("Movie.Title.1080p.HDR.Group.mkv", "Movie Title 1080p HDR Group"),
        ("Movie.2020.[1080p].[WEB-DL].[Unknown.Words].mkv", "Movie (2020)"),
        ("Movie.2020.[1080p.WEB-DL.mkv", "Movie (2020)"),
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
        #expect(resolve(.init(mediaTitle: filename)) == expected)
        #expect(resolve(.init(filename: filename)) == expected)
        #expect(resolve(.init(metadataTitle: filename)) == expected)
    }

    @Test("Movie cleanup keeps descriptive metadata and ambiguous names", arguments: [
        "Disclosure Day (2026)", "2001: A Space Odyssey", "A Guide to 1080p Video",
        "Movies in 4K", "The Web", "Music.Track.2026.flac", "Movie.Title.2026.pdf",
        "The Extended", "KOREAN Cinema", "Final Cut", "The DTS Experiment",
        "Music.Track.2020.1080p.flac",
        "1080p.mkv", "69cfcabdf123456789.mkv", "Show.S01E01-02-03.1080p.mkv"
    ])
    func conservativeMovies(_ title: String) {
        #expect(resolve(.init(mediaTitle: title,
            filename: "Different.Movie.2026.1080p.mkv")) == title)
    }

    @Test("Matching filename-derived media titles defer to embedded movie metadata")
    func filenameDerivedMediaTitle() {
        let filename = "Disclosure.Day.2026.UHD.BluRay.2160p.TrueHD.Atmos.7.1.DV.HDR10P.HEVC.HYBRID.REMUX-FraMeSToR.mkv"
        let reportedTitle = "Disclosure Day 2026 UHD BluRay 2160p TrueHD Atmos 7 1 DV HDR10P HEVC HYBRID"
        for mediaTitle in [reportedTitle, filename] {
            #expect(resolve(.init(mediaTitle: mediaTitle, filename: filename,
                metadataTitle: "Disclosure Day (2026)")) == "Disclosure Day (2026)")
            #expect(resolve(.init(mediaTitle: mediaTitle, filename: filename))
                == "Disclosure Day (2026)")
            #expect(resolve(.init(mediaTitle: mediaTitle, filename: filename,
                metadataTitle: "Disclosure Day: Extended Edition")) == "Disclosure Day: Extended Edition")
        }
        #expect(resolve(.init(mediaTitle: "My chosen title", filename: filename,
            metadataTitle: "Disclosure Day (2026)")) == "My chosen title")
        #expect(resolve(.init(mediaTitle: reportedTitle,
            filename: "Other.Movie.2026.1080p.mkv", metadataTitle: "Disclosure Day (2026)")) == reportedTitle)
        #expect(resolve(.init(mediaTitle: reportedTitle,
            metadataTitle: "Disclosure Day (2026)")) == reportedTitle)
    }

    @Test("Spaced embedded release names clean only when they identify the same movie", arguments: [
        "Disclosure Day 2026 1080p WEB-DL",
        "Disclosure Day 2026 UHD BluRay 2160p TrueHD Atmos 7 1 DV HDR10P HEVC HYBRID",
        "Disclosure Day 2026 720p BluRay x264-GROUP"
    ])
    func spacedEmbeddedReleaseName(_ metadataTitle: String) {
        let filename = "Disclosure.Day.2026.UHD.BluRay.2160p.TrueHD.Atmos.7.1.DV.HDR10P.HEVC.HYBRID.REMUX-FraMeSToR.mkv"
        #expect(resolve(.init(mediaTitle: filename, filename: filename,
            metadataTitle: metadataTitle)) == "Disclosure Day (2026)")
    }

    @Test("Independent embedded prose retains technical words", arguments: [
        "A Guide to 1080p", "Movies in 4K", "Movies in UHD", "A Guide to HDR10P",
        "Disclosure Day: Extended Edition", "Different Film 2025 1080p WEB-DL",
        "Disclosure Day 2026 1080p Unknown Words"
    ])
    func independentEmbeddedTitle(_ metadataTitle: String) {
        let filename = "Disclosure.Day.2026.1080p.WEB-DL.mkv"
        #expect(resolve(.init(mediaTitle: filename, filename: filename,
            metadataTitle: metadataTitle)) == metadataTitle)
    }

    @Test("Episode and rejected embedded metadata preserve the matching movie fallback", arguments: [
        "S01E30", "Other Show — S02E03", "Other.Show.S01E30.mkv",
        "https://user:password@example.com/movie?token=secret", "", "/private/movie"
    ])
    func conflictingEmbeddedTitle(_ metadataTitle: String) {
        let filename = "Disclosure.Day.2026.1080p.WEB-DL.mkv"
        #expect(resolve(.init(mediaTitle: filename, filename: filename,
            metadataTitle: metadataTitle)) == "Disclosure Day (2026)")
    }

    @Test("Unsafe movie release evidence cannot bypass redaction", arguments: [
        "Movie.Title.2026.1080p.mkv?token=secret", "/private/Movie.Title.2026.1080p.mkv",
        "https://user:pass@example.com/Movie.Title.2026.1080p.mkv"
    ])
    func privateMovieFilename(_ filename: String) {
        #expect(resolve(.init(mediaTitle: filename, filename: filename)) == nil)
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
        #expect(resolve(sources)?.count == 200)
        #expect(MPVRecentTitle.Sources(mediaTitle: String(repeating: "a", count: 2000) + "?secret=1").mediaTitle == nil)
    }

    @Test("Long show names retain their episode identity within the title bound")
    func longShowKeepsEpisode() throws {
        let show = String(repeating: "漢", count: 200)
        for sources in [
            MPVRecentTitle.Sources(showName: show, season: "1", episode: "2"),
            .init(mediaTitle: "\(show).S01E02.mkv"),
            .init(filename: "\(show).S01E02.mkv"),
            .init(mediaTitle: "S01E02", showName: show)
        ] {
            let title = try #require(resolve(sources))
            #expect(title.count == 200)
            #expect(title.hasSuffix("… - S01E02"))
            #expect(!title.contains("\n"))
        }
        let ranged = try #require(resolve(.init(filename: "\(show).S01E02-E04.mkv")))
        #expect(ranged.count == 200)
        #expect(ranged.hasSuffix("… - S01E02-E04"))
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

    @Test("Partial numeric metadata must agree before supplying a show")
    func partialMetadataConflicts() {
        for sources in [
            MPVRecentTitle.Sources(mediaTitle: "S01E02", showName: "Wrong Show", season: "2"),
            .init(mediaTitle: "S01E02", showName: "Wrong Show", episode: "3"),
            .init(mediaTitle: "S01E02", showName: "Wrong Show", season: "100")
        ] {
            #expect(resolve(sources) == "S01E02")
        }
        #expect(resolve(.init(mediaTitle: "S01E02", showName: "Show", season: "01")) == "Show - S01E02")
        #expect(resolve(.init(mediaTitle: "S01E02", showName: "Show", episode: "002")) == "Show - S01E02")
        #expect(resolve(.init(mediaTitle: "S01E02E03", showName: "Wrong Show", episode: "2")) == "S01E02E03")
        #expect(resolve(.init(mediaTitle: "S01E02-E04", showName: "Wrong Show", episode: "2")) == "S01E02-E04")
        #expect(resolve(.init(mediaTitle: "S01E02E03", showName: "Show", season: "1")) == "Show - S01E02E03")
        #expect(resolve(.init(mediaTitle: "S01E02", filename: "Show.S01E02.mkv",
            showName: "Wrong Show", season: "2")) == "Show - S01E02")
        // Independently complete TV tags retain their existing precedence.
        #expect(resolve(.init(mediaTitle: "Pilot", filename: "Show.S01E02.mkv",
            showName: "Other Show", season: "2", episode: "3")) == "Other Show - S02E03 - Pilot")
    }

    @Test("Release years are bounded by the injected calendar", arguments: [
        ("Film.1888.1080p.mkv", "Film (1888)"),
        ("Film.2027.1080p.mkv", "Film (2027)"),
        ("Film.1887.1080p.mkv", "Film 1887"),
        ("Film.2028.1080p.mkv", "Film 2028"),
        ("Film.2099.1080p.mkv", "Film 2099"),
        ("Film.[1888].mkv", "Film (1888)"),
        ("Film.[2028].mkv", "Film [2028]"),
        ("Film.1887.Extended.1080p.mkv", "Film 1887 Extended")
    ])
    func boundedYears(_ input: String, _ expected: String) {
        #expect(resolve(.init(filename: input), currentYear: 2026) == expected)
        #expect(resolve(.init(mediaTitle: input), currentYear: 2026) == expected)
        #expect(resolve(.init(metadataTitle: input), currentYear: 2026) == expected)
    }

    @Test("Year injection changes only filename-derived year interpretation")
    func injectedYear() {
        let sources = MPVRecentTitle.Sources(filename: "Film.2028.1080p.mkv")
        #expect(resolve(sources, currentYear: 2026) == "Film 2028")
        #expect(resolve(sources, currentYear: 2027) == "Film (2028)")
        #expect(resolve(.init(mediaTitle: "Film (2099)")) == "Film (2099)")
    }

    @Test("Identity titles keep canonical punctuation and stay single line")
    func identityPunctuation() {
        let sources = MPVRecentTitle.Sources(
            fullTitle: " Example Show - S03E03 -\n Who Are You? ", shortTitle: "Example Show - S03E03"
        )
        #expect(sources.fullTitle == "Example Show - S03E03 - Who Are You?")
        #expect(MPVRecentTitle.Sources(fullTitle: "Episode #12 @ Night").fullTitle == "Episode #12 @ Night")
        #expect(MPVRecentTitle.Sources(fullTitle: String(repeating: "a", count: 300)).fullTitle?.count == 200)
        // Other fields keep the stricter rules.
        #expect(MPVRecentTitle.Sources(mediaTitle: "Who Are You?").mediaTitle == nil)
    }

    @Test("Identity titles reject URLs and paths", arguments: [
        "https://example.com/Show.S01E01.mkv", "mpv://https://example.com/video", "custom:payload",
        "www.example.com", "watch%3aSecret", "C:\\private\\Show.S01E01.mkv", "Show \\ Night",
        "/private/Show.S01E01.mkv", "private/Show.S01E01.mkv", "private/folder/movie",
        "~/private/movie", "../private/movie", "./movie"
    ])
    func rejectsUnsafeIdentity(_ text: String) {
        let sources = MPVRecentTitle.Sources(fullTitle: text, shortTitle: text)
        #expect(sources.fullTitle == nil && sources.shortTitle == nil)
    }

    @Test("The identity record outranks local evidence, preferring its full name")
    func identityPrecedence() {
        let local = MPVRecentTitle.Sources(mediaTitle: "S01E02", filename: "Example.Show.S01E02.1080p.mkv")
        var record = local
        record.fullTitle = "Example Show - S01E02 - Who Are You?"
        record.shortTitle = "Example Show (2020) - S01E02"
        #expect(resolve(record) == "Example Show - S01E02 - Who Are You?")
        record.fullTitle = nil
        #expect(resolve(record) == "Example Show (2020) - S01E02")
        #expect(resolve(local) == "Example Show - S01E02")
    }

    @Test("Tagged episodes keep a title that names the episode", arguments: [
        ("Pilot", "Show - S01E02 - Pilot"),
        ("Show", "Show - S01E02"),
        ("Show.S01E02.1080p.mkv", "Show - S01E02"),
        ("Show S01E02 1080p", "Show - S01E02"),
        ("Release.Name.2020.1080p.WEB-DL.mkv", "Show - S01E02"),
        ("Release Name 2020 1080p WEB-DL", "Show - S01E02")
    ])
    func taggedEpisodeNames(_ title: String, _ expected: String) {
        #expect(resolve(.init(mediaTitle: title, showName: "Show", season: "1", episode: "2")) == expected)
        #expect(resolve(.init(metadataTitle: title, showName: "Show", season: "1", episode: "2")) == expected)
    }

    @Test("A malformed episode code is not a tagged episode's name", arguments: [
        "1x2-2", "1x1234", "Show.1x2-2", "S01E02-E01"
    ])
    func malformedCodeIsNotEpisodeName(_ title: String) {
        #expect(resolve(.init(metadataTitle: title, showName: "Show", season: "1", episode: "2")) == "Show - S01E02")
    }

        @Test("Tagged episodes use a matching filename's episode name")
    func taggedEpisodeUsesFilenameName() {
        let tags = MPVRecentTitle.Sources(filename: "Example Show - S01E02 - Pilot.mkv",
            showName: "Example Show", season: "1", episode: "2")
        #expect(resolve(tags) == "Example Show - S01E02 - Pilot")
        var titled = tags
        titled.metadataTitle = "Tagged Name"
        #expect(resolve(titled) == "Example Show - S01E02 - Tagged Name")
        #expect(resolve(.init(filename: "Example Show - S09E09 - Other.mkv",
            showName: "Example Show", season: "1", episode: "2")) == "Example Show - S01E02")
    }

    @Test("Episode names do not repeat the show", arguments: [
        ("Example Show - Pilot", "Example Show - S01E02 - Pilot"),
        ("example show: Pilot", "Example Show - S01E02 - Pilot"),
        ("Example Show — Pilot", "Example Show - S01E02 - Pilot"),
        ("Example Show (2020)", "Example Show - S01E02"),
        ("Example Shows Its Age", "Example Show - S01E02 - Example Shows Its Age")
    ])
    func episodeNameOmitsShow(_ title: String, _ expected: String) {
        #expect(resolve(.init(mediaTitle: title, showName: "Example Show", season: "1", episode: "2")) == expected)
        #expect(resolve(.init(metadataTitle: title, showName: "Example Show", season: "1", episode: "2")) == expected)
    }

    @Test("A title matching the filename is not an episode name")
    func filenameIsNotEpisodeName() {
        #expect(resolve(.init(mediaTitle: "Opaque Name", filename: "Opaque.Name.mkv",
            showName: "Show", season: "1", episode: "2")) == "Show - S01E02")
    }

    @Test("Episode names stay within the label bound")
    func boundedEpisodeName() throws {
        let label = try #require(resolve(.init(
            metadataTitle: String(repeating: "a", count: 500), showName: "Show", season: "1", episode: "2"
        )))
        #expect(label.count == 200)
        #expect(label.hasPrefix("Show - S01E02 - a"))
    }

    @Test("Repeated release tokens cannot cause runaway matching")
    func repeatedReleaseTokensStayFast() {
        let title = "A 1080p " + Array(repeating: "UHD", count: 16).joined(separator: " ") + " !"
        let elapsed = ContinuousClock().measure {
            _ = MPVRecentTitle.resolved(.init(mediaTitle: title))
        }
        #expect(elapsed < .milliseconds(250))
    }

    @Test("Title words and resolutions are not read as episode codes", arguments: [
        ("10x10.2018.1080p.WEB-DL.mkv", "10x10 (2018)"),
        ("Movie.2020.1920x1080.x264.mkv", "Movie (2020)"),
        ("Samsung S21 Edge Review.mp4", "Samsung S21 Edge Review")
    ])
    func avoidsFalseEpisodeCodes(_ filename: String, _ expected: String) {
        #expect(MPVRecentTitle.resolved(.init(mediaTitle: filename, filename: filename)) == expected)
    }

    @Test("Atomic release matching keeps multi-word labels and episode names", arguments: [
        ("Movie.2020.1080p.Extended.Cut.BluRay.x264-GRP.mkv", "Movie (2020)"),
        ("Show.S01E02-1080p.ENG.Subs.x264.mkv", "Show - S01E02"),
        ("12x05 - 2020 Vision.mkv", "S12E05 - 2020 Vision")
    ])
    func keepsReleaseAndEpisodeForms(_ filename: String, _ expected: String) {
        #expect(MPVRecentTitle.resolved(.init(filename: filename)) == expected)
    }
}
