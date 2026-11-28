import Foundation

enum RecentTargetAction: Equatable, Sendable {
    case copyURL(String)
    case reveal(URL)

    struct MenuItem: Identifiable, Equatable {
        let id: Int
        let label: String
        let action: RecentTargetAction
    }

    // History already contains resolved targets. Classification must not read
    // the filesystem or resolve shortcuts while displaying a row or menu.
    static func classify(_ target: String) -> Self? {
        // Stored absolute paths are exact, including surrounding whitespace.
        if target.hasPrefix("/") {
            return target.contains("\0") ? nil : .reveal(URL(fileURLWithPath: target, isDirectory: false))
        }
        let value = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("\0") else { return nil }
        if value.hasPrefix("/") {
            return .reveal(URL(fileURLWithPath: value, isDirectory: false))
        }
        guard let components = URLComponents(string: value),
              let scheme = components.scheme,
              let url = URL(string: value) else { return nil }
        if url.isFileURL {
            guard MPVProcessManager.isLocalFileURL(url),
                  value.removingPercentEncoding?.contains("\0") != true,
                  url.path.hasPrefix("/"), !url.path.contains("\0") else { return nil }
            return .reveal(URL(fileURLWithPath: url.path, isDirectory: false))
        }
        if ["http", "https", "ftp", "ftps", "rtmp", "rtsp"].contains(scheme.lowercased()),
           components.host?.isEmpty != false { return nil }
        return .copyURL(target)
    }

    static func menuItems(for launch: MPVLaunchPersistence.RecentLaunch) -> [MenuItem] {
        launch.targets.enumerated().compactMap { index, target in
            guard let action = classify(target) else { return nil }
            return MenuItem(
                id: index,
                label: "\(index + 1). \(RecentLaunchPresentation.targetLabel(target))",
                action: action
            )
        }
    }
}

enum RecentLaunchPresentation {
    struct Description: Equatable {
        let title: String
        let subtitle: String?
    }

    static func description(for launch: MPVLaunchPersistence.RecentLaunch) -> Description {
        guard let firstTarget = launch.targets.first else {
            return Description(title: "Recently opened item", subtitle: nil)
        }

        let firstLabel = targetLabel(firstTarget)
        let mediaTitle = launch.displayTitle
        guard launch.targets.count > 1 else {
            let title = mediaTitle ?? firstLabel
            // Like a network row's URL, a local row's subtitle says where the
            // item lives.
            if case .reveal(let url) = RecentTargetAction.classify(firstTarget) {
                return Description(title: title, subtitle: folderLabel(of: url))
            }
            return Description(title: title, subtitle: title != firstLabel ? firstLabel : nil)
        }

        return Description(
            title: mediaTitle ?? firstLabel,
            subtitle: "\(launch.targets.count) items"
        )
    }

    /// Splits `Show - S01E02 - Name` before its code, so a row can shorten the
    /// show and the episode text without losing the code between them.
    static func episodeTitleParts(_ title: String) -> (show: String, episode: String)? {
        guard let code = title.range(of: #" - S[0-9]+E[0-9]"#, options: .regularExpression),
              code.lowerBound > title.startIndex else { return nil }
        return (String(title[..<code.lowerBound]), String(title[code.lowerBound...]))
    }

    /// Rows truncate, so hovering gives the whole label and the exact filename.
    static func hoverText(for launch: MPVLaunchPersistence.RecentLaunch) -> String {
        let title = description(for: launch).title
        guard let filename = launch.displayFilename, filename != title else { return title }
        return "\(title)\n\n\(filename)"
    }

    enum Kind: Equatable {
        case local
        case network
        case batch
    }

    static func kind(of launch: MPVLaunchPersistence.RecentLaunch) -> Kind {
        guard launch.targets.count == 1 else { return .batch }
        if case .reveal = RecentTargetAction.classify(launch.targets[0]) { return .local }
        return .network
    }

    struct PendingItem: Equatable {
        let title: String
        let detail: String?
        /// Set for local items so the loading screen can show a file icon.
        let localURL: URL?
    }

    /// Summarizes a pending launch for the loading screen. Like history rows,
    /// this must not touch the filesystem, which can block on an offline volume.
    static func pendingItem(for targets: [String]) -> PendingItem? {
        guard let firstTarget = targets.first else { return nil }
        let title: String
        var location: String?
        var localURL: URL?
        switch RecentTargetAction.classify(firstTarget) {
        case .reveal(let url):
            title = targetLabel(firstTarget)
            localURL = url
            location = folderLabel(of: url)
        case .copyURL:
            title = targetLabel(firstTarget)
        case nil:
            title = firstTarget
        }

        let remainingCount = targets.count - 1
        let detail = remainingCount > 0
            ? "and \(remainingCount) more \(remainingCount == 1 ? "item" : "items")"
            : location
        return PendingItem(title: title, detail: detail, localURL: localURL)
    }

    /// The containing folder, abbreviated with a tilde. This is path
    /// arithmetic only; it must not touch a possibly offline volume.
    static func folderLabel(of url: URL) -> String {
        (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    static func targetLabel(_ target: String) -> String {
        if case .reveal(let url) = RecentTargetAction.classify(target) {
            let name = url.lastPathComponent
            return name.isEmpty ? "Local item" : name
        }

        if target.lowercased().hasPrefix("mpv://") {
            let nested = String(target.dropFirst("mpv://".count))
            return URLComponents(string: nested)?.scheme == nil ? "mpv://…" : "mpv://\(networkLabel(nested))"
        }

        return networkLabel(target)
    }

    private static func networkLabel(_ target: String) -> String {
        guard let components = URLComponents(string: target),
              let scheme = components.scheme else {
            return "Recently opened item"
        }

        guard let host = components.host, !host.isEmpty else {
            return "\(scheme)://…"
        }

        let pathComponents = components.path
            .split(separator: "/")
            .suffix(2)
        let path = pathComponents.isEmpty
            ? ""
            : "/" + pathComponents.joined(separator: "/")
        let label = host + path
        if label.count <= 52 { return label }
        return String(label.prefix(49)) + "…"
    }
}
