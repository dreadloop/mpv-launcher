import Foundation
import Darwin

struct MPVLaunchFailure: Error, Equatable, Sendable {
    let title: String
    let message: String
    let details: String?
}

@MainActor
enum MPVProcessManager {
    struct ValidatedTarget: Sendable {
        let original: String
        let resolved: String

        fileprivate init(original: String, resolved: String) {
            self.original = original
            self.resolved = resolved
        }
    }

    private nonisolated static let maximumWeblocSize = 1_048_576
    /// Foundation raises an uncatchable exception above 4,096 process arguments,
    /// and the launcher adds two of its own.
    static let maximumTargetCount = 4_094
    private static var persistence: MPVLaunchPersistence {
        MPVLaunchPersistence(defaults: .standard, recentDocuments: .system)
    }

    static var recentLaunches: [MPVLaunchPersistence.RecentLaunch] {
        persistence.recentLaunches
    }

    static func removeRecentLaunch(
        _ launch: MPVLaunchPersistence.RecentLaunch
    ) {
        persistence.remove(launch)
    }

    static func clearRecentLaunches() {
        persistence.clear()
    }

    static func reconcileRecentDocuments() {
        persistence.reconcileRecentDocuments()
    }

    static func findMPVURL() -> URL? {
        let candidates = [
            "/opt/homebrew/bin/mpv",
            "/usr/local/bin/mpv",
            "/usr/bin/mpv",
            NSString(string: "~/.homebrew/bin/mpv").expandingTildeInPath
        ]

        let pathCandidates = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { String($0) + "/mpv" }

        return (candidates + pathCandidates).first { path in
            (try? MPVPlayerBundle.validateExecutable(URL(fileURLWithPath: path))) != nil
        }.map(URL.init(fileURLWithPath:))
    }

    nonisolated static func normalizedTarget(_ target: String) -> String {
        var normalized = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if let fileURL = URL(string: normalized), fileURL.isFileURL,
           isLocalFileURL(fileURL) {
            normalized = fileURL.path
        }
        if normalized.hasPrefix("~/") {
            normalized = NSString(string: normalized).expandingTildeInPath
        }
        return normalized
    }

    /// Keep URL authority intact until central validation, including file URLs.
    nonisolated static func inputTarget(from url: URL) -> String {
        url.absoluteString
    }

