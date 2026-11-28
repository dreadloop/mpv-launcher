import Foundation

/// The filename grammar of TitleOracle, an mpv title script, ported so the
/// launcher cleans release names the same way without that script installed.
/// Keep the two in step: a grammar fix belongs in both, with the same case in
/// each test table. TitleOracle's optional GuessIt hints are not ported, so this
/// matches its built-in result.
///
/// Lua patterns match bytes with ASCII character classes. This port reads a
/// Latin-1 view of the UTF-8 bytes, so every index is a byte offset as in Lua
/// and a multibyte character never matches an ASCII class.
enum MPVReleaseName {
    struct Episode: Equatable {
        /// Nil when the name starts with the episode code.
        var show: String?
        var year: Int?
        var season: Int
        var episode: Int
        /// `S01E02`, `S01E02E03` or `S01E02-E04`.
        var code: String
        var multiple: Bool
        var episodeTitle: String?
        /// The text around the code, brackets included in the code.
        var prefix: String
        var suffix: String

        var displayShow: String? {
            show.map { name in year.map { "\(name) (\($0))" } ?? name }
        }
    }

    struct Movie: Equatable {
        var name: String
        var year: Int?
        /// True when a release suffix was removed, as opposed to a bare
        /// bracketed year.
        var release: Bool

        var display: String { year.map { "\(name) (\($0))" } ?? name }
    }

    enum Result: Equatable {
        case absent
        /// Malformed or conflicting episode evidence, or a hash-like name.
        case invalid
        case episode(Episode)
        case movie(Movie)
    }

    static let videoExtensions: Set<String> = Set(("mkv mp4 avi m4v mov wmv ts m2ts webm mpg mpeg ogm ogv flv vob "
        + "3gp 3g2 asf divx rm rmvb mts m2v mk3d mxf f4v dav evo iso").split(separator: " ").map(String.init))

    static func hasVideoExtension(_ text: String) -> Bool {
        extensionRange(Array(text.utf8)) != nil
    }

    /// The text without a recognised video extension.
    static func stem(_ text: String) -> String {
        let bytes = Array(text.utf8)
        guard let range = extensionRange(bytes) else { return text }
        return string(bytes[..<(range.lowerBound - 1)])
    }

    /// TitleOracle's separator cleanup: underscores and compact dots become
    /// spaces, uppercase initials such as `S.W.A.T.` keep their dots, and
    /// edge separators and open brackets are trimmed.
    static func clean(_ text: String) -> String {
        string(clean(Array(text.utf8)))
    }

    /// The launcher's label for a name `parse` leaves alone, which TitleOracle
    /// would show unchanged: separators cleaned, and a trailing release suffix
    /// removed when it starts at a resolution, source, or codec tag. Edition and
    /// language words alone can be title words, so they stay.
    static func cleanedUnrecognized(_ text: String) -> String {
        let text = Text(Array(stem(text).utf8))
        var pos = 0
        while pos < text.count {
            if text.bytes[pos] == 91, let block = countedLanguageBlock(at: pos + 1, in: text) {
                pos += block + 1
                continue
            }
            if marker(at: pos, in: text)?.evidence == true, releaseTail(text, at: pos, mode: .repeated).valid {
                return string(clean(Array(text.bytes[..<pos])))
            }
            pos += 1
        }
        return string(clean(text.bytes))
    }

    /// `allowEpisodes: false` reads the name only as a movie.
    static func parse(_ filename: String, currentYear: Int, allowEpisodes: Bool = true) -> Result {
        let bytes = Array(filename.utf8)
        guard safeText(bytes, limit: 4096) != nil else { return .invalid }
        var stem = bytes
        if let range = extensionRange(bytes) { stem = Array(bytes[..<(range.lowerBound - 1)]) }
        let text = Text(stem)
        if allowEpisodes {
            var found: EpisodeMatch?
            var pos = 0
            while pos < stem.count {
                switch episode(at: pos, in: text) {
                case .invalid: return .invalid
                case .found(let match):
                    if found != nil { return .invalid }
                    found = match
                    pos = match.end
                case .none: pos += 1
                }
            }
            if let found { return episode(found, in: stem, currentYear: currentYear) }
        }
        return movie(text, currentYear: currentYear)
    }
}

// MARK: - Byte helpers

