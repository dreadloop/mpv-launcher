import AppKit
import Testing
@testable import MPVLauncher

@Suite("Drop target loading")
struct DropTargetLoaderTests {
    @Test("Uses a fallback when a failed provider supplies no error")
    @MainActor
    func describesFailureWithoutProviderError() {
        let accumulator = DropAccumulator(count: 1)

        let result = accumulator.record(
            target: nil,
            errorDescription: nil,
            at: 0
        )

        #expect(
            result?.errorDescription
                == DropAccumulator.missingErrorDescription
        )
    }

    @Test("Prefers a useful provider error over the fallback")
    @MainActor
    func preservesLaterProviderError() {
        let accumulator = DropAccumulator(count: 2)

        let firstResult = accumulator.record(
            target: nil,
            errorDescription: nil,
            at: 0
        )
        let finalResult = accumulator.record(
            target: nil,
            errorDescription: "The item could not be decoded.",
            at: 1
        )

        #expect(firstResult?.targets == nil)
        #expect(
            finalResult?.errorDescription
                == "The item could not be decoded."
        )
    }

    @Test("Duplicate callbacks cannot complete a drop before every provider finishes")
    @MainActor
    func ignoresRepeatedProviderCallbacks() {
        let accumulator = DropAccumulator(count: 2)
        #expect(accumulator.record(target: "test:first", errorDescription: nil, at: 0)?.targets == nil)
        #expect(accumulator.record(target: nil, errorDescription: "Duplicate error", at: 0)?.targets == nil)
        let result = accumulator.record(target: "test:second", errorDescription: nil, at: 1)
        #expect(result?.targets == ["test:first", "test:second"])
        #expect(result?.errorDescription == nil)
        #expect(accumulator.record(target: "test:late", errorDescription: nil, at: 1)?.targets == nil)
    }

    @Test("A repeated failure cannot replace the first result from a provider")
    @MainActor
    func retainsFirstProviderFailure() {
        let accumulator = DropAccumulator(count: 2)
        #expect(accumulator.record(target: nil, errorDescription: "Original error", at: 0)?.targets == nil)
        #expect(accumulator.record(target: "test:replacement", errorDescription: nil, at: 0)?.targets == nil)
        let result = accumulator.record(target: "test:second", errorDescription: nil, at: 1)
        #expect(result?.targets == ["test:second"])
        #expect(result?.errorDescription == "Original error")
    }

    @Test("Loads a plain-text URL when no URL object is available")
    func loadsPlainTextURL() async {
        let expected = "https://example.com/watch?v=123"
        let provider = NSItemProvider(object: NSString(string: expected))

        let result = await loadTarget(from: provider)

        #expect(result.target == expected)
        #expect(result.errorDescription == nil)
    }

    @Test("Loads a URL object when the provider also offers plain text")
    func loadsURLObjectFromMultiRepresentationProvider() async {
        let expected = URL(string: "https://example.com/from-url")!
        let provider = NSItemProvider(object: expected as NSURL)
        provider.registerObject(
            NSString(string: expected.absoluteString),
            visibility: .all
        )

        let result = await loadTarget(from: provider)

        #expect(result.target == expected.absoluteString)
        #expect(result.errorDescription == nil)
    }

    @Test("Retains file URL authority for validation")
    func preservesFileURL() async {
        let expected = URL(fileURLWithPath: "/tmp/example.mp4")
        let provider = NSItemProvider(object: expected as NSURL)

        let result = await loadTarget(from: provider)

        #expect(result.target == expected.absoluteString)
        #expect(result.errorDescription == nil)
    }

    @Test("Dropped file URLs retain a nonlocal authority for rejection")
    func preservesRemoteFileAuthority() async throws {
        let expected = try #require(URL(string: "file://remote-host/tmp/example.mp4"))
        let provider = NSItemProvider(object: expected as NSURL)
        let result = await loadTarget(from: provider)
        #expect(result.target == expected.absoluteString)
    }

    @Test("Does not add HTTPS to plain text")
    func preservesSchemeLessText() async {
        let expected = "example.com/video"
        let provider = NSItemProvider(object: NSString(string: expected))

        let result = await loadTarget(from: provider)

        #expect(result.target == expected)
    }

    private func loadTarget(
        from provider: NSItemProvider
    ) async -> (target: String?, errorDescription: String?) {
        await withCheckedContinuation { continuation in
            DropTargetLoader.loadTarget(from: provider) {
                target,
                errorDescription in
                continuation.resume(
                    returning: (target, errorDescription)
                )
            }
        }
    }
}
