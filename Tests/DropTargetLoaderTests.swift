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

    @Test("Converts a file URL object to a file-system path")
    func convertsFileURLToPath() async {
        let expected = URL(fileURLWithPath: "/tmp/example.mp4")
        let provider = NSItemProvider(object: expected as NSURL)

        let result = await loadTarget(from: provider)

        #expect(result.target == expected.path)
        #expect(result.errorDescription == nil)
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