private extension MPVReleaseName {
    static let dashes: [[UInt8]] = ["–", "—", "−"].map { Array($0.utf8) }
    static let languageCodes: Set<String> = Set(
        "eng ger deu kor fre fra spa jpn hin ita rus ukr chi zho".split(separator: " ").map(String.init))

    static func isDigit(_ byte: UInt8?) -> Bool { byte.map { $0 >= 48 && $0 <= 57 } ?? false }
    static func isUpper(_ byte: UInt8?) -> Bool { byte.map { $0 >= 65 && $0 <= 90 } ?? false }
    static func isLetter(_ byte: UInt8?) -> Bool { byte.map { ($0 | 0x20) >= 97 && ($0 | 0x20) <= 122 } ?? false }
    static func isAlnum(_ byte: UInt8?) -> Bool { isDigit(byte) || isLetter(byte) }
    static func isHex(_ byte: UInt8) -> Bool { isDigit(byte) || ((byte | 0x20) >= 97 && (byte | 0x20) <= 102) }
    static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || (byte >= 9 && byte <= 13) }
    static func lowered(_ byte: UInt8) -> UInt8 { isUpper(byte) ? byte + 32 : byte }

    static func at(_ bytes: [UInt8], _ index: Int) -> UInt8? {
        index >= 0 && index < bytes.count ? bytes[index] : nil
    }

    /// An absent character or ASCII punctuation, space, or control.
    static func boundary(_ byte: UInt8?) -> Bool {
        guard let byte else { return true }
        return byte < 128 && !isAlnum(byte)
    }

    static func hasBytes(_ bytes: [UInt8], _ prefix: [UInt8], at index: Int) -> Bool {
        index >= 0 && index + prefix.count <= bytes.count
            && bytes[index..<(index + prefix.count)].elementsEqual(prefix)
    }

    static func beforeBoundary(_ bytes: [UInt8], _ pos: Int) -> Bool {
        boundary(at(bytes, pos - 1)) || dashes.contains { hasBytes(bytes, $0, at: pos - $0.count) }
    }

    static func afterBoundary(_ bytes: [UInt8], _ pos: Int) -> Bool {
        boundary(at(bytes, pos)) || dashes.contains { hasBytes(bytes, $0, at: pos) }
    }

    static func string<C: Collection>(_ bytes: C) -> String where C.Element == UInt8 {
        String(decoding: bytes, as: UTF8.self)
    }

    static func extensionRange(_ bytes: [UInt8]) -> Range<Int>? {
        guard let dot = bytes.lastIndex(of: 46), dot + 1 < bytes.count,
              bytes[(dot + 1)...].allSatisfy({ isAlnum($0) }) else { return nil }
        let ext = string(bytes[(dot + 1)...].map(lowered))
        return videoExtensions.contains(ext) ? (dot + 1)..<bytes.count : nil
    }

    static func digitsEnd(_ bytes: [UInt8], from start: Int) -> Int {
        var end = start
        while isDigit(at(bytes, end)) { end += 1 }
        return end
    }

    static func number(_ digits: ArraySlice<UInt8>) -> Int {
        digits.reduce(0) { $0 &* 10 &+ Int($1 - 48) }
    }

    static func twoDigits(_ value: Int) -> String { String(format: "%02d", value) }

    /// `[%s._%-%[%]%(%){}]+` from `start`.
    static func separatorRun(_ bytes: [UInt8], from start: Int) -> Int {
        var end = start
        while let byte = at(bytes, end), isSpace(byte) || "._-[](){}".utf8.contains(byte) { end += 1 }
        return end - start
    }

    /// `^%d+[ ._%-]?%d*$`: a channel count can follow evidence, not start it.
    static func isNumericToken(_ token: ArraySlice<UInt8>) -> Bool {
        var index = token.startIndex
        guard index < token.endIndex, isDigit(token[index]) else { return false }
        while index < token.endIndex, isDigit(token[index]) { index += 1 }
        if index < token.endIndex, " ._-".utf8.contains(token[index]) { index += 1 }
        while index < token.endIndex, isDigit(token[index]) { index += 1 }
        return index == token.endIndex
    }

    static func safeText(_ bytes: [UInt8], limit: Int) -> String? {
        guard bytes.count <= limit, !bytes.contains(where: { $0 < 32 || $0 == 127 }) else { return nil }
        var collapsed: [UInt8] = []
        for byte in bytes {
            if isSpace(byte) {
                if let last = collapsed.last, last != 32 { collapsed.append(32) }
            } else {
                collapsed.append(byte)
            }
        }
        if collapsed.last == 32 { collapsed.removeLast() }
        guard !collapsed.isEmpty, collapsed.count < 16 || !collapsed.allSatisfy(isHex) else { return nil }
        return string(collapsed)
    }

    static func trimEdges(_ input: [UInt8]) -> [UInt8] {
        var text = ArraySlice(input)
        var previous: ArraySlice<UInt8>
        repeat {
            previous = text
            while let first = text.first, isSpace(first) || first == 46 || first == 95 || first == 45 {
                text = text.dropFirst()
            }
            while let last = text.last, isSpace(last) || last == 45 { text = text.dropLast() }
            for dash in dashes {
                if text.starts(with: dash) { text = text.dropFirst(dash.count) }
                if text.count >= dash.count, text.suffix(dash.count).elementsEqual(dash) {
                    text = text.dropLast(dash.count)
                }
            }
        } while text != previous
        return Array(text)
    }

    static func clean(_ input: [UInt8]) -> [UInt8] {
        // Spaced prose already uses dots as punctuation. Compact filenames use
        // dots as separators, except for uppercase initials such as S.W.A.T.
        var text = trimEdges(input)
        let spaced = text.contains(where: isSpace)
        text = text.map { $0 == 95 ? 32 : $0 }
        var parts: [UInt8] = []
        var pos = 0
        while pos < text.count {
            var last = pos
            if beforeBoundary(text, pos), isUpper(text[pos]) {
                while at(text, last + 1) == 46, isUpper(at(text, last + 2)), boundary(at(text, last + 3)) {
                    last += 2
                }
            }
            if last > pos {
                let dot = at(text, last + 1) == 46
                parts += text[pos...last]
                if dot { parts += [46, 32] }
                pos = last + (dot ? 2 : 1)
            } else {
                parts.append(text[pos] == 46 && !spaced ? 32 : text[pos])
                pos += 1
            }
        }
        var collapsed: [UInt8] = []
        for byte in parts {
            if isSpace(byte) {
                if collapsed.last != 32 { collapsed.append(32) }
            } else {
                collapsed.append(byte)
            }
        }
        text = trimEdges(collapsed)
        // Open brackets belong to a removed year or technical suffix.
        while let last = text.last, isSpace(last) || last == 91 || last == 40 || last == 123 { text.removeLast() }
        let count = text.count
        let initials = count >= 4 && isUpper(text[count - 4]) && text[count - 3] == 46
            && isUpper(text[count - 2]) && text[count - 1] == 46
        if !initials { while text.last == 46 { text.removeLast() } }
        return trimEdges(text)
    }

    static func validYear(_ year: Int, _ currentYear: Int) -> Bool {
        year >= 1888 && year <= currentYear + 1
    }
}

