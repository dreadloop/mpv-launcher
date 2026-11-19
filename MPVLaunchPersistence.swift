import Foundation

@MainActor
struct MPVLaunchPersistence {
    enum HistoryMode: Equatable, Sendable {
        /// Record a new submission and refresh any duplicate's title sources.
        case record
        /// Promote an existing batch without changing its captured title sources.
        /// A new valid remainder is recorded independently with its own sources.
        case reopen
    }

    static let recentLaunchesKey = "recentMPVLaunchesV1"
    static let maximumRecentLaunchCount = 25

    struct RecentLaunch: Codable, Equatable, Hashable, Sendable {
        let targets: [String]
        let titleSources: MPVRecentTitle.Sources?

        init(targets: [String], titleSources: MPVRecentTitle.Sources? = nil) {
            self.targets = targets
            self.titleSources = titleSources?.normalized
        }

        private enum CodingKeys: String, CodingKey { case targets, titleSources }

        var displayTitle: String? {
            MPVRecentTitle.resolved(sourcesWithTargetFilename)
        }

        /// The submitted item's name, not a file that mpv happened to accept
        /// inside a folder or later in a batch.
        var displayFilename: String? {
            guard let target = targets.first else { return nil }
            if target.hasPrefix("/") {
                return MPVRecentTitle.sanitized(URL(fileURLWithPath: target).lastPathComponent)
            }
            if let url = URL(string: target), MPVProcessManager.isLocalFileURL(url) {
                return MPVRecentTitle.sanitized(url.lastPathComponent)
            }
            let filename = targets.count > 1
                ? MPVRecentTitle.filename(fromTarget: target)
                : sourcesWithTargetFilename.filename
            return filename.flatMap(MPVRecentTitle.sanitized)
        }

        private var sourcesWithTargetFilename: MPVRecentTitle.Sources {
            var sources = titleSources?.normalized ?? MPVRecentTitle.Sources()
            if targets.count == 1, sources.filename == nil, let target = targets.first {
                sources.filename = MPVRecentTitle.filename(fromTarget: target)
            }
            return sources
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            targets = try values.decode([String].self, forKey: .targets)
            // Metadata is optional: malformed sources must not discard a batch.
            titleSources = try? values.decode(MPVRecentTitle.Sources.self, forKey: .titleSources)
        }
    }

    let defaults: UserDefaults
    // Only the app's own store publishes to the system list. Tests and other
    // isolated stores must not touch the user's Dock menu.
    var recentDocuments: MPVRecentDocumentList?

    init(defaults: UserDefaults, recentDocuments: MPVRecentDocumentList? = nil) {
        self.defaults = defaults
        self.recentDocuments = recentDocuments
    }

    /// Dock menu entries in newest-first order. A batch's title can belong to
    /// any accepted item, so its URLs are labeled from their own targets.
    static func recentDocuments(in launches: [RecentLaunch]) -> [MPVRecentDocument] {
        var seen = Set<String>()
        return launches.flatMap { launch in
            launch.targets.compactMap { target -> MPVRecentDocument? in
                switch RecentTargetAction.classify(target) {
                case .reveal(let url):
                    return seen.insert(url.path).inserted ? .file(url) : nil
                case .copyURL(let url):
                    guard seen.insert(url).inserted else { return nil }
                    let source = launch.targets.count == 1 ? launch : RecentLaunch(targets: [target])
                    return .link(url: url, label: source.displayTitle
                        ?? RecentLaunchPresentation.targetLabel(target))
                case nil:
                    return nil
                }
            }
        }
    }

    /// Repairs names, aged-out links, and history that predates a Dock entry.
    func reconcileRecentDocuments() {
        recentDocuments?.reconcile(Self.recentDocuments(in: recentLaunches))
    }

    var recentLaunches: [RecentLaunch] {
        if let data = defaults.data(forKey: Self.recentLaunchesKey),
           let records = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
           ) as? [Any] {
            let decoded = records.compactMap { record -> RecentLaunch? in
                guard let data = try? PropertyListSerialization.data(
                    fromPropertyList: record, format: .binary, options: 0
                ) else { return nil }
                return try? PropertyListDecoder().decode(RecentLaunch.self, from: data)
            }
            return sanitized(decoded)
        }

        return []
    }

    func store(
        _ targets: [String], titleSources: MPVRecentTitle.Sources? = nil,
        historyMode: HistoryMode = .record
    ) {
        let cleanedTargets = targets.filter { !$0.isEmpty }
        guard !cleanedTargets.isEmpty else { return }

        let history = recentLaunches
        let previous = history.first { $0.targets == cleanedTargets }
        let sources = titleSources?.normalized
        let usableSources = sources.flatMap { MPVRecentTitle.resolved($0) == nil ? nil : $0 }
        let launch: RecentLaunch
        if historyMode == .reopen, let previous {
            // Load-time title reports can be weaker or belong to a different
            // accepted playlist item. Promotion preserves the captured record.
            launch = previous
        } else {
            launch = RecentLaunch(
                targets: cleanedTargets,
                titleSources: usableSources ?? previous?.titleSources
            )
        }
        let updated = [launch] + history.filter { $0.targets != cleanedTargets }
        write(Array(updated.prefix(Self.maximumRecentLaunchCount)))
        recentDocuments?.add(Self.recentDocuments(in: [launch]))
    }

    func remove(_ launch: RecentLaunch) {
        write(recentLaunches.filter { $0.targets != launch.targets })
        guard !Self.recentDocuments(in: [launch]).isEmpty else { return }
        recentDocuments?.replace(Self.recentDocuments(in: recentLaunches))
    }

    func clear() {
        defaults.removeObject(forKey: Self.recentLaunchesKey)
        recentDocuments?.replace([])
        // Delete private residue without restoring obsolete reads or migration.
        defaults.removeObject(forKey: "lastMPVLaunchTarget")
        defaults.removeObject(forKey: "lastMPVLaunchTargets")
    }

    private func sanitized(_ launches: [RecentLaunch]) -> [RecentLaunch] {
        var result: [RecentLaunch] = []
        for launch in launches {
            guard !launch.targets.isEmpty,
                  launch.targets.allSatisfy({ !$0.isEmpty && !$0.contains("\0") }) else { continue }
            let cleaned = RecentLaunch(
                targets: launch.targets,
                titleSources: launch.titleSources
            )
            guard !cleaned.targets.isEmpty,
                  !result.contains(where: { $0.targets == cleaned.targets }) else {
                continue
            }
            result.append(cleaned)
            if result.count == Self.maximumRecentLaunchCount { break }
        }
        return result
    }

    private func write(_ launches: [RecentLaunch]) {
        guard let data = try? PropertyListEncoder().encode(
            sanitized(launches)
        ) else { return }
        defaults.set(data, forKey: Self.recentLaunchesKey)
    }
}
