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

        init(
            mediaTitle: String? = nil, filename: String? = nil,
            metadataTitle: String? = nil, showName: String? = nil,
            season: String? = nil, episode: String? = nil
        ) {
            self.mediaTitle = safeText(mediaTitle, limit: 1024)
            self.filename = safeText(filename, limit: 1024)
            self.metadataTitle = safeText(metadataTitle, limit: 1024)
            self.showName = safeText(showName, limit: 200)
            self.season = numericTag(season)
            self.episode = numericTag(episode)
        }

        private enum CodingKeys: String, CodingKey {
            case mediaTitle, filename, metadataTitle, showName, season, episode
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(
                mediaTitle: try? values.decode(String.self, forKey: .mediaTitle),
                filename: try? values.decode(String.self, forKey: .filename),
                metadataTitle: try? values.decode(String.self, forKey: .metadataTitle),
                showName: try? values.decode(String.self, forKey: .showName),
                season: try? values.decode(String.self, forKey: .season),
                episode: try? values.decode(String.self, forKey: .episode)
            )
        }

        var normalized: Self {
            Self(mediaTitle: mediaTitle, filename: filename, metadataTitle: metadataTitle,
                 showName: showName, season: season, episode: episode)
        }

        var isEmpty: Bool { self == Self() }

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
        guard let title else { return nil }
        let cleaned = title.components(separatedBy: .controlCharacters)
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        guard !cleaned.isEmpty else { return nil }
        // Filter before truncating or parsing, so neither can hide a sensitive
        // suffix and turn an unsafe URL/path into an apparently safe title.
        let lower = cleaned.lowercased()
        let isOpaqueURL = URLComponents(string: cleaned)?.scheme != nil
            && !cleaned.contains(": ")
        // A slash can be part of prose (AC/DC). Reject explicit path roots,
        // relative media paths, and compact multi-component paths instead.
        let isPath = ["/", "~/", "./", "../"].contains(where: cleaned.hasPrefix)
            || cleaned.contains("\\")
            || (cleaned.contains("/") && (hasMediaExtension(cleaned)
                || (!cleaned.contains(" ") && cleaned.filter { $0 == "/" }.count > 1)))
        guard !cleaned.contains("://"),
              !cleaned.contains("?"), !cleaned.contains("#"),
              !cleaned.contains("@"), !lower.contains("%3a"),
              !lower.contains("www."), !isPath, !isOpaqueURL else { return nil }
        return String(cleaned.prefix(limit))
    }

    private static func numericTag(_ text: String?) -> String? {
        guard let text, !text.isEmpty, text.count <= 3,
              text.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return text
    }

    static func resolved(_ rawSources: Sources) -> String? {
        let sources = rawSources.normalized
        let title = sources.mediaTitle ?? sources.metadataTitle
        let titleEpisode = title.flatMap(parseEpisode)
        let fileEpisode = sources.filename.flatMap(parseEpisode)

        if let titleEpisode {
            if let show = titleEpisode.show {
                return sanitized("\(show) — \(titleEpisode.code)")
            }
            // Never graft the show from a conflicting filename onto a tag.
            if let fileEpisode, fileEpisode.code == titleEpisode.code,
               let show = fileEpisode.show {
                return sanitized("\(show) — \(titleEpisode.code)")
            }
            if let metadataEpisode = sources.metadataTitle.flatMap(parseEpisode),
               metadataEpisode.code == titleEpisode.code, let show = metadataEpisode.show {
                return sanitized("\(show) — \(titleEpisode.code)")
            }
            if let show = sources.showName,
               metadataCode(sources).map({ $0 == titleEpisode.code }) ?? true {
                return sanitized("\(show) — \(titleEpisode.code)")
            }
            return sanitized(titleEpisode.code)
        }

        // A descriptive title (especially movies/music) outranks a filename.
        // Structured TV tags are stronger evidence when the title is merely
        // the episode name; require both explicit season and episode numbers.
        if let show = sources.showName, let code = metadataCode(sources) {
            return sanitized("\(show) — \(code)")
        }
        if let mediaTitle = sources.mediaTitle, let filename = sources.filename,
           let movieTitle = filenameDerivedMovieTitle(mediaTitle, filename: filename) {
            // mpv or a title script can report a partially cleaned release name
            // as media-title. Matching filename evidence lets embedded metadata
            // outrank that name without displacing an independent display title.
            if let metadataTitle = sources.metadataTitle, parseEpisode(metadataTitle) == nil {
                // Spaced tags can also be release names. Require agreement with
                // the filename before stripping words such as 4K from prose.
                if movieFilenameTitle(metadataTitle, allowSpacedReleaseName: true) == movieTitle {
                    return movieTitle
                }
                return movieFilenameTitle(metadataTitle) ?? sanitized(metadataTitle) ?? movieTitle
            }
            return movieTitle
        }
        if let title { return movieFilenameTitle(title) ?? sanitized(title) }
        if let fileEpisode, let show = fileEpisode.show {
            return sanitized("\(show) — \(fileEpisode.code)")
        }
        return sources.filename.flatMap(movieFilenameTitle) ?? sanitized(sources.filename)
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

    private static func metadataCode(_ sources: Sources) -> String? {
        guard let season = sources.season.flatMap(Int.init), season <= 99,
              let episode = sources.episode.flatMap(Int.init) else { return nil }
        return String(format: "S%02dE%02d", season, episode)
    }

    private struct Episode {
        let show: String?
        let code: String
    }

    private static let episodePattern = try! NSRegularExpression(pattern:
        #"(?i)(?<![\p{L}\p{N}])S([0-9]{1,2})[ ._-]*E([0-9]{1,3})((?:[ ._]*E[0-9]{1,3})*)(?:-E?([0-9]{1,3}))?(?![\p{L}\p{N}])"#)
    private static let alternatePattern = try! NSRegularExpression(pattern:
        #"(?i)(?<![\p{L}\p{N}])([0-9]{1,2})x([0-9]{2,3})(?:-([0-9]{2,3}))?(?![\p{L}\p{N}])"#)
    private static let extraEpisodePattern = try! NSRegularExpression(pattern: #"(?i)E([0-9]{1,3})"#)
    private static let mediaExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "avi", "mov", "webm", "ts", "m2ts", "wmv",
        "mpg", "mpeg", "mp3", "m4a", "flac", "ogg", "opus", "wav", "aac"
    ]

    private static func hasMediaExtension(_ text: String) -> Bool {
        mediaExtensions.contains((text as NSString).pathExtension.lowercased())
    }

    private static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "avi", "mov", "webm", "ts", "m2ts", "wmv", "mpg", "mpeg"
    ]
    // Strong release markers locate a possible boundary. The complete tail
    // must also match, so title words after a marker cannot be discarded.
    private static let movieReleaseTokens =
        #"480p|576p|720p|1080[pi]|1440p|2160p|4320p|4k|8k|UHD|WEB[ ._-]?DL|WEBRip|Blu[ ._-]?Ray|BDRip|BRRip|DVDRip|HDTV|REMUX|x26[45]|H[ ._-]?26[45]|HEVC|AVC|AV1"#
    private static let movieReleasePattern = try! NSRegularExpression(pattern:
        #"(?i)(?<![\p{L}\p{N}])(?:"# + movieReleaseTokens + #")(?![\p{L}\p{N}])"#)
    // Short numeric suffixes are channel counts; four-digit years must stay
    // outside this grammar so a title containing 4K does not lose its year.
    private static let movieReleaseTailPattern = try! NSRegularExpression(pattern:
        #"(?i)^(?:(?:"# + movieReleaseTokens +
        #"|DDP?[0-9]?|DTS|HD|MA|AAC[0-9]?|E?AC3|TRUEHD|ATMOS|DV|HDR10(?:\+|P)?|HDR|SDR|10BIT|8BIT|NF|AMZN|ATV|DSNP|HMAX|PROPER|REPACK|IMAX|HYBRID|[0-9]{1,2})(?=$|[ ._-])|[ ._-])+$"#)
    private static let movieYearPattern = try! NSRegularExpression(pattern:
        #"(?<![\p{L}\p{N}])(?:\(|\[)?((?:19|20)[0-9]{2})(?:\)|\])?(?![\p{L}\p{N}])"#)
    private static let anyEpisodePattern = try! NSRegularExpression(pattern:
        #"(?i)S[0-9]+[ ._-]*E[0-9]+|[0-9]{1,2}x[0-9]{2,3}"#)

    private static func filenameDerivedMovieTitle(_ title: String, filename: String) -> String? {
        guard let movieTitle = movieFilenameTitle(filename),
              movieFilenameTitle(title, allowSpacedReleaseName: true) == movieTitle,
              sanitized(title) != movieTitle else { return nil }
        func comparableStem(_ text: String) -> String {
            let path = text as NSString
            let stem = videoExtensions.contains(path.pathExtension.lowercased())
                ? path.deletingPathExtension : text
            return stem.replacingOccurrences(of: #"[ ._-]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces).lowercased()
        }
        let fileStem = comparableStem(filename)
        let titleStem = comparableStem(title)
        guard fileStem == titleStem || fileStem.hasPrefix(titleStem + " ") else { return nil }
        return movieTitle
    }

    private static func movieFilenameTitle(_ text: String) -> String? {
        movieFilenameTitle(text, allowSpacedReleaseName: false)
    }

    private static func movieFilenameTitle(_ text: String, allowSpacedReleaseName: Bool) -> String? {
        let path = text as NSString
        let hasVideoExtension = videoExtensions.contains(path.pathExtension.lowercased())
        let stem = hasVideoExtension ? path.deletingPathExtension : text
        let value = stem as NSString
        let range = NSRange(location: 0, length: value.length)
        // An unsupported episode code must not accidentally receive movie
        // cleanup, which could discard episode information or release context.
        guard anyEpisodePattern.firstMatch(in: stem, range: range) == nil else { return nil }
        let release = movieReleasePattern.matches(in: stem, range: range).first {
            let tail = value.substring(from: $0.range.location)
            func recognized(_ text: String) -> Bool {
                movieReleaseTailPattern.firstMatch(in: text,
                    range: NSRange(location: 0, length: (text as NSString).length)) != nil
            }
            // Release groups are arbitrary, but only accept one final group
            // after a recognised technical suffix. Unknown prose stays intact.
            return recognized(tail) || recognized(tail.replacingOccurrences(
                of: #"-[a-zA-Z0-9]+$"#, with: "", options: .regularExpression))
        }
        // Metadata without a video extension needs clear release-name syntax.
        // Ordinary prose mentioning 4K/1080p must remain a descriptive title.
        guard hasVideoExtension || (release != nil
            && (stem.contains(".") || stem.contains("_") || allowSpacedReleaseName)) else {
            return nil
        }
        let prefix = release.map { value.substring(to: $0.range.location) } ?? stem
        let separators = CharacterSet(charactersIn: " ._-–—")
        var name = prefix.trimmingCharacters(in: separators)
        guard !name.isEmpty else { return nil }
        var year: String?
        let titleValue = name as NSString
        let years = movieYearPattern.matches(in: name, range: NSRange(location: 0, length: titleValue.length))
        if let lastYear = years.last {
            let suffix = titleValue.substring(from: NSMaxRange(lastYear.range))
                .trimmingCharacters(in: separators)
            let candidate = titleValue.substring(to: lastYear.range.location)
                .trimmingCharacters(in: separators)
            let yearToken = titleValue.substring(with: lastYear.range)
            let explicitlyDelimited = (yearToken.hasPrefix("(") && yearToken.hasSuffix(")"))
                || (yearToken.hasPrefix("[") && yearToken.hasSuffix("]"))
            // A trailing number can itself be the movie's name (1917, 1984,
            // Class of 1984). Require a separate prefix and release evidence
            // or an explicitly bracketed year before formatting it as a year.
            if suffix.isEmpty, !candidate.isEmpty, release != nil || explicitlyDelimited {
                year = titleValue.substring(with: lastYear.range(at: 1))
                name = candidate
            }
        }
        // Spaced filenames can already contain intentional punctuation,
        // e.g. Dr. No (1962). Only compact dotted names treat dots as spaces.
        if !name.contains(" ") {
            name = name.replacingOccurrences(of: ".", with: " ")
        }
        name = name.replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty,
              name.range(of: #"^[a-fA-F0-9]{16,}$"#, options: .regularExpression) == nil else { return nil }
        return sanitized(year.map { "\(name) (\($0))" } ?? name)
    }

    private static func parseEpisode(_ text: String) -> Episode? {
        let value = text as NSString
        let range = NSRange(location: 0, length: value.length)
        let standard = episodePattern.firstMatch(in: text, range: range)
        guard let match = standard ?? alternatePattern.firstMatch(in: text, range: range),
              let season = Int(value.substring(with: match.range(at: 1))),
              let episode = Int(value.substring(with: match.range(at: 2))) else { return nil }
        var code = String(format: "S%02dE%02d", season, episode)
        if standard != nil {
            let extras = value.substring(with: match.range(at: 3))
            for extra in extraEpisodePattern.matches(in: extras, range: NSRange(location: 0, length: (extras as NSString).length)) {
                let number = Int((extras as NSString).substring(with: extra.range(at: 1)))!
                code += String(format: "E%02d", number)
            }
        }
        let endRange = match.range(at: standard != nil ? 4 : 3)
        if endRange.location != NSNotFound, let end = Int(value.substring(with: endRange)) {
            code += String(format: "-%02d", end)
        }
        // Don't shorten a malformed/unsupported multi-episode token.
        let suffix = value.substring(from: NSMaxRange(match.range))
        if suffix.range(of: #"^[ ._-]*[Ee][0-9]|^-[0-9]"#, options: .regularExpression) != nil { return nil }
        // A code embedded in prose isn't sufficient evidence that the prefix
        // is a show name. Filename syntax and explicit label separators are.
        if !hasMediaExtension(text), !suffix.isEmpty,
           suffix.range(of: #"^[ ._-]+(?:[0-9]{3,4}p|WEB|BluRay|HDTV|HDR)\b|^ [–—] "#,
                        options: [.regularExpression, .caseInsensitive]) == nil {
            return nil
        }
        var show = value.substring(to: match.range.location)
        if hasMediaExtension(text) || !show.contains(" ") {
            show = show.replacingOccurrences(of: ".", with: " ")
                .replacingOccurrences(of: "_", with: " ")
        }
        show = show.trimmingCharacters(in: CharacterSet(charactersIn: " ._-–—"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return Episode(show: show.isEmpty ? nil : show, code: code)
    }
}