// MARK: - Release suffixes

private extension MPVReleaseName {
    struct Marker {
        var size: Int
        var evidence: Bool
        var identifying: Bool
        var sourceCodec: Bool
    }

    /// How a dot-joined final word can be a release group. A hyphen or opening
    /// bracket marks a final release group. A dot-joined group (BluRay.Remux.Group) is
    /// one final word, accepted in `evidence` mode after a movie year, where
    /// title words never follow release tags; in `identifying` mode after an
    /// episode code, where a title can follow a resolution
    /// (S01E02.1080p.Experiment) but not source or codec evidence; and in
    /// `repeated` mode for unanchored tails, where one tag can be a title word
    /// (The.BluRay.Experiment), so it also needs at least two tags.
    enum DottedGroup { case evidence, identifying, repeated, none }

    final class Text {
        let bytes: [UInt8]
        let lower: [UInt8]
        let view: NSString
        var markers: [Int: Marker?] = [:]

        init(_ bytes: [UInt8]) {
            self.bytes = bytes
            lower = bytes.map(MPVReleaseName.lowered)
            var scalars = String.UnicodeScalarView()
            scalars.append(contentsOf: lower.map { Unicode.Scalar($0) })
            view = String(scalars) as NSString
        }

        var count: Int { bytes.count }

