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
            if let metadataTitle = sources.metadataTitle, case .absent = episodeEvidence(metadataTitle) {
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
            guard case .absent = episodeEvidence(title), !hasEpisodeMarker(title),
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

    /// Text after a spaced separator names the episode unless it is release
    /// detail, as in `Show - S01E02 - 1080p WEB-DL.mkv`.
    private static func labeledEpisodeName(_ suffix: String) -> String? {
        guard match(labelSeparatorPattern, suffix) != nil else { return nil }
        let name = String(suffix.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, match(movieReleasePattern, name) == nil,
              match(movieReleaseTailPattern, name) == nil,
              !name.contains(where: { "[]{}".contains($0) }) else { return nil }
        return sanitized(name)
    }

    private static func metadataCode(_ sources: Sources) -> String? {
        guard let season = sources.season.flatMap(Int.init), season <= 99,
              let episode = sources.episode.flatMap(Int.init) else { return nil }
        return String(format: "S%02dE%02d", season, episode)
    }

    private struct Episode {
        let show: String?
        let season: Int
        let episodes: [Int]
        let rangeEnd: Int?
        let name: String?

        var code: String {
            let start = String(format: "S%02d", season)
                + episodes.map { String(format: "E%02d", $0) }.joined()
            return start + (rangeEnd.map { String(format: "-%02d", $0) } ?? "")
        }

        func agrees(with sources: Sources) -> Bool {
            if let supplied = sources.season.flatMap(Int.init), supplied != season { return false }
            if let supplied = sources.episode.flatMap(Int.init) {
                return episodes.count == 1 && rangeEnd == nil && supplied == episodes[0]
            }
            return true
        }
    }

    private enum EpisodeEvidence {
        case absent
        case invalid
        case parsed(Episode)
    }

    // Read the entire numeric token before applying bounds. A regex restricted
    // to valid widths can otherwise accept the prefix of a malformed token.
    private static let episodeStartPattern = try! NSRegularExpression(pattern:
        #"(?i)(?<![\p{L}\p{N}])(?:S([0-9]+)[ ._-]*E([0-9]+|(?!\p{L}))|([0-9]+)x([0-9]+))"#)
    // A leading NxM followed by a year names a title, as in 10x10.2018.
    private static let dimensionTitlePattern = try! NSRegularExpression(pattern:
        #"(?i)^[0-9]{1,2}x[0-9]{2,3}(?=[ ._(\[]+(?:19|20)[0-9]{2}(?![0-9]))"#)
    private static let repeatedEpisodePattern = try! NSRegularExpression(pattern: #"(?i)^[ ._]*([ex])([0-9]+)"#)
    private static let alternateRangePattern = try! NSRegularExpression(pattern: #"(?i)^-([0-9]+)x([0-9]+)"#)
    private static let episodeRangePattern = try! NSRegularExpression(pattern: #"(?i)^-E?([0-9]+)"#)
    private static let episodeVersionPattern = try! NSRegularExpression(pattern: #"(?i)^v([0-9]+)"#)
    private static let unfinishedEpisodePattern = try! NSRegularExpression(pattern:
        #"(?i)^(?:[ ._]*[ex](?:[0-9]|$|[ ._-])|-[0-9]|-e(?:[0-9]|$|[ ._-]))"#)
    private static let episodeReleaseSuffixPattern = try! NSRegularExpression(pattern:
        #"(?i)^[ ._-]+(?:[0-9]{3,4}[pi]|WEB|BluRay|HDTV|HDR)\b"#)
    private static let leadingGroupPattern = try! NSRegularExpression(pattern: #"^\[[^\[\]]+\]"#)
    private static let labelSeparatorPattern = try! NSRegularExpression(pattern: #"^ [–—-] .+"#)
    private static let labelPrefixPattern = try! NSRegularExpression(pattern: #".+ [–—-] $"#)
    private static let initialsPattern = try! NSRegularExpression(pattern:
        #"(?<![\p{L}\p{N}])(?:[A-Z]\.){2,}(?:[A-Z](?![\p{L}\p{N}]))?"#)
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
    private static let nameSeparators = CharacterSet(charactersIn: " ._-–—")
    // Strong evidence can start a release suffix. Edition and language words
    // alone cannot, and four-digit years never belong to the suffix grammar.
    private static let resolutionTokens = #"[0-9]{3,4}x[0-9]{3,4}|480[pi]|576[pi]|720[pi]|1080[pi]|1440[pi]|2160[pi]|4320[pi]|4k|8k|UHD"#
    private static let sourceCodecTokens =
        #"WEB[ ._-]*DL|WEB[ ._-]*Rip|(?:UHD)?Blu[ ._-]*Ray|BDRip|BRRip|DVD[ ._-]*Rip|HDTV|PDTV|REMUX|[xH][ ._-]*26[45]|HEVC|AVC|AV1|XviD|DivX|DDP?[0-9]{1,2}(?:[ ._-][0-9])?|E[ ._-]*AC3|AC3|TRUE[ ._-]*HD|DTS(?:[ ._-]*HD)?|AAC[0-9]{0,2}|FLAC|HDCAM|HDTS|CAMRip|TeleSync|DVDScr|HDRip|UHDRip"#
    private static let movieReleaseTokens = resolutionTokens + "|" + sourceCodecTokens
    private static let languageTokens =
        #"English|German|Korean|French|Spanish|Japanese|Hindi|Italian|Russian|Chinese|Mandarin|Cantonese|eng|ger|deu|kor|fre|fra|spa|jpn|hin|ita|rus|chi|zho|Dubbed"#
    private static let subtitleLanguages = #"eng|ger|deu|kor|fre|fra|spa|jpn|hin|ita|rus|chi|zho"#
    // The atomic release tail keeps the first alternative that fits, so
    // multi-word labels must precede their single-word prefixes.
    private static let movieSecondaryTokens =
        #"Dolby[ ._-]+Vision|Director'?s[ ._-]+Cut|Final[ ._-]+Cut|Theatrical(?:[ ._-]+Cut)?|Extended[ ._-]+Cut|Ultimate[ ._-]+Edition|(?:"#
        + subtitleLanguages + #")[ ._-]+Subs?|Subs?[ ._-]+(?:"# + subtitleLanguages + #")|"#
        + #"HDR10(?:\+|P|Plus)?|HDR|SDR|DV|DoVi|[0-9]{1,2}bit|[0-9]{1,2}ch|[0-9]{1,2}(?:[ ._-][0-9])?|Atmos|MA|HD|DDP?|REPACK[0-9]*|PROPER|INTERNAL|LIMITED|MULTI|DUAL|AUDIO|NF|AMZN|DSNP|HMAX|HULU|ATVP?|WEB|UHD|COMPLETE|EXTENDED|UNRATED|REMASTERED|IMAX|HYBRID|"#
        + languageTokens
    private static let movieReleasePattern = try! NSRegularExpression(pattern:
        #"(?i)(?<![\p{L}\p{N}])(?:"# + movieReleaseTokens + #")(?![\p{L}\p{N}])"#)
    // Tokens overlap, so each repetition must be atomic. Otherwise a failed
    // match can retry exponentially many ways to split the same text.
    private static let movieReleaseTailPattern = try! NSRegularExpression(pattern:
        #"(?i)^(?>(?:"# + movieReleaseTokens + "|" + movieSecondaryTokens
        + #")(?=$|[ ._\-\[\](){}])|[ ._\-\[\](){}])++$"#)
    private static let leadingChannelsPattern = try! NSRegularExpression(pattern:
        #"^[ ._\-\[\](){}]*[0-9]{1,2}(?=$|[ ._\-\[\](){}])"#)
    private static let finalGroupPattern = try! NSRegularExpression(pattern:
        #"(?:-[a-zA-Z0-9]+|\[[a-zA-Z0-9]+\]|\([a-zA-Z0-9]+\)|\{[a-zA-Z0-9]+\})$"#)
    private static let dottedGroupPattern = try! NSRegularExpression(pattern:
        #"(?<![ ._\-\[\](){}])[._](?=[0-9]*[a-zA-Z])[a-zA-Z0-9]+$"#)
    private static let sourceCodecPattern = try! NSRegularExpression(pattern:
        #"(?i)(?<![\p{L}\p{N}])(?:"# + sourceCodecTokens + #")(?![\p{L}\p{N}])"#)
    private static let releaseTagPattern = try! NSRegularExpression(pattern:
        #"(?i)(?<![\p{L}\p{N}])(?:"# + movieReleaseTokens + "|" + movieSecondaryTokens + #")(?![\p{L}\p{N}])"#)
    private static let movieYearPattern = try! NSRegularExpression(pattern:
        #"(?<![\p{L}\p{N}])(?:\(([0-9]{4})\)|\[([0-9]{4})\]|([0-9]{4}))(?![\p{L}\p{N}])"#)
    private static let showYearPattern = try! NSRegularExpression(pattern:
        #"^(.*\S)\s+(?:\(([0-9]{4})\)|\[([0-9]{4})\]|\{([0-9]{4})\}|([0-9]{4}))$"#)
    private static let anyEpisodePattern = try! NSRegularExpression(pattern:
        #"(?i)S[0-9]+[ ._-]*E(?:[0-9]+|(?!\p{L}))|(?<![0-9])[0-9]{1,2}x[0-9]{2,3}(?![0-9])"#)

    private static func hasEpisodeMarker(_ text: String) -> Bool {
        match(anyEpisodePattern, text) != nil && match(dimensionTitlePattern, text) == nil
    }

    private static func fullRange(_ text: String) -> NSRange {
        NSRange(location: 0, length: (text as NSString).length)
    }

    private static func match(_ pattern: NSRegularExpression, _ text: String) -> NSTextCheckingResult? {
        pattern.firstMatch(in: text, range: fullRange(text))
    }

    private static func cleanSeparators(_ text: String) -> String {
        var name = text.trimmingCharacters(in: nameSeparators.subtracting(CharacterSet(charactersIn: ".")))
        let finalInitial = initialsPattern.matches(in: name, range: fullRange(name)).last
        let endsInInitials = finalInitial.map { NSMaxRange($0.range) == (name as NSString).length } ?? false
        if !endsInInitials { name = name.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
        if !name.contains(" ") {
            let value = name as NSString
            var pieces: [String] = []
            var end = 0
            for initial in initialsPattern.matches(in: name, range: fullRange(name)) {
                pieces.append(value.substring(with: NSRange(location: end, length: initial.range.location - end))
                    .replacingOccurrences(of: ".", with: " "))
                pieces.append(value.substring(with: initial.range))
                if value.substring(with: initial.range).hasSuffix(".") { pieces.append(" ") }
                end = NSMaxRange(initial.range)
            }
            pieces.append(value.substring(from: end).replacingOccurrences(of: ".", with: " "))
            name = pieces.joined()
        }
        return name.replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func balancedBrackets(_ text: String) -> Bool {
        var stack: [Character] = []
        let closing: [Character: Character] = ["]": "[", ")": "(", "}": "{"]
        for character in text {
            if "[({".contains(character) { stack.append(character) }
            if let opening = closing[character] {
                guard stack.popLast() == opening else { return false }
            }
        }
        return stack.isEmpty
    }

    /// A hyphen or bracket marks a final release group. A dot-joined group
    /// (BluRay.Remux.Group) is one final word, accepted after a movie year
    /// because title words never follow release tags there. Without a year,
    /// one tag can be a title word (The.BluRay.Experiment), so the group also
    /// needs source or codec evidence and at least two tags.
    private enum DottedGroup { case afterYear, unanchored }

    private static func recognizedReleaseTail(_ tail: String, dottedGroup: DottedGroup? = nil) -> Bool {
        guard balancedBrackets(tail), match(leadingChannelsPattern, tail) == nil else { return false }
        let technical: String
        if match(movieReleaseTailPattern, tail) != nil {
            technical = tail
        } else if let group = match(finalGroupPattern, tail) {
            technical = (tail as NSString).substring(to: group.range.location)
            guard match(movieReleaseTailPattern, technical) != nil else { return false }
        } else if let dottedGroup, let group = match(dottedGroupPattern, tail) {
            technical = (tail as NSString).substring(to: group.range.location)
            guard match(movieReleaseTailPattern, technical) != nil else { return false }
            if dottedGroup == .unanchored {
                guard match(sourceCodecPattern, technical) != nil,
                      releaseTagPattern.numberOfMatches(in: technical, range: fullRange(technical)) >= 2
                else { return false }
            }
        } else { return false }
        return match(movieReleasePattern, technical) != nil
    }

    private static func yearValue(_ year: NSTextCheckingResult, in text: NSString, currentYear: Int) -> String? {
        for index in 1...3 where year.range(at: index).location != NSNotFound {
            let token = text.substring(with: year.range(at: index))
            guard let number = Int(token), number >= 1888, number <= currentYear + 1 else { return nil }
            // A bare capture inside mismatched year brackets is not a delimiter.
            if index == 3, year.range.location > 0,
               "([".contains(text.substring(with: NSRange(location: year.range.location - 1, length: 1))) {
                return nil
            }
            return token
        }
        return nil
    }

    private static func releaseStart(in stem: String, currentYear: Int) -> Int? {
        guard balancedBrackets(stem) else { return nil }
        let value = stem as NSString
        // A valid year permits secondary words before the first technical token.
        for year in movieYearPattern.matches(in: stem, range: fullRange(stem)) {
            guard yearValue(year, in: value, currentYear: currentYear) != nil,
                  !cleanSeparators(value.substring(to: year.range.location)).isEmpty else { continue }
            let start = NSMaxRange(year.range)
            let tail = value.substring(from: start)
            if recognizedReleaseTail(tail, dottedGroup: .afterYear) { return start }
        }
        for marker in movieReleasePattern.matches(in: stem, range: fullRange(stem)) {
            var start = marker.range.location
            if start > 0, "[({".contains(value.substring(with: NSRange(location: start - 1, length: 1))) {
                start -= 1
            }
            if recognizedReleaseTail(value.substring(from: start), dottedGroup: .unanchored) { return start }
        }
        return nil
    }

    private static func comparableStem(_ text: String) -> String {
        let path = text as NSString
        let stem = videoExtensions.contains(path.pathExtension.lowercased())
            ? path.deletingPathExtension : text
        return stem.replacingOccurrences(of: #"[ ._-]+"#, with: " ", options: .regularExpression)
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

    private static func movieFilenameTitle(
        _ text: String, currentYear: Int, allowSpacedReleaseName: Bool = false
    ) -> String? {
        let path = text as NSString
        let hasVideoExtension = videoExtensions.contains(path.pathExtension.lowercased())
        // Audio extensions must not become codec tokens in a movie release name.
        if hasMediaExtension(text), !hasVideoExtension { return nil }
        let stem = hasVideoExtension ? path.deletingPathExtension : text
        let value = stem as NSString
        guard case .absent = episodeEvidence(stem), !hasEpisodeMarker(stem) else { return nil }
        let release = releaseStart(in: stem, currentYear: currentYear)
        guard hasVideoExtension || (release != nil
            && (stem.contains(".") || stem.contains("_") || allowSpacedReleaseName)) else { return nil }
        var name = (release.map { value.substring(to: $0) } ?? stem)
            .trimmingCharacters(in: nameSeparators.subtracting(CharacterSet(charactersIn: ".")))
        guard !name.isEmpty else { return nil }
        var year: String?
        let titleValue = name as NSString
        if let lastYear = movieYearPattern.matches(in: name, range: fullRange(name)).last,
           let token = yearValue(lastYear, in: titleValue, currentYear: currentYear) {
            let suffix = titleValue.substring(from: NSMaxRange(lastYear.range)).trimmingCharacters(in: nameSeparators)
            let candidate = titleValue.substring(to: lastYear.range.location)
                .trimmingCharacters(in: nameSeparators.subtracting(CharacterSet(charactersIn: ".")))
            let explicitlyDelimited = lastYear.range(at: 3).location == NSNotFound
            if suffix.isEmpty, !candidate.isEmpty, release != nil || explicitlyDelimited {
                year = token
                name = candidate
            }
        }
        name = cleanSeparators(name)
        guard !name.isEmpty,
              name.range(of: #"^[a-fA-F0-9]{16,}$"#, options: .regularExpression) == nil else { return nil }
        return sanitized(year.map { "\(name) (\($0))" } ?? name)
    }

    private static func parseEpisode(_ text: String, currentYear: Int) -> Episode? {
        guard case .parsed(let episode) = episodeEvidence(text) else { return nil }
        return Episode(show: episode.show.map { displayShow($0, currentYear: currentYear) },
                       season: episode.season, episodes: episode.episodes, rangeEnd: episode.rangeEnd,
                       name: episode.name)
    }

    /// Release names add a premiere year to separate remakes
    /// (`Show.2021.S01E02`). Display it the way movie years are displayed. A
    /// show named only by a year keeps it.
    private static func displayShow(_ show: String, currentYear: Int) -> String {
        guard let found = match(showYearPattern, show),
              let index = (2...5).first(where: { found.range(at: $0).location != NSNotFound }) else { return show }
        let value = show as NSString
        guard let year = Int(value.substring(with: found.range(at: index))),
              year >= 1888, year <= currentYear + 1 else { return show }
        return "\(value.substring(with: found.range(at: 1))) (\(year))"
    }

    private static func episodeEvidence(_ text: String) -> EpisodeEvidence {
        let stem = hasMediaExtension(text) ? (text as NSString).deletingPathExtension : text
        let value = stem as NSString
        guard match(dimensionTitlePattern, stem) == nil else { return .absent }
        // Two long numbers joined by x are a resolution such as 1920x1080.
        let starts = episodeStartPattern.matches(in: stem, range: fullRange(stem)).filter { start in
            start.range(at: 3).location == NSNotFound
                || start.range(at: 3).length < 3 || start.range(at: 4).length < 3
        }
        guard let start = starts.first else { return .absent }
        let alternate = start.range(at: 1).location == NSNotFound
        let seasonText = value.substring(with: start.range(at: alternate ? 3 : 1))
        let episodeText = value.substring(with: start.range(at: alternate ? 4 : 2))
        guard seasonText.count <= 2, let season = Int(seasonText),
              episodeText.count <= 3, episodeText.count >= (alternate ? 2 : 1),
              let firstEpisode = Int(episodeText) else { return .invalid }
        var episodes = [firstEpisode]
        var rangeEnd: Int?
        var end = NSMaxRange(start.range)
        while end < value.length {
            let tail = value.substring(from: end)
            // A hyphen before technical evidence is not an episode range.
            if tail.hasPrefix("-"), recognizedReleaseTail(String(tail.dropFirst())) { break }
            if let repeated = match(repeatedEpisodePattern, tail) {
                let tailValue = tail as NSString
                let marker = tailValue.substring(with: repeated.range(at: 1)).lowercased()
                let number = tailValue.substring(with: repeated.range(at: 2))
                guard rangeEnd == nil, marker == (alternate ? "x" : "e"),
                      number.count <= 3, number.count >= (alternate ? 2 : 1),
                      let episode = Int(number) else { return .invalid }
                episodes.append(episode)
                end += NSMaxRange(repeated.range)
            } else if let range = match(alternateRangePattern, tail) {
                let tailValue = tail as NSString
                let otherSeason = tailValue.substring(with: range.range(at: 1))
                let number = tailValue.substring(with: range.range(at: 2))
                guard alternate, rangeEnd == nil, otherSeason.count <= 2,
                      Int(otherSeason) == season, number.count >= 2, number.count <= 3,
                      let episode = Int(number), episode > episodes.last! else { return .invalid }
                rangeEnd = episode
                end += NSMaxRange(range.range)
            } else if let range = match(episodeRangePattern, tail) {
                let number = (tail as NSString).substring(with: range.range(at: 1))
                guard rangeEnd == nil, number.count <= 3, number.count >= (alternate ? 2 : 1),
                      let episode = Int(number), episode > episodes.last! else { return .invalid }
                rangeEnd = episode
                end += NSMaxRange(range.range)
            } else { break }
        }
        if let version = match(episodeVersionPattern, value.substring(from: end)) {
            let number = (value.substring(from: end) as NSString).substring(with: version.range(at: 1))
            guard !number.hasPrefix("0") else { return .invalid }
            end += NSMaxRange(version.range)
        }
        var suffix = value.substring(from: end)
        if let first = suffix.first, first.isLetter || first.isNumber { return .invalid }
        let technicalSuffix = suffix.hasPrefix("-") && recognizedReleaseTail(String(suffix.dropFirst()))
        if !technicalSuffix, match(unfinishedEpisodePattern, suffix) != nil { return .invalid }
        // A same-season alternate range lies inside the consumed token. Other
        // markers are separate identities and must not be silently discarded.
        if starts.dropFirst().contains(where: { $0.range.location >= end }) { return .invalid }
        var first = start.range.location
        if first > 0 {
            let before = value.substring(with: NSRange(location: first - 1, length: 1))
            if let closing = ["[": "]", "(": ")"][before] {
                guard suffix.hasPrefix(closing) else { return .invalid }
                first -= 1
                end += 1
                suffix = value.substring(from: end)
            }
        }
        let prefix = value.substring(to: first)
        let scriptLabel = match(labelPrefixPattern, prefix) != nil && match(labelSeparatorPattern, suffix) != nil
        let unicodeLabel = suffix.hasPrefix(" — ") || suffix.hasPrefix(" – ")
        // Filenames and explicit labels supply structure. Ordinary prose that
        // merely mentions a code is not sufficient evidence for a show name.
        if !hasMediaExtension(text), !suffix.isEmpty, !scriptLabel, !unicodeLabel,
           match(episodeReleaseSuffixPattern, suffix) == nil { return .absent }
        // A leading bracket before a show name and episode code is a release
        // group ([Group] Show 1x02). Movie titles such as [REC] are unaffected.
        var show = cleanSeparators(prefix)
        if let group = match(leadingGroupPattern, prefix) {
            let rest = cleanSeparators((prefix as NSString).substring(from: NSMaxRange(group.range)))
            if !rest.isEmpty { show = rest }
        }
        return .parsed(Episode(show: show.isEmpty ? nil : show, season: season,
                               episodes: episodes, rangeEnd: rangeEnd,
                               name: labeledEpisodeName(suffix)))
    }
}
