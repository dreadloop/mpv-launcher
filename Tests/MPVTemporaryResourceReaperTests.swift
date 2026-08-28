import Darwin
import Foundation
import Testing
@testable import MPVLauncher

@Suite("Temporary resource reaping", .serialized)
struct MPVTemporaryResourceReaperTests {
    private let userID = geteuid()
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let minimumAge: TimeInterval = 24 * 60 * 60

    @Test("Accepts only old, private resources with expected contents")
    func eligibility() {
        let directoryName = candidateName(suffix: "00000000-0000-0000-0000-000000000001")
        let old = now.addingTimeInterval(-minimumAge - 1)
        let directory = metadata(type: S_IFDIR, permissions: 0o700, date: old)
        let log = MPVTemporaryResourceReaper.Entry(
            name: "stderr.log",
            metadata: metadata(type: S_IFREG, permissions: 0o600, date: old)
        )
        let socket = MPVTemporaryResourceReaper.Entry(
            name: "ipc.sock",
            metadata: metadata(type: S_IFSOCK, permissions: 0o700, date: old)
        )

        #expect(isEligible(directoryName, directory, [log, socket]))
        #expect(!isEligible(
            "mpvl-\(userID)-not-a-uuid",
            directory,
            [log, socket]
        ))
        #expect(!isEligible(
            directoryName,
            metadata(
                type: S_IFDIR,
                permissions: 0o700,
                date: old,
                owner: userID &+ 1
            ),
            [log, socket]
        ))
        #expect(!isEligible(
            directoryName,
            metadata(type: S_IFREG, permissions: 0o700, date: old),
            [log, socket]
        ))
        #expect(!isEligible(
            directoryName,
            metadata(type: S_IFDIR, permissions: 0o755, date: old),
            [log, socket]
        ))
        #expect(!isEligible(
            directoryName,
            directory,
            [MPVTemporaryResourceReaper.Entry(
                name: "unexpected",
                metadata: metadata(
                    type: S_IFREG,
                    permissions: 0o600,
                    date: old
                )
            )]
        ))
        #expect(!isEligible(
            directoryName,
            directory,
            [MPVTemporaryResourceReaper.Entry(
                name: "stderr.log",
                metadata: metadata(
                    type: S_IFREG,
                    permissions: 0o644,
                    date: old
                )
            )]
        ))
        #expect(!isEligible(
            directoryName,
            directory,
            [MPVTemporaryResourceReaper.Entry(
                name: "ipc.sock",
                metadata: metadata(
                    type: S_IFREG,
                    permissions: 0o600,
                    date: old
                )
            )]
        ))
        #expect(!isEligible(
            directoryName,
            directory,
            [MPVTemporaryResourceReaper.Entry(
                name: "stderr.log",
                metadata: metadata(
                    type: S_IFREG,
                    permissions: 0o600,
                    date: old,
                    owner: userID &+ 1
                )
            )]
        ))
    }

    @Test("Uses the newest expected timestamp and a strict age boundary")
    func newestTimestampControlsEligibility() {
        let directoryName = candidateName(suffix: "00000000-0000-0000-0000-000000000002")
        let old = now.addingTimeInterval(-minimumAge - 1)
        let directory = metadata(type: S_IFDIR, permissions: 0o700, date: old)
        let freshLog = MPVTemporaryResourceReaper.Entry(
            name: "stderr.log",
            metadata: metadata(
                type: S_IFREG,
                permissions: 0o600,
                date: now
            )
        )
        let boundaryLog = MPVTemporaryResourceReaper.Entry(
            name: "stderr.log",
            metadata: metadata(
                type: S_IFREG,
                permissions: 0o600,
                date: now.addingTimeInterval(-minimumAge)
            )
        )

        #expect(!isEligible(directoryName, directory, [freshLog]))
        #expect(!isEligible(directoryName, directory, [boundaryLog]))
    }

    @Test("Removes verified stale resources and preserves unsafe candidates")
    func filesystemReaping() throws {
        let root = try TestSupport.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = now.addingTimeInterval(-minimumAge - 60)

        let stale = try makeCandidate(
            root: root,
            suffix: "00000000-0000-0000-0000-000000000010",
            logDate: old,
            directoryDate: old
        )
        let staleEmpty = try makeCandidate(
            root: root,
            suffix: "00000000-0000-0000-0000-000000000011",
            logDate: nil,
            directoryDate: old
        )
        let freshLog = try makeCandidate(
            root: root,
            suffix: "00000000-0000-0000-0000-000000000012",
            logDate: now,
            directoryDate: old
        )
        let unexpected = try makeCandidate(
            root: root,
            suffix: "00000000-0000-0000-0000-000000000013",
            logDate: old,
            directoryDate: old,
            unexpectedChild: true
        )
        let malformed = root.appendingPathComponent(
            "mpvl-\(userID)-not-a-uuid",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: malformed,
            withIntermediateDirectories: false
        )
        try setModificationDate(old, at: malformed)

        MPVTemporaryResourceReaper.reapStaleResources(
            rootURL: root,
            effectiveUserID: userID,
            now: now,
            minimumAge: minimumAge
        )

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(!FileManager.default.fileExists(atPath: staleEmpty.path))
        #expect(FileManager.default.fileExists(atPath: freshLog.path))
        #expect(FileManager.default.fileExists(atPath: unexpected.path))
        #expect(FileManager.default.fileExists(atPath: malformed.path))
    }

    private func isEligible(
        _ name: String,
        _ directory: MPVTemporaryResourceReaper.Metadata,
        _ entries: [MPVTemporaryResourceReaper.Entry]
    ) -> Bool {
        MPVTemporaryResourceReaper.isEligible(
            directoryName: name,
            directoryMetadata: directory,
            entries: entries,
            effectiveUserID: userID,
            now: now,
            minimumAge: minimumAge
        )
    }

    private func candidateName(suffix: String) -> String {
        "mpvl-\(userID)-\(suffix)"
    }

    private func metadata(
        type: mode_t,
        permissions: mode_t,
        date: Date,
        owner: uid_t? = nil
    ) -> MPVTemporaryResourceReaper.Metadata {
        MPVTemporaryResourceReaper.Metadata(
            owner: owner ?? userID,
            mode: type | permissions,
            modificationDate: date
        )
    }

    private func makeCandidate(
        root: URL,
        suffix: String,
        logDate: Date?,
        directoryDate: Date,
        unexpectedChild: Bool = false
    ) throws -> URL {
        let directory = root.appendingPathComponent(
            candidateName(suffix: suffix),
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        if let logDate {
            let log = directory.appendingPathComponent("stderr.log")
            #expect(FileManager.default.createFile(
                atPath: log.path,
                contents: Data("diagnostic".utf8),
                attributes: [.posixPermissions: 0o600]
            ))
            try setModificationDate(logDate, at: log)
        }
        if unexpectedChild {
            let child = directory.appendingPathComponent("keep-me")
            #expect(FileManager.default.createFile(
                atPath: child.path,
                contents: Data(),
                attributes: [.posixPermissions: 0o600]
            ))
            try setModificationDate(directoryDate, at: child)
        }
        try setModificationDate(directoryDate, at: directory)
        return directory
    }

    private func setModificationDate(_ date: Date, at url: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path
        )
    }
}