        func lowerHas(_ prefix: String, at index: Int) -> Bool {
            MPVReleaseName.hasBytes(lower, Array(prefix.utf8), at: index)
        }

        func matchLength(_ pattern: NSRegularExpression, at pos: Int) -> Int? {
            guard pos < count else { return nil }
            return pattern.firstMatch(in: view as String, options: .anchored,
                                      range: NSRange(location: pos, length: count - pos))?.range.length
        }
    }

    struct Pattern {
        let regex: NSRegularExpression
        /// Bytes a match can start with, checked before the regex runs.
        let first: Set<UInt8>
    }

    // Every pattern starts with a literal character or `[0-9]`.
    static func patterns(_ sources: [String]) -> [Pattern] {
        sources.map { source in
            let first: Set<UInt8> = source.hasPrefix("[0-9]") ? Set(48...57) : [source.utf8.first!]
            return Pattern(regex: try! NSRegularExpression(pattern: source), first: first)
        }
    }

    // Lowercase patterns, tried separately in TitleOracle's order. The longest
    // match that ends at a boundary wins; ties keep the earlier list.
    static let separator = "[ ._\\-]"
    static let resolutions = patterns(["[0-9]{3,4}x[0-9]{3,4}", "480[pi]", "576[pi]", "720[pi]", "1080[pi]", "1440[pi]",
        "2160[pi]", "4320[pi]", "4k", "8k"])
    static let strong = patterns([
        "web\(separator)*dl", "web\(separator)*rip", "blu\(separator)*ray", "bdrip", "brrip",
        "dvd\(separator)*rip", "hdtv", "pdtv", "bdremux", "remux", "x\(separator)*264", "x\(separator)*265",
        "h\(separator)*264", "h\(separator)*265", "hevc", "avc", "av1", "xvid", "divx",
        "ddp?a?[0-9][0-9]?\(separator)[0-9]", "ddp?a?[0-9][0-9]?", "e\(separator)*ac3", "ac3",
        "true\(separator)*hd", "dts\(separator)*hd", "dts", "aac[0-9]?[0-9]?", "flac", "hdcam", "hdts",
        "camrip", "telesync", "dvdscr", "hdrip", "uhdrip", "uhdblu\(separator)*ray"
    ])
    static let groups = patterns(["rarbg", "yify", "yts\(separator)mx", "yts\(separator)lt", "yts\(separator)ag"])
    // Subtitle labels need an adjacent language code. A bare "Sub" can be an
    // episode title and must survive even when a resolution follows it.
    static let secondary = patterns([
        "hdr10\\+", "hdr10plus", "hdr10p", "hdr10", "hdr", "sdr", "dv", "dovi", "dolby\(separator)+vision",
        "[0-9][0-9]?bit", "[0-9][0-9]?ch", "[0-9][0-9]?\(separator)[0-9]", "[0-9][0-9]?", "atmos", "ma", "hd",
        "ddp?", "repack[0-9]*", "proper", "internal", "limited", "multi", "dual", "audio",
        "nf", "amzn", "dsnp", "disney\\+", "disney\(separator)*plus", "hmax", "hulu", "atvp", "atv", "web",
        "uhd", "complete", "extended", "unrated", "remastered", "imax", "director'?s\(separator)+cut",
        "final\(separator)+cut", "theatrical\(separator)+cut", "extended\(separator)+cut", "theatrical",
        "ultimate\(separator)+edition", "english", "german", "korean", "french", "spanish",
        "japanese", "hindi", "italian", "russian", "ukrainian", "chinese", "mandarin", "cantonese",
        "eng", "ger", "deu", "kor", "fre", "fra", "spa", "jpn", "hin", "ita", "rus",
        "ukr", "chi", "zho", "dubbed"
    ] + "eng ger deu kor fre fra spa jpn hin ita rus ukr chi zho".split(separator: " ").flatMap {
        ["\($0)\(separator)+subs?", "subs?\(separator)+\($0)"]
    })

    static func marker(at pos: Int, in text: Text) -> Marker? {
        if let cached = text.markers[pos] { return cached }
        let found = computeMarker(at: pos, in: text)
        text.markers[pos] = found
        return found
    }

