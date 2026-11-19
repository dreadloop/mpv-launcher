import Foundation
import Darwin

struct MPVTemporaryResourceReaper {
    struct Metadata: Equatable, Sendable {
        let owner: uid_t
        let mode: mode_t
        let modificationDate: Date
    }

    struct Entry: Equatable, Sendable {
        let name: String
        let metadata: Metadata
    }

    static let defaultRootURL = URL(fileURLWithPath: "/tmp", isDirectory: true)
    static let defaultMinimumAge: TimeInterval = 24 * 60 * 60

    nonisolated static func reapStaleResources(
        rootURL: URL = defaultRootURL,
        effectiveUserID: uid_t = geteuid(),
        now: Date = Date(),
        minimumAge: TimeInterval = defaultMinimumAge
    ) {
        let rootDescriptor = Darwin.open(
            rootURL.path,
            O_RDONLY | O_DIRECTORY | O_CLOEXEC
        )
        guard rootDescriptor >= 0 else { return }
        defer { Darwin.close(rootDescriptor) }

        guard let names = directoryEntryNames(descriptor: rootDescriptor) else {
            return
        }

        for name in names where isCandidateName(name, userID: effectiveUserID) {
            reapCandidate(
                named: name,
                in: rootDescriptor,
                effectiveUserID: effectiveUserID,
                now: now,
                minimumAge: minimumAge
            )
        }
    }

    nonisolated static func isEligible(
        directoryName: String,
        directoryMetadata: Metadata,
        entries: [Entry],
        effectiveUserID: uid_t,
        now: Date,
        minimumAge: TimeInterval
    ) -> Bool {
        guard isCandidateName(directoryName, userID: effectiveUserID),
              isOwnedPrivateDirectory(
                directoryMetadata,
                effectiveUserID: effectiveUserID
              ) else {
            return false
        }

        var seenNames = Set<String>()
        var newestModificationDate = directoryMetadata.modificationDate
        for entry in entries {
            guard seenNames.insert(entry.name).inserted,
                  entry.metadata.owner == effectiveUserID else {
                return false
            }

            guard entry.name == "ipc.sock",
                  fileType(entry.metadata.mode) == mode_t(S_IFSOCK) else {
                return false
            }
            newestModificationDate = max(
                newestModificationDate,
                entry.metadata.modificationDate
            )
        }

        return now.timeIntervalSince(newestModificationDate) > minimumAge
    }

    private nonisolated static func reapCandidate(
        named name: String,
        in rootDescriptor: Int32,
        effectiveUserID: uid_t,
        now: Date,
        minimumAge: TimeInterval
    ) {
        var pathMetadata = stat()
        guard Darwin.fstatat(
            rootDescriptor,
            name,
            &pathMetadata,
            AT_SYMLINK_NOFOLLOW
        ) == 0 else { return }

        let directoryDescriptor = Darwin.openat(
            rootDescriptor,
            name,
            O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
        )
        guard directoryDescriptor >= 0 else { return }
        defer { Darwin.close(directoryDescriptor) }

        var openedMetadata = stat()
        guard Darwin.fstat(directoryDescriptor, &openedMetadata) == 0,
              pathMetadata.st_dev == openedMetadata.st_dev,
              pathMetadata.st_ino == openedMetadata.st_ino,
              let entryNames = directoryEntryNames(
                descriptor: directoryDescriptor
              ) else {
            return
        }

        var entries: [Entry] = []
        for entryName in entryNames {
            var entryMetadata = stat()
            guard Darwin.fstatat(
                directoryDescriptor,
                entryName,
                &entryMetadata,
                AT_SYMLINK_NOFOLLOW
            ) == 0 else {
                return
            }
            entries.append(Entry(
                name: entryName,
                metadata: metadata(from: entryMetadata)
            ))
        }

        guard isEligible(
            directoryName: name,
            directoryMetadata: metadata(from: openedMetadata),
            entries: entries,
            effectiveUserID: effectiveUserID,
            now: now,
            minimumAge: minimumAge
        ) else { return }

        for entry in entries {
            guard Darwin.unlinkat(
                directoryDescriptor,
                entry.name,
                0
            ) == 0 || errno == ENOENT else {
                return
            }
        }
        _ = Darwin.unlinkat(rootDescriptor, name, AT_REMOVEDIR)
    }

    private nonisolated static func directoryEntryNames(
        descriptor: Int32
    ) -> [String]? {
        let duplicatedDescriptor = Darwin.dup(descriptor)
        guard duplicatedDescriptor >= 0,
              let directory = Darwin.fdopendir(duplicatedDescriptor) else {
            if duplicatedDescriptor >= 0 {
                Darwin.close(duplicatedDescriptor)
            }
            return nil
        }
        defer { Darwin.closedir(directory) }

        var names: [String] = []
        errno = 0
        while let entry = Darwin.readdir(directory) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                    String(cString: $0)
                }
            }
            if name != "." && name != ".." {
                names.append(name)
            }
            errno = 0
        }
        return errno == 0 ? names : nil
    }

    private nonisolated static func isCandidateName(
        _ name: String,
        userID: uid_t
    ) -> Bool {
        let prefix = "mpvl-\(userID)-"
        guard name.hasPrefix(prefix) else { return false }
        return UUID(uuidString: String(name.dropFirst(prefix.count))) != nil
    }

    private nonisolated static func isOwnedPrivateDirectory(
        _ metadata: Metadata,
        effectiveUserID: uid_t
    ) -> Bool {
        metadata.owner == effectiveUserID
            && fileType(metadata.mode) == mode_t(S_IFDIR)
            && (metadata.mode & mode_t(0o077)) == 0
    }

    private nonisolated static func fileType(_ mode: mode_t) -> mode_t {
        mode & mode_t(S_IFMT)
    }

    private nonisolated static func metadata(from value: stat) -> Metadata {
        let timestamp = value.st_mtimespec
        return Metadata(
            owner: value.st_uid,
            mode: value.st_mode,
            modificationDate: Date(
                timeIntervalSince1970: Double(timestamp.tv_sec)
                    + Double(timestamp.tv_nsec) / 1_000_000_000
            )
        )
    }
}
