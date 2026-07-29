import Foundation

enum TestSupport {
    static func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(
                "MPVLauncherTests-\(UUID().uuidString)",
                isDirectory: true
            )
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: false
        )
        return url
    }

    static func removeTemporaryItem(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    static func writeWebloc(
        urlString: Any,
        to url: URL,
        format: PropertyListSerialization.PropertyListFormat = .xml
    ) throws {
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["URL": urlString],
            format: format,
            options: 0
        )
        try data.write(to: url)
    }

    static func waitUntil(
        timeoutNanoseconds: UInt64 = 3_000_000_000,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .nanoseconds(Int64(timeoutNanoseconds))
        while clock.now < deadline {
            if await MainActor.run(body: condition) {
                return true
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return await MainActor.run(body: condition)
    }
}