    static func computeMarker(at pos: Int, in text: Text) -> Marker? {
        guard pos < text.count, beforeBoundary(text.bytes, pos) else { return nil }
        // A leading HYBRID never opens a release suffix.
        if text.lowerHas("hybrid", at: pos), afterBoundary(text.bytes, pos + 6) { return nil }
        var best: Marker?
        let start = text.lower[pos]
        func check(_ list: [Pattern], evidence: Bool, identifying: Bool, sourceCodec: Bool) {
            for pattern in list where pattern.first.contains(start) {
                guard let size = text.matchLength(pattern.regex, at: pos), size > 0,
                      boundary(at(text.bytes, pos + size)), size > (best?.size ?? 0) else { continue }
                best = Marker(size: size, evidence: evidence, identifying: identifying, sourceCodec: sourceCodec)
            }
        }
        check(resolutions, evidence: true, identifying: false, sourceCodec: false)
        check(strong, evidence: true, identifying: true, sourceCodec: true)
        check(groups, evidence: true, identifying: true, sourceCodec: false)
        check(secondary, evidence: false, identifying: false, sourceCodec: false)
        return best
    }

    /// A bracketed language count such as `[2xUKR_ENG]`, read from the byte
    /// after `[`. Returns its length including `]`.
    static func countedLanguageBlock(at pos: Int, in text: Text) -> Int? {
        guard pos > 0, at(text.bytes, pos - 1) == 91 else { return nil }
        var end = pos
        while let byte = at(text.lower, end), byte != 91, byte != 93 { end += 1 }
        guard end > pos, at(text.lower, end) == 93 else { return nil }
        let block = Array(text.lower[pos..<end])
        func counted(_ token: [UInt8]) -> Bool {
            guard let first = token.first, first >= 49, first <= 57 else { return false }
            return at(token, 1) == 120 || (isDigit(at(token, 1)) && at(token, 2) == 120)
        }
        guard counted(block),
              block.allSatisfy({ isAlnum($0) || isSpace($0) || "._+-".utf8.contains($0) }) else { return nil }
        for token in block.split(whereSeparator: { isSpace($0) || "._+-".utf8.contains($0) }) {
            let token = Array(token)
            var language = string(token)
            // `^[1-9]%d?x(%a%a%a)$`: one or two count digits, x, three letters.
            let letters = token.count - 3
            if letters >= 2, letters <= 3, token[0] >= 49, token[0] <= 57,
               letters == 2 || isDigit(token[1]), token[letters - 1] == 120,
               token[letters...].allSatisfy({ isLetter($0) }) {
                language = string(token[letters...])
            }
            guard languageCodes.contains(language) else { return nil }
        }
        return block.count + 1
    }

    static func finalGroup(_ group: ArraySlice<UInt8>, separators: ArraySlice<UInt8>, evidence: Bool,
                           identifying: Bool, mode: DottedGroup, tags: Int) -> Bool {
        guard evidence else { return false }
        if separators.contains(where: { $0 == 45 || $0 == 91 || $0 == 40 || $0 == 123 }) {
            guard let first = group.first, isAlnum(first) else { return false }
            return group.allSatisfy { isAlnum($0) || $0 == 46 || $0 == 95 || $0 == 45 }
        }
        return (separators.elementsEqual([46]) || separators.elementsEqual([95]))
            && !group.isEmpty && group.allSatisfy({ isAlnum($0) }) && group.contains(where: { isLetter($0) })
            && (mode == .evidence || (identifying && (mode == .identifying || (mode == .repeated && tags >= 2))))
    }

