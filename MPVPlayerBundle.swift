import CryptoKit
import Darwin
import Foundation

/// Gives an unbundled mpv executable its own macOS identity without copying it
/// or inserting another process between Foundation Process and the player.
enum MPVPlayerBundle {
    static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MPV Launcher Players", isDirectory: true)
    }

    static var defaultRoots: [URL] {
        [defaultRoot, defaultRoot.deletingLastPathComponent()
            .appendingPathComponent("MPV Launcher Recovery Players", isDirectory: true)]
    }

    struct PreparationFailure: LocalizedError {
        struct Attempt {
            let location: URL
            let cause: any Error
        }
        let attempts: [Attempt]
        // Keep every structured cause, but summarize exhausted roots in the UI.
        private var summary: String {
            let lines = attempts.prefix(3).map { attempt in
                let detail = (attempt.cause as? PreparationFailure)?.summary
                    ?? attempt.cause.localizedDescription
                return "\(attempt.location.path): \(detail)"
            }
            let omitted = attempts.count - lines.count
            return lines.joined(separator: "\n")
                + (omitted > 0 ? "\n\(omitted) additional unusable locations." : "")
        }

        private var underlyingCauses: [any Error] {
            attempts.flatMap { attempt in
                (attempt.cause as? PreparationFailure)?.underlyingCauses ?? [attempt.cause]
            }
        }

        var recoverySuggestion: String {
            let causes = underlyingCauses.map { $0 as NSError }
            var guidance: [String] = []
            if causes.contains(where: {
                $0.domain == NSPOSIXErrorDomain && ($0.code == Int(EACCES) || $0.code == Int(EPERM))
            }) {
                guidance.append("Check access permissions at the reported storage locations.")
            }
            if causes.contains(where: { $0.domain == NSPOSIXErrorDomain && $0.code == Int(ENOSPC) }) {
                guidance.append("Free disk space on the volume containing the reported storage locations.")
            }
            if causes.contains(where: { $0.domain == "MPVPlayerBundle" }) {
                guidance.append("Unexpected managed contents were left untouched. For manual cleanup, quit all mpv players first; affected Dock items may need repinning.")
            }
            return guidance.isEmpty ? "Check the reported storage errors and retry." : guidance.joined(separator: " ")
        }

        var errorDescription: String? {
            guard !attempts.isEmpty else { return "No managed player storage locations were provided." }
            return summary + "\n" + recoverySuggestion
        }
    }

    static func executable(for mpv: URL, roots: [URL]) throws -> URL {
        try validateExecutable(mpv)
        var attempts: [PreparationFailure.Attempt] = []
        for root in roots {
            do { return try executable(for: mpv, root: root) }
            catch { attempts.append(.init(location: root, cause: error)) }
        }
        throw PreparationFailure(attempts: attempts)
    }

    static func executable(for mpv: URL, root: URL = defaultRoot) throws -> URL {
        try prepare(for: mpv, root: root, verifySlot: verify)
    }

    // A verification seam permits deterministic post-publication failure tests.
    static func prepare(for mpv: URL, root: URL,
                        verifySlot: (URL, URL) throws -> URL) throws -> URL {
        try validateExecutable(mpv)
        let digest = try slotName(executablePath: mpv.path, metadata: metadata)
        try privateDirectory(root)
        var attempts: [PreparationFailure.Attempt] = []
        for index in 0...32 {
            let name = index == 0 ? digest : "\(digest)-recovery-\(index)"
            let slot = root.appendingPathComponent(name, isDirectory: true)
            var published = false
            var value = stat()
            if lstat(slot.path, &value) != 0 {
                let code = errno
                if code == ENOENT {
                    // Creation errors affect storage, rather than an existing slot.
                    // Stop this root instead of repeating the same failed write.
                    published = try publish(mpv: mpv, slot: slot, root: root)
                } else {
                    attempts.append(.init(location: slot,
                        cause: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)))
                    continue
                }
            }
            do { return try verifySlot(slot, mpv) }
            catch {
                attempts.append(.init(location: slot, cause: error))
                // A bundle we just created failing verification is not stale
                // storage. Stop this root rather than publishing more copies.
                if published { throw PreparationFailure(attempts: attempts) }
            }
        }
        throw PreparationFailure(attempts: attempts)
    }

    private static func publish(mpv: URL, slot: URL, root: URL) throws -> Bool {
        let manager = FileManager.default
        let staging = root.appendingPathComponent(".\(UUID().uuidString)", isDirectory: true)
        guard mkdir(staging.path, 0o700) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { try? manager.removeItem(at: staging) }
        let bundle = staging.appendingPathComponent("mpv.app", isDirectory: true)
        for directory in directories(in: bundle) { try privateDirectory(directory) }
        let info = try PropertyListSerialization.data(
            fromPropertyList: metadata, format: .xml, options: 0
        )
        try info.write(to: bundle.appendingPathComponent("Contents/Info.plist"))
        try manager.setAttributes([.posixPermissions: 0o600],
                                  ofItemAtPath: bundle.appendingPathComponent("Contents/Info.plist").path)
        try manager.createSymbolicLink(
            atPath: bundle.appendingPathComponent("Contents/MacOS/mpv").path,
            withDestinationPath: mpv.path
        )
        // Publish a complete bundle atomically. Another launcher may have
        // published the same slot; validate that result instead of replacing it.
        if renamex_np(staging.path, slot.path, UInt32(RENAME_EXCL)) != 0 {
            guard errno == EEXIST || errno == ENOTEMPTY else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return false // Another publisher won; its slot may be stale.
        }
        return true
    }

    private static func verify(slot: URL, mpv: URL) throws -> URL {
        let manager = FileManager.default
        try verifyDirectory(slot)
        let bundle = slot.appendingPathComponent("mpv.app", isDirectory: true)
        for directory in directories(in: bundle) { try verifyDirectory(directory) }
        let infoURL = bundle.appendingPathComponent("Contents/Info.plist")
        var infoStat = stat()
        guard lstat(infoURL.path, &infoStat) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard infoStat.st_uid == geteuid(),
              infoStat.st_mode & S_IFMT == S_IFREG,
              infoStat.st_mode & 0o077 == 0,
              infoStat.st_size <= 4096,
              let info = try PropertyListSerialization.propertyList(
                from: Data(contentsOf: infoURL), options: [], format: nil
              ) as? [String: String], info == metadata else {
            throw invalidBundle(at: infoURL)
        }
        let executable = bundle.appendingPathComponent("Contents/MacOS/mpv")
        var linkStat = stat()
        guard lstat(executable.path, &linkStat) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard linkStat.st_uid == geteuid(), linkStat.st_mode & S_IFMT == S_IFLNK,
              try manager.destinationOfSymbolicLink(atPath: executable.path) == mpv.path else {
            throw invalidBundle(at: executable)
        }
        // Do not resolve this symlink: the bundle path is what gives mpv its
        // identity. The kernel still executes the original installed binary.
        return executable
    }

    private static let metadata = [
        "CFBundleName": "mpv",
        "CFBundleDisplayName": "mpv",
        "CFBundleIdentifier": "com.user.mpvlauncher.player",
        "CFBundleExecutable": "mpv",
        "CFBundlePackageType": "APPL",
        "CFBundleInfoDictionaryVersion": "6.0",
        "LSMinimumSystemVersion": "14.0"
    ]

    static func slotName(executablePath: String, metadata: [String: String]) throws -> String {
        let canonicalMetadata = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys])
        var input = Data(executablePath.utf8)
        input.append(0)
        input.append(canonicalMetadata)
        return SHA256.hash(data: input).map { String(format: "%02x", $0) }.joined()
    }

    static func validateExecutable(_ url: URL) throws {
        guard url.isFileURL else { throw executableError(url, "The mpv executable must be a local file.") }
        var value = stat()
        guard stat(url.path, &value) == 0 else {
            throw executableError(url, String(cString: strerror(errno)))
        }
        guard value.st_mode & S_IFMT == S_IFREG else {
            throw executableError(url, "The mpv executable is not a regular file.")
        }
        guard access(url.path, X_OK) == 0 else {
            throw executableError(url, "The mpv file does not have executable permission.")
        }
    }

    private static func executableError(_ url: URL, _ reason: String) -> NSError {
        NSError(domain: "MPVExecutable", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "\(reason)\n\(url.path)"
        ])
    }

    private static func invalidBundle(at url: URL) -> NSError {
        NSError(domain: "MPVPlayerBundle", code: 1, userInfo: [
            NSLocalizedDescriptionKey:
                "Unexpected managed bundle contents or permissions at \(url.path). "
                + "This location cannot be reused."
        ])
    }

    private static func directories(in bundle: URL) -> [URL] {
        [bundle, bundle.appendingPathComponent("Contents", isDirectory: true),
         bundle.appendingPathComponent("Contents/MacOS", isDirectory: true)]
    }

    private static func privateDirectory(_ url: URL) throws {
        if mkdir(url.path, 0o700) != 0, errno != EEXIST {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try verifyDirectory(url)
    }

    private static func verifyDirectory(_ url: URL) throws {
        var value = stat()
        guard lstat(url.path, &value) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard value.st_uid == geteuid(), value.st_mode & S_IFMT == S_IFDIR,
              value.st_mode & 0o077 == 0 else { throw invalidBundle(at: url) }
    }
}
