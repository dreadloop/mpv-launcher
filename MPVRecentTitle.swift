import Foundation

/// Local, deterministic history labels. These fields are display evidence,
/// never playback targets; no service lookup or neighbouring-history inference.
enum MPVRecentTitle {
    // Scalar observers avoid sending unrelated comments, descriptions, or
    // other large tag values through the bounded launch-monitoring socket.
    static let metadataKeys = [
        "title", "show", "show_name", "tvshow", "series", "series_name",
        "season_number", "seasonnumber", "season", "episode_number", "episodenumber", "episode"
    ]
    struct Sources: Codable, Equatable, Hashable, Sendable {
        var mediaTitle: String?
        var filename: String?
        var metadataTitle: String?
        var showName: String?
        var season: String?
        var episode: String?
        /// Display strings from an optional mpv script's
        /// `user-data/media-identity` record. They outrank the local resolver.
        var fullTitle: String?
        var shortTitle: String?

        init(
            mediaTitle: String? = nil, filename: String? = nil,
            metadataTitle: String? = nil, showName: String? = nil,
            season: String? = nil, episode: String? = nil,
            fullTitle: String? = nil, shortTitle: String? = nil
        ) {
            self.mediaTitle = safeText(mediaTitle, limit: 1024)
            self.filename = safeText(filename, limit: 1024)
            self.metadataTitle = safeText(metadataTitle, limit: 1024)
            self.showName = safeText(showName, limit: 200)
            self.season = numericTag(season)
            self.episode = numericTag(episode)
            self.fullTitle = identityText(fullTitle)
            self.shortTitle = identityText(shortTitle)
        }

        private enum CodingKeys: String, CodingKey {
            case mediaTitle, filename, metadataTitle, showName, season, episode, fullTitle, shortTitle
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                mediaTitle: try? values.decode(String.self, forKey: .mediaTitle),
                filename: try? values.decode(String.self, forKey: .filename),
                metadataTitle: try? values.decode(String.self, forKey: .metadataTitle),
                showName: try? values.decode(String.self, forKey: .showName),
                season: try? values.decode(String.self, forKey: .season),
                episode: try? values.decode(String.self, forKey: .episode),
                fullTitle: try? values.decode(String.self, forKey: .fullTitle),
                shortTitle: try? values.decode(String.self, forKey: .shortTitle)
            )
        }

        var normalized: Self {
            Self(mediaTitle: mediaTitle, filename: filename, metadataTitle: metadataTitle,
                 showName: showName, season: season, episode: episode,
                 fullTitle: fullTitle, shortTitle: shortTitle)
        }