    /// Whether the text from `pos` to the end is a release suffix, and whether
    /// it includes identifying (source, codec, or group) evidence.
    static func releaseTail(_ text: Text, at start: Int, mode: DottedGroup) -> (valid: Bool, identifying: Bool) {
        guard let first = marker(at: start, in: text) else { return (false, false) }
        let token = text.bytes[start..<(start + first.size)]
        // Numeric channel counts can follow technical evidence, never introduce it.
        if isNumericToken(token) { return (false, false) }
        // Release names write the source tag as WEB or web. A title-case Web is
        // a title word (A Spider Web 2160p) unless it follows a movie year.
        if mode != .evidence, token.elementsEqual("Web".utf8) { return (false, false) }
        var evidence = first.evidence, identifying = first.identifying, sourceCodec = first.sourceCodec
        var pos = start + first.size
        var tags = 1
        while pos < text.count {
            let separatorCount = separatorRun(text.bytes, from: pos)
            let separators = text.bytes[pos..<(pos + separatorCount)]
            pos += separatorCount
            if pos >= text.count { return (evidence, identifying) }
            var size: Int?
            var next: Marker?
            // Counted language blocks need preceding technical evidence.
            if evidence { size = countedLanguageBlock(at: pos, in: text) }
            if size == nil {
                // HYBRID belongs to a release tail only after source or codec evidence.
                if text.lowerHas("hybrid", at: pos), afterBoundary(text.bytes, pos + 6) {
                    guard sourceCodec else { return (false, false) }
                    size = 6
                } else if let marker = marker(at: pos, in: text) {
                    next = marker
                    size = marker.size
                }
            }
            if let size {
                if isNumericToken(text.bytes[pos..<(pos + size)]), !evidence { return (false, false) }
                pos += size
                tags += 1
                if let next {
                    evidence = evidence || next.evidence
                    identifying = identifying || next.identifying
                    sourceCodec = sourceCodec || next.sourceCodec
                }
            } else {
                // An arbitrary final group needs preceding technical evidence.
                var group = text.bytes[pos...]
                while let last = group.last, last == 93 || last == 41 || last == 125 { group = group.dropLast() }
                for word in group.split(whereSeparator: { $0 == 46 || $0 == 95 || $0 == 45 })
                where word.count == 4 && word.allSatisfy({ isDigit($0) }) {
                    return (false, false)
                }
                return (finalGroup(group, separators: separators, evidence: evidence,
                                   identifying: identifying, mode: mode, tags: tags), identifying)
            }
        }
        return (evidence, identifying)
    }

    static func stripRelease(_ text: Text, requireIdentity: Bool) -> (text: [UInt8], stripped: Bool) {
        var pos = 0
        while pos < text.count {
            // A counted block cannot open a suffix, even at an inner ENG token.
            if text.bytes[pos] == 91, let block = countedLanguageBlock(at: pos + 1, in: text) {
                pos += block + 1
                continue
            }
            let tail = releaseTail(text, at: pos, mode: .repeated)
            if tail.valid, !requireIdentity || tail.identifying { return (Array(text.bytes[..<pos]), true) }
            pos += 1
        }
        return (text.bytes, false)
    }
}

// MARK: - Episodes and movies

private extension MPVReleaseName {
    struct EpisodeMatch {
        var start: Int
        var end: Int
        var code: String
        var season: Int
        var episode: Int
        var multiple: Bool
    }

    enum EpisodeCandidate {
        case none
        case invalid
        case found(EpisodeMatch)
    }

    static func skipping(_ bytes: [UInt8], from start: Int, _ characters: String) -> Int {
        var end = start
        while let byte = at(bytes, end), characters.utf8.contains(byte) { end += 1 }
        return end
    }

