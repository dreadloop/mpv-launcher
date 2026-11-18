import AppKit
import CryptoKit
import Darwin
import Foundation

/// One entry in the macOS recent-documents list behind the Dock menu.
enum MPVRecentDocument: Equatable, Sendable {
    case file(URL)
    case link(url: String, label: String)
}

/// The system list behind a pinned app's Dock menu, which the Dock shows even
/// while the launcher isn't running. Documents are ordered newest first.
@MainActor
struct MPVRecentDocumentList {
    var add: @MainActor ([MPVRecentDocument]) -> Void
    var replace: @MainActor ([MPVRecentDocument]) -> Void
    var reconcile: @MainActor ([MPVRecentDocument]) -> Void

    static let system = Self(add: addToSystemList, replace: replaceSystemList, reconcile: reconcileSystemList)

    private static let links = MPVRecentLinks.default
    private static var replacement: Task<Void, Never>?
    private static var pendingURLs: [URL] = []

    private static func listed(_ documents: [MPVRecentDocument]) -> ArraySlice<MPVRecentDocument> {
        documents.prefix(NSDocumentController.shared.maximumRecentDocumentCount)
    }

    private static func note(_ urls: [URL]) {
        for url in urls.reversed() {
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        }
    }

    private static func fileURL(for document: MPVRecentDocument, renaming: Bool) -> URL? {
        switch document {
        case .file(let url): url
        case .link(let url, let label): links.write(url: url, label: label, renaming: renaming)
        }
    }

    // The launcher quits right after this call, so it can't rebuild the list.
    // The Dock also keeps showing a file's old name, so existing links stay
    // as they are until the next reconcile.
    private static func addToSystemList(_ documents: [MPVRecentDocument]) {
        let urls = listed(documents).compactMap { fileURL(for: $0, renaming: false) }
        guard replacement != nil else {
            note(urls)
            return
        }
        pendingURLs = urls + pendingURLs.filter { !urls.contains($0) }
    }

    private static func replaceSystemList(_ documents: [MPVRecentDocument]) {
        replacement?.cancel()
        replacement = nil
        pendingURLs = []
        let controller = NSDocumentController.shared
        controller.clearRecentDocuments(nil)
        let kept = listed(documents)
        links.prune(keeping: links.expectedFiles(for: kept))
        pendingURLs = kept.compactMap { fileURL(for: $0, renaming: true) }
        guard !pendingURLs.isEmpty else { return }
        // AppKit has no call to remove one item, and it finishes clearing
        // asynchronously: items added right after a clear can disappear.
        replacement = Task { @MainActor in
            var attempts = 0
            while !controller.recentDocumentURLs.isEmpty, attempts < 200 {
                attempts += 1
                try? await Task.sleep(for: .milliseconds(5))
            }
            guard !Task.isCancelled else { return }
            note(pendingURLs)
            pendingURLs = []
            replacement = nil
        }
    }

    private static func reconcileSystemList(_ documents: [MPVRecentDocument]) {
        // Comparing the list too repairs a rebuild cut off by quitting.
        let listedPaths = Set(NSDocumentController.shared.recentDocumentURLs.map(\.standardizedFileURL.path))
        guard links.needsRebuild(for: Array(listed(documents)), listedPaths: listedPaths) else { return }
        replaceSystemList(documents)
    }
}