        static func metadata(_ tags: [String: String]) -> Self {
            // Only retain recognised display fields, not arbitrary tags (which
            // can contain URLs, comments, credentials, or very large values).
            func value(_ names: [String]) -> String? {
                for name in names {
                    let matches = tags.keys.filter { $0.lowercased() == name }.sorted()
                    for key in matches {
                        if let value = safeText(tags[key], limit: 1024) { return value }
                    }
                }
                return nil
            }
            return Self(
                metadataTitle: value(["title"]),
                showName: value(["show", "show_name", "tvshow", "series", "series_name"]),
                season: value(["season_number", "seasonnumber", "season"]),
                episode: value(["episode_number", "episodenumber", "episode"])
            )
        }
    }

    static func sanitized(_ title: String?) -> String? {
        safeText(title, limit: 200)
    }

    private static func safeText(_ title: String?, limit: Int) -> String? {
        guard let cleaned = collapsedText(title) else { return nil }
        // Filter before truncating or parsing, so neither can hide a sensitive
        // suffix and turn an unsafe URL/path into an apparently safe title.
        guard !cleaned.contains("?"), !cleaned.contains("#"), !cleaned.contains("@"),
              !isURLOrPath(cleaned) else { return nil }
        return String(cleaned.prefix(limit))
    }

    /// A media-identity record holds canonical names, and episode titles such
    /// as "Who Are You?" contain query, fragment, or address characters. The
    /// script builds these strings itself, so allow them; URLs and paths stay
    /// rejected.
    private static func identityText(_ title: String?) -> String? {
        guard let cleaned = collapsedText(title), !isURLOrPath(cleaned) else { return nil }
        return String(cleaned.prefix(200))
    }

    private static func collapsedText(_ title: String?) -> String? {
        guard let title else { return nil }
        let cleaned = title.components(separatedBy: .controlCharacters)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func isURLOrPath(_ cleaned: String) -> Bool {
        let lower = cleaned.lowercased()
        let isOpaqueURL = URLComponents(string: cleaned)?.scheme != nil
            && !cleaned.contains(": ")
        // A slash can be part of prose (AC/DC). Reject explicit path roots,
        // relative media paths, and compact multi-component paths instead.
        let isPath = ["/", "~/", "./", "../"].contains(where: cleaned.hasPrefix)
            || cleaned.contains("\\")
            || (cleaned.contains("/") && (hasMediaExtension(cleaned)
                || (!cleaned.contains(" ") && cleaned.filter { $0 == "/" }.count > 1)))
        return cleaned.contains("://") || lower.contains("%3a") || lower.contains("www.")
            || isPath || isOpaqueURL
    }

    private static func numericTag(_ text: String?) -> String? {
        guard let text, !text.isEmpty, text.count <= 3,
              text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return text
    }

    /// The one label a history row shows: a script's canonical name, then a
    /// real title, then a cleaned filename. Episode names are kept when known.
    static func resolved(
        _ rawSources: Sources,
        currentYear: Int = Calendar.current.component(.year, from: Date())
    ) -> String? {
        let sources = rawSources.normalized
        if let identity = sources.fullTitle ?? sources.shortTitle { return identity }
        let title = sources.mediaTitle ?? sources.metadataTitle
        let titleEpisode = title.flatMap { parseEpisode($0, currentYear: currentYear) }
        let fileEpisode = sources.filename.flatMap { parseEpisode($0, currentYear: currentYear) }

        if let titleEpisode {
            if let show = titleEpisode.show {
                return episodeLabel(show: show, code: titleEpisode.code, name: titleEpisode.name)
            }
            // Never graft the show from a conflicting filename onto a tag.
            if let fileEpisode, fileEpisode.code == titleEpisode.code,
               let show = fileEpisode.show {
                return episodeLabel(show: show, code: titleEpisode.code,
                                    name: titleEpisode.name ?? fileEpisode.name)
            }
            if let metadataEpisode = sources.metadataTitle.flatMap({ parseEpisode($0, currentYear: currentYear) }),
               metadataEpisode.code == titleEpisode.code, let show = metadataEpisode.show {
                return episodeLabel(show: show, code: titleEpisode.code,
                                    name: titleEpisode.name ?? metadataEpisode.name)
            }
            if let show = sources.showName,
               titleEpisode.agrees(with: sources) {
                return episodeLabel(
                    show: show, code: titleEpisode.code,
                    name: titleEpisode.name ?? taggedEpisodeName(
                        sources, show: show, code: titleEpisode.code,
                        fileEpisode: fileEpisode, currentYear: currentYear
                    )
                )
            }
            return withEpisodeName(sanitized(titleEpisode.code), titleEpisode.name)
        }

        // A descriptive title (especially movies/music) outranks a filename.
        // Structured TV tags are stronger evidence when the title is merely
        // the episode name; require both explicit season and episode numbers.
        if let show = sources.showName, let code = metadataCode(sources) {
            return episodeLabel(show: show, code: code, name: taggedEpisodeName(
                sources, show: show, code: code, fileEpisode: fileEpisode, currentYear: currentYear
            ))
        }
        if let mediaTitle = sources.mediaTitle, let filename = sources.filename,
           let movieTitle = filenameDerivedMovieTitle(mediaTitle, filename: filename, currentYear: currentYear) {
            // mpv or a title script can report a partially cleaned release name
            // as media-title. Matching filename evidence lets embedded metadata
            // outrank that name without displacing an independent display title.
            if let metadataTitle = sources.metadataTitle, case .absent = episodeEvidence(metadataTitle, currentYear: currentYear) {
                // Spaced tags can also be release names. Require agreement with
                // the filename before stripping words such as 4K from prose.
                if movieFilenameTitle(metadataTitle, currentYear: currentYear, allowSpacedReleaseName: true) == movieTitle {
                    return movieTitle
                }
                return movieFilenameTitle(metadataTitle, currentYear: currentYear) ?? sanitized(metadataTitle) ?? movieTitle
            }
            return movieTitle
        }
        if let title { return movieFilenameTitle(title, currentYear: currentYear) ?? sanitized(title) }
        if let fileEpisode, let show = fileEpisode.show {
            return episodeLabel(show: show, code: fileEpisode.code, name: fileEpisode.name)
        }
        if let fileEpisode, fileEpisode.name != nil {
            return withEpisodeName(sanitized(fileEpisode.code), fileEpisode.name)
        }
        return sources.filename.flatMap { movieFilenameTitle($0, currentYear: currentYear) } ?? sanitized(sources.filename)
    }

    /// Single-target entries can supply a missing filename locally. Never use
    /// a batch's first target as evidence for a later accepted playlist item.
    static func filename(fromTarget target: String) -> String? {
        let name: String
        if target.hasPrefix("/") {
            name = URL(fileURLWithPath: target).lastPathComponent
        } else {
            let nested = target.lowercased().hasPrefix("mpv://")
                ? String(target.dropFirst(6)) : target
            guard let url = URLComponents(string: nested), url.scheme != nil else { return nil }
            if (url.scheme?.lowercased() == "file" && url.path.hasPrefix("/")) || url.host != nil {
                name = (url.path as NSString).lastPathComponent
            } else { return nil }
        }
        guard hasMediaExtension(name) else { return nil }
        return safeText(name, limit: 1024)
    }

    private static func episodeLabel(show: String, code: String, name: String?) -> String? {
        guard let safeShow = sanitized(show), let safeCode = sanitized(code) else { return nil }
        // Reserve room for the episode identity before clipping a long show name.
        let showLimit = 200 - safeCode.count - 3
        guard showLimit > 0 else { return safeCode }
        let shownShow: String
        if safeShow.count > showLimit {
            shownShow = String(safeShow.prefix(showLimit - 1)).trimmingCharacters(in: .whitespaces) + "…"
        } else {
            shownShow = safeShow
        }
        return withEpisodeName("\(shownShow) - \(safeCode)", name)
    }

    private static func withEpisodeName(_ label: String?, _ name: String?) -> String? {
        guard let label, let name else { return label }
        return sanitized("\(label) - \(name)") ?? label
    }

    /// With show and episode tags, a title tag usually holds the episode's
    /// name, otherwise a matching filename may. Release names and the filename
    /// itself don't qualify as a title tag's name.
    private static func taggedEpisodeName(
        _ sources: Sources, show: String, code: String, fileEpisode: Episode?, currentYear: Int
    ) -> String? {
        for title in [sources.metadataTitle, sources.mediaTitle].compactMap({ $0 }) {
            guard case .absent = episodeEvidence(title, currentYear: currentYear), !hasEpisodeMarker(title),
                  !hasMediaExtension(title),
                  movieFilenameTitle(title, currentYear: currentYear, allowSpacedReleaseName: true) == nil,
                  sources.filename.map({ comparableStem($0) != comparableStem(title) }) ?? true,
                  let name = withoutShow(title, show: show).flatMap(sanitized) else { continue }
            return name
        }
        return fileEpisode?.code == code ? fileEpisode?.name : nil
    }

    /// `Show - Pilot` names the episode `Pilot`; `Show (2020)` names only the show.
    private static func withoutShow(_ title: String, show: String) -> String? {
        guard let match = title.range(of: show, options: [.anchored, .caseInsensitive]) else { return title }
        let rest = title[match.upperBound...]
        if rest.isEmpty || rest.hasPrefix(" (") { return nil }
        for separator in [" - ", " – ", " — ", ": "] where rest.hasPrefix(separator) {
            return String(rest.dropFirst(separator.count))
        }
        return title
    }

    private static func metadataCode(_ sources: Sources) -> String? {
        guard let season = sources.season.flatMap(Int.init), season <= 99,
              let episode = sources.episode.flatMap(Int.init) else { return nil }
        return String(format: "S%02dE%02d", season, episode)
    }

    private struct Episode {
        let show: String?
        let season: Int
        let episode: Int
        let multiple: Bool
        let code: String
        let name: String?

        func agrees(with sources: Sources) -> Bool {
            if let supplied = sources.season.flatMap(Int.init), supplied != season { return false }
            if let supplied = sources.episode.flatMap(Int.init) { return !multiple && supplied == episode }
            return true
        }
    }

    private enum EpisodeEvidence {
        case absent
        case invalid
        case parsed(Episode)
    }

    // MPVReleaseName holds the grammar shared with TitleOracle. The rules below
    // are the launcher's own: unlike TitleOracle, it also reads titles, which
    // can be prose, and it labels names TitleOracle leaves alone.

    // A leading NxM followed by a year names a title, as in 10x10.2018.
    private static let dimensionTitlePattern = try! NSRegularExpression(pattern:
        #"(?i)^[0-9]{1,2}x[0-9]{2,3}(?=[ ._(\[]+(?:19|20)[0-9]{2}(?![0-9]))"#)
    private static let episodeReleaseSuffixPattern = try! NSRegularExpression(pattern:
        #"(?i)^[ ._-]+(?:[0-9]{3,4}[pi]|WEB|BluRay|HDTV|HDR)\b"#)
    private static let labelSeparatorPattern = try! NSRegularExpression(pattern: #"^ [–—-] .+"#)
    private static let labelPrefixPattern = try! NSRegularExpression(pattern: #".+ [–—-] $"#)
    private static let anyEpisodePattern = try! NSRegularExpression(pattern:
        #"(?i)S[0-9]+[ ._-]*E(?:[0-9]+|(?!\p{L}))|(?<![0-9])[0-9]{1,2}x[0-9]+(?![0-9])"#)
    private static let hashWordPattern = try! NSRegularExpression(pattern:
        #"(?<![A-Za-z0-9])[0-9A-Fa-f]{16,}(?![A-Za-z0-9])"#)
    private static let mediaExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "avi", "mov", "webm", "ts", "m2ts", "wmv",
        "mpg", "mpeg", "mp3", "m4a", "flac", "ogg", "opus", "wav", "aac"
    ]

    private static func hasMediaExtension(_ text: String) -> Bool {
        mediaExtensions.contains((text as NSString).pathExtension.lowercased())
    }

    // TitleOracle titles only video, so audio names keep their own label.
    private static func isAudio(_ text: String) -> Bool {
        hasMediaExtension(text) && !MPVReleaseName.hasVideoExtension(text)
    }

    private static func hasEpisodeMarker(_ text: String) -> Bool {
        match(anyEpisodePattern, text) != nil && match(dimensionTitlePattern, text) == nil
    }

    private static func match(_ pattern: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
        pattern.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length))
    }

    private static func release(_ text: String, currentYear: Int) -> MPVReleaseName.Result {
        MPVReleaseName.parse(text, currentYear: currentYear,
                             allowEpisodes: match(dimensionTitlePattern, MPVReleaseName.stem(text)) == nil)
    }

    private static func comparableStem(_ text: String) -> String {
        MPVReleaseName.stem(text).replacingOccurrences(of: #"[ ._-]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces).lowercased()
    }

    private static func filenameDerivedMovieTitle(_ title: String, filename: String, currentYear: Int) -> String? {
        guard let movieTitle = movieFilenameTitle(filename, currentYear: currentYear),
              movieFilenameTitle(title, currentYear: currentYear, allowSpacedReleaseName: true) == movieTitle,
              sanitized(title) != movieTitle else { return nil }
        let fileStem = comparableStem(filename)
        let titleStem = comparableStem(title)
        guard fileStem == titleStem || fileStem.hasPrefix(titleStem + " ") else { return nil }
        return movieTitle
    }

    /// Text without a video extension is a release name only with release
    /// detail, and spaced text only when the caller has matching evidence.
    private static func movieFilenameTitle(
        _ text: String, currentYear: Int, allowSpacedReleaseName: Bool = false
    ) -> String? {
        guard !isAudio(text) else { return nil }
        let video = MPVReleaseName.hasVideoExtension(text)
        switch release(text, currentYear: currentYear) {
        case .movie(let movie):
            guard video || (movie.release
                && (text.contains(".") || text.contains("_") || allowSpacedReleaseName)) else { return nil }
            return sanitized(movie.display)
        case .episode:
            return nil
        case .absent, .invalid:
            // TitleOracle leaves an unrecognised filename alone. A history row
            // still reads better cleaned, unless the name holds an episode
            // marker or a hash the grammar rejected.
            let stem = MPVReleaseName.stem(text)
            guard video, !hasEpisodeMarker(stem), match(hashWordPattern, stem) == nil else { return nil }
            let name = MPVReleaseName.cleanedUnrecognized(text)
            return name.isEmpty ? nil : sanitized(name)
        }
    }

    private static func parseEpisode(_ text: String, currentYear: Int) -> Episode? {
        guard case .parsed(let episode) = episodeEvidence(text, currentYear: currentYear) else { return nil }
        return episode
    }

    private static func episodeEvidence(_ text: String, currentYear: Int) -> EpisodeEvidence {
        guard !isAudio(text) else { return .absent }
        switch release(text, currentYear: currentYear) {
        case .invalid:
            // The grammar also rejects hashes and other unsafe text. Only a
            // malformed or repeated episode code is invalid episode evidence.
            return hasEpisodeMarker(text) ? .invalid : .absent
        case .episode(let episode):
            // Filenames supply structure. Other text also needs an explicit
            // label or release detail after the code: an ordinary sentence
            // that mentions a code is no evidence for a show name.
            let suffix = episode.suffix
            let scriptLabel = match(labelPrefixPattern, episode.prefix) != nil
                && match(labelSeparatorPattern, suffix) != nil
            if !MPVReleaseName.hasVideoExtension(text), !suffix.isEmpty, !scriptLabel,
               !suffix.hasPrefix(" — "), !suffix.hasPrefix(" – "),
               match(episodeReleaseSuffixPattern, suffix) == nil { return .absent }
            return .parsed(Episode(show: episode.displayShow, season: episode.season,
                                   episode: episode.episode, multiple: episode.multiple,
                                   code: episode.code, name: episode.episodeTitle))
        case .absent, .movie:
            return .absent
        }
    }
}