    // Read the entire numeric token before applying bounds, so a malformed
    // token never yields a valid prefix.
    static func episode(at pos: Int, in text: Text) -> EpisodeCandidate {
        guard beforeBoundary(text.bytes, pos) else { return .none }
        let lower = text.lower
        var seasonDigits: Range<Int>?, episodeDigits: Range<Int>?
        if at(lower, pos) == 115 {
            let seasonEnd = digitsEnd(lower, from: pos + 1)
            let marker = skipping(lower, from: seasonEnd, " ._-")
            if seasonEnd > pos + 1, at(lower, marker) == 101 {
                let episodeEnd = digitsEnd(lower, from: marker + 1)
                if episodeEnd > marker + 1 {
                    seasonDigits = (pos + 1)..<seasonEnd
                    episodeDigits = (marker + 1)..<episodeEnd
                } else {
                    return .invalid
                }
            }
        }
        if seasonDigits == nil {
            let seasonEnd = digitsEnd(lower, from: pos)
            if seasonEnd > pos, at(lower, seasonEnd) == 120 {
                let episodeEnd = digitsEnd(lower, from: seasonEnd + 1)
                if episodeEnd > seasonEnd + 1 {
                    seasonDigits = pos..<seasonEnd
                    episodeDigits = (seasonEnd + 1)..<episodeEnd
                }
            }
        }
        guard let seasonDigits, let episodeDigits else { return .none }
        // Two long numbers joined by x are a resolution such as 1920x1080.
        if seasonDigits.count > 2, episodeDigits.count > 2, lower[pos] != 115 { return .none }
        guard seasonDigits.count <= 2, episodeDigits.count <= 3 else { return .invalid }
        let season = number(lower[seasonDigits]), firstEpisode = number(lower[episodeDigits])
        var code = "S\(twoDigits(season))E\(twoDigits(firstEpisode))"
        var end = episodeDigits.upperBound
        var lastEpisode = firstEpisode, multiple = false, ranged = false
        while true {
            if at(lower, end) == 45, releaseTail(Text(Array(lower[end...])), at: 1, mode: .none).valid { break }
            let repeatedMarker = skipping(lower, from: end, " ._")
            var repeated: Range<Int>?
            if let byte = at(lower, repeatedMarker), byte == 101 || byte == 120 {
                let digitEnd = digitsEnd(lower, from: repeatedMarker + 1)
                if digitEnd > repeatedMarker + 1 { repeated = (repeatedMarker + 1)..<digitEnd }
            }
            var range: Range<Int>?, rangeSeason: Range<Int>?
            if at(lower, end) == 45 {
                let seasonEnd = digitsEnd(lower, from: end + 1)
                let episodeEnd = digitsEnd(lower, from: seasonEnd + 1)
                if seasonEnd > end + 1, at(lower, seasonEnd) == 120, episodeEnd > seasonEnd + 1 {
                    rangeSeason = (end + 1)..<seasonEnd
                    range = (seasonEnd + 1)..<episodeEnd
                } else {
                    for digitStart in at(lower, end + 1) == 101 ? [end + 2, end + 1] : [end + 1] {
                        let digitEnd = digitsEnd(lower, from: digitStart)
                        if digitEnd > digitStart { range = digitStart..<digitEnd; break }
                    }
                }
            }
            if let repeated {
                guard !ranged, repeated.count <= 3 else { return .invalid }
                lastEpisode = number(lower[repeated])
                code += "E\(twoDigits(lastEpisode))"
                end = repeated.upperBound
                multiple = true
            } else if let range {
                let value = number(lower[range])
                guard !ranged, !multiple, range.count <= 3, value > lastEpisode,
                      rangeSeason.map({ number(lower[$0]) == season }) ?? true else { return .invalid }
                code += "-E\(twoDigits(value))"
                end = range.upperBound
                ranged = true
                multiple = true
            } else {
                let marker = skipping(lower, from: end, " ._-")
                if let byte = at(lower, marker), byte == 101 || byte == 120 {
                    guard let next = at(lower, marker + 1), !isDigit(next), !" ._-".utf8.contains(next) else {
                        return .invalid
                    }
                }
                break
            }
        }
        if at(lower, end) == 118, let first = at(lower, end + 1), first >= 49, first <= 57 {
            end = digitsEnd(lower, from: end + 2)
            let marker = skipping(lower, from: end, " ._-")
            if let byte = at(lower, marker), byte == 101 || byte == 120, isDigit(at(lower, marker + 1)) {
                return .invalid
            }
        }
        guard afterBoundary(text.bytes, end) else { return .invalid }
        var start = pos
        let before = at(text.bytes, start - 1), after = at(text.bytes, end)
        if (before == 91 && after == 93) || (before == 40 && after == 41) {
            start -= 1
            end += 1
        }
        return .found(EpisodeMatch(start: start, end: end, code: code, season: season,
                                   episode: firstEpisode, multiple: multiple))
    }

    /// Release names add a premiere year to separate remakes (Show.2021.S01E02).
    /// A name that is only a year stays.
    static func showYear(_ show: [UInt8], currentYear: Int) -> (name: [UInt8], year: Int?) {
        var end = show.count
        var close: UInt8?
        if let last = show.last, last == 41 || last == 93 || last == 125 { close = last; end -= 1 }
        guard end >= 4, show[(end - 4)..<end].allSatisfy({ isDigit($0) }) else { return (show, nil) }
        let year = number(show[(end - 4)..<end])
        var start = end - 4
        var open: UInt8?
        if let byte = at(show, start - 1), byte == 40 || byte == 91 || byte == 123 { open = byte; start -= 1 }
        var nameEnd = start
        while let byte = at(show, nameEnd - 1), isSpace(byte) { nameEnd -= 1 }
        let pairs: [UInt8: UInt8] = [40: 41, 91: 93, 123: 125]
        guard nameEnd < start, nameEnd > 0, open.flatMap({ pairs[$0] }) == close,
              validYear(year, currentYear) else { return (show, nil) }
        return (Array(show[..<nameEnd]), year)
    }