    nonisolated static func isLocalFileURL(_ url: URL) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return url.isFileURL && (host.isEmpty || host == "localhost")
            && url.user == nil && url.password == nil && url.port == nil
            && url.path.hasPrefix("/")
    }

    /// Normalizes text from explicit URL entry points, not general launch input.
    nonisolated static func normalizedWebURLInput(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }

        if trimmed.hasPrefix("//") {
            return "https:\(trimmed)"
        }

        if let scheme = URLComponents(string: trimmed)?.scheme {
            // Foundation parses example.com:8443 as an opaque URL scheme.
            // At explicit web entry points, a qualified host (or localhost)
            // followed by a numeric port is instead a scheme-less address.
            let port = trimmed.dropFirst(scheme.count + 1)
                .prefix { $0 != "/" && $0 != "?" && $0 != "#" }
            if (scheme.contains(".") || scheme.lowercased() == "localhost"),
               !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }) {
                return "https://\(trimmed)"
            }
            return trimmed
        }

        // URLComponents rejects some text with an explicit scheme, such as a
        // host containing a space. Let validation report it unchanged.
        guard trimmed.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*://"#, options: .regularExpression) == nil else {
            return trimmed
        }
        return "https://\(trimmed)"
    }

    private nonisolated static func targetResolution(
        _ target: String, recentLinks: MPVRecentLinks
    ) -> Result<String, MPVLaunchFailure> {
        let input = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.contains("\0") else { return .failure(Self.invalidNULTarget) }
        let normalized: String
        if let exactPath = existingAbsolutePath(target) {
            normalized = exactPath
        } else {
            switch localFileTarget(input) {
            // A decoded file URL is exact; whitespace in it belongs to the name.
            case .success(let value): normalized = value == input ? normalizedTarget(input) : value
            case .failure(let failure): return .failure(failure)
            }
        }
        guard !normalized.contains("\0") else { return .failure(Self.invalidNULTarget) }
        // Dock entries for URLs are shortcuts without the extension.
        guard normalized.hasPrefix("/"),
              normalized.lowercased().hasSuffix(".webloc") || recentLinks.owns(normalized) else {
            return .success(normalized)
        }

        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(
            atPath: normalized,
            isDirectory: &isDirectory
        ), !isDirectory.boolValue else {
            // Let normal target validation report a missing file, or pass
            // through the extremely rare directory whose name ends in .webloc.
            return .success(normalized)
        }

        guard fileManager.isReadableFile(atPath: normalized) else {
            return .failure(MPVLaunchFailure(
                title: "Internet shortcut isn’t readable",
                message: "mpv Launcher couldn’t read this .webloc file.",
                details: normalized
            ))
        }

        // Open without waiting for a FIFO writer, then inspect the descriptor
        // actually read. Symlinks to ordinary shortcuts remain supported.
        let descriptor = Darwin.open(normalized, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            return .failure(MPVLaunchFailure(
                title: "Couldn’t read internet shortcut",
                message: "mpv Launcher couldn’t read this .webloc file.",
                details: String(cString: strerror(errno))
            ))
        }
        let fileHandle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? fileHandle.close() }
        var before = stat()
        guard Darwin.fstat(descriptor, &before) == 0,
              (before.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            return .failure(MPVLaunchFailure(
                title: "Invalid internet shortcut",
                message: "mpv Launcher couldn’t verify this .webloc item as a regular file.",
                details: normalized
            ))
        }
        guard before.st_size <= maximumWeblocSize else {
            return .failure(MPVLaunchFailure(
                title: "Internet shortcut is too large",
                message: "This .webloc file exceeds the size limit and wasn’t opened.",
                details: "mpv Launcher accepts .webloc files up to 1 MiB."
            ))
        }

        let data: Data
        do {
            data = try readBoundedShortcut { try fileHandle.read(upToCount: $0) }
        } catch {
            return .failure(MPVLaunchFailure(
                title: "Couldn’t read internet shortcut",
                message: "mpv Launcher couldn’t read this .webloc file.",
                details: error.localizedDescription
            ))
        }
        var after = stat()
        guard Darwin.fstat(descriptor, &after) == 0,
              isUnchangedShortcut(before: before, after: after, readByteCount: data.count) else {
            return .failure(MPVLaunchFailure(
                title: "Couldn’t verify internet shortcut",
                message: "mpv Launcher couldn’t confirm that this .webloc file stayed unchanged while reading it.",
                details: "Try opening the shortcut again."
            ))
        }

        guard
            let propertyList = try? PropertyListSerialization.propertyList(
                from: data,
                options: [],
                format: nil
            ),
            let dictionary = propertyList as? [String: Any],
            let actualURL = dictionary["URL"] as? String
        else {
            return .failure(MPVLaunchFailure(
                title: "Invalid internet shortcut",
                message: "This .webloc file doesn’t contain a usable URL.",
                details: normalized
            ))
        }

        let trimmedURL = actualURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            return .failure(MPVLaunchFailure(
                title: "Invalid internet shortcut",
                message: "This .webloc file doesn’t contain a usable URL.",
                details: normalized
            ))
        }
        // Whoever made a .webloc chose its URL, but mpv trusts its command line
        // more than, say, a downloaded playlist. Accept only ordinary media
        // links and local files. The launcher's own Dock link files hold URLs
        // the user already opened, so they keep any scheme.
        if !recentLinks.owns(normalized),
           let scheme = urlScheme(of: trimmedURL),
           !shortcutSchemes.contains(scheme) {
            return .failure(MPVLaunchFailure(
                title: "Unsupported internet shortcut",
                message: "mpv Launcher opens only web, streaming, and mpv:// links from .webloc files.",
                details: "This shortcut uses a “\(scheme):” link. To open it anyway, enter its URL in Open URL…"
            ))
        }
        return .success(trimmedURL)
    }

    private nonisolated static let shortcutSchemes: Set<String> = [
        "http", "https", "rtsp", "rtmp", "rtmps", "mpv", "file"
    ]

    /// The lowercased scheme of any text that starts like a URL, even one that
    /// Foundation cannot parse, so malformed text cannot slip past the list.
    private nonisolated static func urlScheme(of text: String) -> String? {
        guard let range = text.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) else {
            return nil
        }
        return text[range].dropLast().lowercased()
    }

    /// Picker, Finder, and history paths are exact. Typed or dropped text that
    /// does not name an entry as written still gets normal trimming.
    private nonisolated static func existingAbsolutePath(_ target: String) -> String? {
        guard target.hasPrefix("/") else { return nil }
        var info = stat()
        return Darwin.lstat(target, &info) == 0 ? target : nil
    }

    /// A regular file read may return fewer bytes than requested without EOF.
    /// The extra byte detects growth while keeping every read and allocation bounded.
    nonisolated static func readBoundedShortcut(
        maximumSize: Int = maximumWeblocSize,
        read: (Int) throws -> Data?
    ) throws -> Data {
        var data = Data()
        while data.count <= maximumSize {
            guard let chunk = try read(maximumSize + 1 - data.count), !chunk.isEmpty else {
                break
            }
            data.append(chunk)
        }
        return data
    }

    nonisolated static func isUnchangedShortcut(
        before: stat, after: stat, readByteCount: Int
    ) -> Bool {
        readByteCount <= maximumWeblocSize && readByteCount == before.st_size
            && after.st_size == before.st_size
            && after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec
            && after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec
            && after.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec
            && after.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec
    }

    private nonisolated static func localFileTarget(
        _ input: String
    ) -> Result<String, MPVLaunchFailure> {
        guard input.lowercased().hasPrefix("file:") else { return .success(input) }
        guard input.removingPercentEncoding?.contains("\0") != true else {
            return .failure(Self.invalidNULTarget)
        }
        guard let url = URL(string: input), isLocalFileURL(url) else {
            return .failure(MPVLaunchFailure(
                title: "Invalid file URL",
                message: "Choose a local file or folder, or use a file URL with no host or with localhost as its host.",
                details: input
            ))
        }
        return .success(url.path)
    }

    private nonisolated static var invalidNULTarget: MPVLaunchFailure {
        MPVLaunchFailure(
            title: "Invalid item",
            message: "The item contains a null character and can’t be opened.",
            details: nil
        )
    }

    nonisolated static func validatedTarget(
        _ target: String
    ) -> Result<ValidatedTarget, MPVLaunchFailure> {
        validatedTarget(target, recentLinks: .default)
    }

    nonisolated static func validatedTarget(
        _ target: String, recentLinks: MPVRecentLinks
    ) -> Result<ValidatedTarget, MPVLaunchFailure> {
        var resolved: String
        switch targetResolution(target, recentLinks: recentLinks) {
        case .success(let target):
            resolved = target
        case .failure(let failure):
            return .failure(failure)
        }

        // A shortcut can itself contain a file URL. Validate that authority
        // without resolving another shortcut or reading its target a second time.
        switch localFileTarget(resolved) {
        case .success(let value): resolved = value
        case .failure(let failure): return .failure(failure)
        }
        guard !resolved.contains("\0") else { return .failure(Self.invalidNULTarget) }
        guard !resolved.isEmpty else {
            return .failure(MPVLaunchFailure(
                title: "Nothing to open",
                message: "Enter a URL or choose a file or folder.",
                details: nil
            ))
        }

        if resolved.hasPrefix("/") {
            let unreadableItem = MPVLaunchFailure(
                title: "Item isn’t readable",
                message: "mpv Launcher couldn’t read “\(resolved)”.",
                details: "Check the item’s permissions and try again."
            )
            var info = stat()
            let itemExists = stat(resolved, &info) == 0
            let lookupError = errno
            if itemExists {
                guard FileManager.default.isReadableFile(atPath: resolved) else {
                    return .failure(unreadableItem)
                }
                return .success(ValidatedTarget(original: target, resolved: resolved))
            }
            if lookupError == EACCES || lookupError == EPERM { return .failure(unreadableItem) }
            return .failure(MPVLaunchFailure(
                title: "Item not found",
                message: "The selected item couldn’t be found.",
                details: resolved
            ))
        }

        // Apps opened from Finder or the Dock start in /, so a relative path
        // has no meaningful base and could open an unrelated system item.
        if resolved.hasPrefix("./") || resolved.hasPrefix("../") {
            return .failure(MPVLaunchFailure(
                title: "Full path needed",
                message: "“\(resolved)” is a relative path.",
                details: "Enter a path that starts with / or ~/."
            ))
        }

        guard !resolved.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            return .failure(MPVLaunchFailure(
                title: "Invalid URL",
                message: "The URL contains a line break or another control character.",
                details: "Enter one URL at a time."
            ))
        }

        guard let components = URLComponents(string: resolved),
              let scheme = components.scheme,
              !scheme.isEmpty else {
            return .failure(MPVLaunchFailure(
                title: "Invalid URL",
                message: "“\(resolved)” isn’t a complete URL or a full path.",
                details: "Choose a file or folder, or include a URL scheme such as https://."
            ))
        }

        // These open the launcher-provided descriptors in mpv, including its
        // control connection, rather than any media.
        if ["fd", "fdclose"].contains(scheme.lowercased()) {
            return .failure(MPVLaunchFailure(
                title: "Unsupported URL",
                message: "mpv Launcher can’t open file descriptor URLs.",
                details: resolved
            ))
        }

        let schemesRequiringHost = ["http", "https", "ftp", "ftps", "rtmp", "rtsp"]
        if schemesRequiringHost.contains(scheme.lowercased()),
           components.host?.isEmpty != false {
            return .failure(MPVLaunchFailure(
                title: "Invalid URL",
                message: "The URL is missing a valid host name.",
                details: resolved
            ))
        }

        guard URL(string: resolved) != nil else {
            return .failure(MPVLaunchFailure(
                title: "Invalid URL",
                message: "mpv Launcher couldn’t read this URL.",
                details: resolved
            ))
        }

        // Reconciling can rename or delete a Dock link, so Retry uses its URL.
        let input = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRecentLink = (try? localFileTarget(input).get())
            .map { recentLinks.owns(normalizedTarget($0)) } ?? false
        return .success(ValidatedTarget(original: isRecentLink ? resolved : target, resolved: resolved))
    }

    static func launch(
        validatedTargets: [ValidatedTarget],
        historyMode: MPVLaunchPersistence.HistoryMode = .record,
        executableURL: URL? = nil,
        playerBundleRoots: [URL] = MPVPlayerBundle.defaultRoots,
        persistenceOverride: MPVLaunchPersistence? = nil,
        onProgress: @MainActor @escaping @Sendable (MPVLaunchSession.Progress) -> Void = { _ in },
        onReady: @MainActor @escaping @Sendable () -> Void,
        onFailure: @MainActor @escaping @Sendable (MPVLaunchFailure) -> Void
    ) -> MPVLaunchSession? {
        guard !validatedTargets.isEmpty else {
            onFailure(MPVLaunchFailure(
                title: "Nothing to open",
                message: "Choose files or folders, or enter a URL.",
                details: nil
            ))
            return nil
        }

        guard validatedTargets.count <= maximumTargetCount else {
            onFailure(MPVLaunchFailure(
                title: "Too many items",
                message: "mpv Launcher can open up to \(maximumTargetCount.formatted()) items at once.",
                details: "Choose fewer items and try again."
            ))
            return nil
        }

        let resolvedTargets = validatedTargets.map(\.resolved)

        guard let mpvURL = executableURL ?? findMPVURL() else {
            onFailure(MPVLaunchFailure(
                title: "mpv not found",
                message: "mpv Launcher couldn’t find the mpv executable.",
                details: "Install mpv in /opt/homebrew/bin or /usr/local/bin, or add it to PATH."
            ))
            return nil
        }

        let launchPersistence = persistenceOverride ?? persistence
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = childSearchPath(inheriting: environment["PATH"])

        let playerURL: URL
        do {
            try MPVPlayerBundle.validateExecutable(mpvURL)
        } catch {
            onFailure(MPVLaunchFailure(title: "mpv couldn’t start",
                message: "The installed mpv executable cannot be used.", details: error.localizedDescription))
            return nil
        }
        do {
            playerURL = try MPVPlayerBundle.executable(for: mpvURL, roots: playerBundleRoots)
        } catch {
            onFailure(MPVLaunchFailure(title: "Couldn’t prepare mpv",
                message: "mpv Launcher couldn’t prepare the mpv app used for playback.",
                details: error.localizedDescription))
            return nil
        }
        do {
            let session = try MPVLaunchSession(
                executableURL: playerURL,
                targets: resolvedTargets,
                environment: environment,
                onProgress: onProgress,
                onReady: { sources in
                    // Store only the complete accepted submission. Reopening
                    // promotes an exact batch while preserving its title sources.
                    launchPersistence.store(
                        resolvedTargets, titleSources: sources, historyMode: historyMode
                    )
                    onReady()
                },
                onFailure: onFailure
            )
            try session.start()
            return session
        } catch {
            onFailure(MPVLaunchFailure(
                title: "mpv couldn’t start",
                message: "mpv Launcher couldn’t prepare or start mpv.",
                details: error.localizedDescription
            ))
            return nil
        }
    }

    nonisolated static func childSearchPath(inheriting path: String?) -> String {
        let inherited = (path ?? "").split(separator: ":").map(String.init)
        // An empty PATH component searches the working directory. GUI apps
        // often have no PATH; never introduce implicit local helper lookup.
        return (["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"] + inherited)
            .joined(separator: ":")
    }
}
