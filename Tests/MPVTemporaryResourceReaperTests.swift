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
        let socket = MPVTemporaryResourceReaper.Entry(
            name: "ipc.sock",
            metadata: metadata(type: S_IFSOCK, permissions: 0o700, date: old)
        )

        #expect(isEligible(directoryName, directory, [socket]))
        #expect(!isEligible(
            "mpvl-\(userID)-not-a-uuid",
            directory,
            [socket]
        ))
        #expect(!isEligible(
            directoryName,
            metadata(
                type: S_IFDIR,
                permissions: 0o700,
                date: old,
                owner: userID &+ 1
            ),
            [socket]
        ))
        #expect(!isEligible(
            directoryName,
            metadata(type: S_IFREG, permissions: 0o700, date: old),
            [socket]
        ))
        #expect(!isEligible(
            directoryName,
            metadata(type: S_IFDIR, permissions: 0o755, date: old),
            [socket]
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
                name: "ipc.sock",
                metadata: metadata(
                    type: S_IFSOCK,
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
        let freshSocket = MPVTemporaryResourceReaper.Entry(
            name: "ipc.sock",
            metadata: metadata(
                type: S_IFSOCK,
                permissions: 0o600,
                date: now
            )
        )
        let boundarySocket = MPVTemporaryResourceReaper.Entry(
            name: "ipc.sock",
            metadata: metadata(
                type: S_IFSOCK,
                permissions: 0o600,
                date: now.addingTimeInterval(-minimumAge)
            )
        )

        #expect(!isEligible(directoryName, directory, [freshSocket]))
        #expect(!isEligible(directoryName, directory, [boundarySocket]))
    }

    @Test("Removes verified stale resources and preserves unsafe candidates")
    func filesystemReaping() throws {
        // A normal test temp path plus the IPC directory exceeds macOS's
        // 104-byte Unix socket path limit. The UUID root still isolates this test.
        let root = URL(fileURLWithPath: "/tmp/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { TestSupport.removeTemporaryItem(root) }
        let old = now.addingTimeInterval(-minimumAge - 60)

        let stale = try makeCandidate(
            root: root,
            suffix: "00000000-0000-0000-0000-000000000010",
            socketDate: old,
            directoryDate: old
        )
        let staleEmpty = try makeCandidate(
            root: root,
            suffix: "00000000-0000-0000-0000-000000000011",
            socketDate: nil,
            directoryDate: old
        )
        let freshSocket = try makeCandidate(
            root: root,
            suffix: "00000000-0000-0000-0000-000000000012",
            socketDate: now,
            directoryDate: old
        )
        let unexpected = try makeCandidate(
            root: root,
            suffix: "00000000-0000-0000-0000-000000000013",
            socketDate: old,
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
        #expect(FileManager.default.fileExists(atPath: freshSocket.path))
        #expect(FileManager.default.fileExists(atPath: unexpected.path))
        #expect(FileManager.default.fileExists(atPath: malformed.path))
    }

    @Test("An obsolete diagnostic file is unexpected content and remains untouched")
    func doesNotReapObsoleteLog() throws {
        let root = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(root) }
        let old = now.addingTimeInterval(-minimumAge - 60)
        let directory = try makeCandidate(root: root,
            suffix: "00000000-0000-0000-0000-000000000014", socketDate: nil, directoryDate: old)
        let log = directory.appendingPathComponent("stderr.log", isDirectory: false)
        try Data("old diagnostic".utf8).write(to: log)
        try setModificationDate(old, at: log)
        try setModificationDate(old, at: directory)
        MPVTemporaryResourceReaper.reapStaleResources(rootURL: root,
            effectiveUserID: userID, now: now, minimumAge: minimumAge)
        #expect(try Data(contentsOf: log) == Data("old diagnostic".utf8))
        #expect(FileManager.default.fileExists(atPath: directory.path))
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
        socketDate: Date?,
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
        if let socketDate {
            let socketURL = directory.appendingPathComponent("ipc.sock", isDirectory: false)
            try bindSocket(at: socketURL)
            try setModificationDate(socketDate, at: socketURL)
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

    private func bindSocket(at url: URL) throws {
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(descriptor >= 0)
        defer { Darwin.close(descriptor) }
        var address = sockaddr_un()
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        try #require(url.path.utf8.count < MemoryLayout.size(ofValue: address.sun_path))
        url.path.withCString { source in
            withUnsafeMutableBytes(of: &address.sun_path) { destination in
                destination.baseAddress?.copyMemory(from: source, byteCount: url.path.utf8.count)
            }
        }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(result == 0)
    }

    private func setModificationDate(_ date: Date, at url: URL) throws {
        try FileManager.default.setAttributes(
            [.modificationDate: date],
            ofItemAtPath: url.path
        )
    }
}