    static func episode(_ found: EpisodeMatch, in stem: [UInt8], currentYear: Int) -> Result {
        var prefix = Array(stem[..<found.start])
        // A leading bracket before a show name and episode code is a release
        // group ([Group] Show 1x02). Movie titles such as [REC] are unaffected.
        if prefix.first == 91, let close = prefix.firstIndex(of: 93), close > 1,
           !prefix[1..<close].contains(91), !clean(Array(prefix[(close + 1)...])).isEmpty {
            prefix = Array(prefix[(close + 1)...])
        }
        let cleaned = clean(prefix)
        var show: String?, year: Int?
        if !cleaned.isEmpty {
            guard safeText(cleaned, limit: 4096) != nil else { return .invalid }
            let parts = showYear(Array(safeText(cleaned, limit: 4096)!.utf8), currentYear: currentYear)
            show = string(parts.name)
            year = parts.year
        }
        var suffix = Array(stem[found.end...])
        // An uppercase alphanumeric bracket right after the code is a
        // production code or checksum ([4ACX01]), not part of the title.
        let open = skipping(suffix, from: 0, " \t\n\u{0B}\u{0C}\r._-")
        if at(suffix, open) == 91 {
            var close = open + 1
            while let byte = at(suffix, close), isUpper(byte) || isDigit(byte) { close += 1 }
            let block = suffix[(open + 1)..<close]
            if at(suffix, close) == 93, block.count >= 4, block.count <= 12,
               block.contains(where: { isDigit($0) }), block.contains(where: { isUpper($0) }) {
                suffix = Array(suffix[(close + 1)...])
            }
        }
        let lead = separatorRun(suffix, from: 0)
        let tail = Text(suffix)
        var episodeTitle: String?
        if !(lead < suffix.count && releaseTail(tail, at: lead, mode: .identifying).valid) {
            episodeTitle = safeText(clean(stripRelease(tail, requireIdentity: false).text), limit: 4096)
        }
        return .episode(Episode(show: show, year: year, season: found.season, episode: found.episode,
                                code: found.code, multiple: found.multiple, episodeTitle: episodeTitle,
                                prefix: string(stem[..<found.start]), suffix: string(stem[found.end...])))
    }

    static func movie(_ text: Text, currentYear: Int) -> Result {
        let stem = text.bytes
        var selected: Movie?
        for yearPos in stride(from: 0, to: stem.count - 3, by: 1) {
            let digits = stem[yearPos..<(yearPos + 4)]
            guard digits.allSatisfy({ isDigit($0) }), validYear(number(digits), currentYear),
                  beforeBoundary(stem, yearPos), boundary(at(stem, yearPos + 4)) else { continue }
            var after = Array(stem[(yearPos + 4)...])
            let pairs: [UInt8: UInt8] = [40: 41, 91: 93, 123: 125]
            let bracketed = at(stem, yearPos - 1).flatMap { pairs[$0] }.map { after.first == $0 } ?? false
            if bracketed { after.removeFirst() }
            let separators = separatorRun(after, from: 0)
            let release = releaseTail(Text(after), at: separators, mode: .evidence).valid
            guard release || (bracketed && separators == after.count) else { continue }
            let title = clean(Array(stem[..<(yearPos - (bracketed ? 1 : 0))]))
            // A rejected hash must not become a yearless title with the
            // release year appended to it.
            if title.count >= 16, title.allSatisfy(isHex) { return .invalid }
            if let name = safeText(title, limit: 4096) {
                selected = Movie(name: name, year: number(digits), release: release)
            }
        }
        if let selected { return .movie(selected) }
        let stripped = stripRelease(text, requireIdentity: true)
        if stripped.stripped, let name = safeText(clean(stripped.text), limit: 4096) {
            return .movie(Movie(name: name, year: nil, release: true))
        }
        return .absent
    }
}