/// Private shortcut files that put network items in the file-only system list.
/// The files have no extension because the Dock shows the complete filename.
struct MPVRecentLinks: Sendable {
    static let `default` = Self(root: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MPV Launcher Recent Links.noindex", isDirectory: true))

    private static let maximumLabelLength = 64
    private static let maximumFilenameBytes = 255

    let root: URL

    /// macOS shows `:` in a filename as `/`, and a real colon can't be stored.
    static func filename(for label: String) -> String {
        var name = shortened(label.trimmingCharacters(in: .whitespacesAndNewlines))
            .replacingOccurrences(of: ":", with: "\u{A789}")
            .replacingOccurrences(of: "/", with: ":")
        if name.hasPrefix(".") { name = "\u{2024}" + name.dropFirst() }
        while name.utf8.count > maximumFilenameBytes { name.removeLast() }
        return name.isEmpty ? "Link" : name
    }

    /// Dock menus grow to fit their longest item.
    private static func shortened(_ label: String) -> String {
        let limit = maximumLabelLength
        guard label.count > limit else { return label }
        guard let parts = RecentLaunchPresentation.episodeTitleParts(label) else {
            return label.prefix((limit - 1) / 2) + "…" + label.suffix((limit - 1) / 2)
        }
        let episodeLimit = limit - 20
        let episode = parts.episode.count > episodeLimit
            ? parts.episode.prefix(episodeLimit - 1) + "…" : parts.episode
        let showLimit = limit - episode.count
        let show = parts.show.count > showLimit
            ? parts.show.prefix(showLimit - 1) + "…" : parts.show
        return show + episode
    }

    func owns(_ path: String) -> Bool {
        let rootComponents = root.standardizedFileURL.pathComponents
        let components = URL(fileURLWithPath: path).standardizedFileURL.pathComponents
        return components.count == rootComponents.count + 2
            && Array(components.prefix(rootComponents.count)) == rootComponents
            && Self.isDigest(components[rootComponents.count])
    }

    func needsRebuild(for documents: [MPVRecentDocument], listedPaths: Set<String>) -> Bool {
        let expected = expectedFiles(for: documents)
        return files() != expected || !expected.isSubset(of: listedPaths)
    }

    /// Reuses a link's existing file unless `renaming` asks for the current
    /// label. A failure only leaves the item out of the Dock menu.
    func write(url: String, label: String, renaming: Bool) -> URL? {
        let manager = FileManager.default
        let directory = directory(for: url)
        let filename = Self.filename(for: label)
        guard preparePrivateDirectory(root),
              preparePrivateDirectory(directory) else { return nil }
        let existing = linkNames(in: directory).sorted()
        if !renaming, let name = existing.first {
            return directory.appendingPathComponent(name, isDirectory: false)
        }
        for name in existing where name != filename {
            try? manager.removeItem(at: directory.appendingPathComponent(name, isDirectory: false))
        }
        let file = directory.appendingPathComponent(filename, isDirectory: false)
        guard let data = try? PropertyListSerialization.data(
            fromPropertyList: ["URL": url], format: .xml, options: 0
        ), (try? data.write(to: file, options: .atomic)) != nil,
              chmod(file.path, 0o600) == 0 else {
            try? manager.removeItem(at: file)
            return nil
        }
        return file
    }

    func expectedFiles(for documents: some Sequence<MPVRecentDocument>) -> Set<String> {
        Set(documents.compactMap { document in
            guard case .link(let url, let label) = document else { return nil }
            return directory(for: url)
                .appendingPathComponent(Self.filename(for: label), isDirectory: false).path
        })
    }

    func files() -> Set<String> {
        Set(linkDirectories().flatMap { directory in
            linkNames(in: directory).map { directory.appendingPathComponent($0, isDirectory: false).path }
        })
    }

    /// Removes only recognized links, so a replaced or reused folder keeps
    /// everything else. `rmdir` leaves any folder that still has contents.
    func prune(keeping kept: Set<String>) {
        for file in files().subtracting(kept) { try? FileManager.default.removeItem(atPath: file) }
        for directory in linkDirectories() { rmdir(directory.path) }
        if isPrivateDirectory(root) { rmdir(root.path) }
    }

    private static func isDigest(_ name: String) -> Bool {
        name.utf8.count == SHA256.byteCount * 2
            && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private func isPrivateDirectory(_ directory: URL) -> Bool {
        var metadata = stat()
        return lstat(directory.path, &metadata) == 0
            && metadata.st_mode & S_IFMT == S_IFDIR && metadata.st_uid == geteuid()
    }

    private func linkDirectories() -> [URL] {
        guard isPrivateDirectory(root) else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter(Self.isDigest)
            .map { root.appendingPathComponent($0, isDirectory: true) }
            .filter(isPrivateDirectory)
    }

    private func linkNames(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter { name in
            var metadata = stat()
            return !name.hasPrefix(".")
                && lstat(directory.appendingPathComponent(name, isDirectory: false).path, &metadata) == 0
                && metadata.st_mode & S_IFMT == S_IFREG
        }
    }

    private func directory(for url: String) -> URL {
        let digest = SHA256.hash(data: Data(url.utf8)).map { String(format: "%02x", $0) }.joined()
        return root.appendingPathComponent(digest, isDirectory: true)
    }

    // The files hold complete URLs, which can include private tokens.
    private func preparePrivateDirectory(_ directory: URL) -> Bool {
        guard (try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )) != nil else { return false }
        guard isPrivateDirectory(directory), chmod(directory.path, 0o700) == 0 else { return false }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var excluded = directory
        try? excluded.setResourceValues(values)
        return true
    }
}
