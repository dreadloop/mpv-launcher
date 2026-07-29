import Testing
@testable import MPVLauncher

@Suite("MPV custom URL scheme")
struct MPVURLSchemeTests {
    @Test("Preserves a wrapped HTTPS URL for mpv to interpret")
    @MainActor
    func preservesWrappedHTTPSURL() {
        let input = "mpv://https://example.com/watch?v=123#details"

        guard case .success(let target) =
                MPVProcessManager.validatedTarget(input) else {
            Issue.record("Expected the mpv URL to pass launcher validation")
            return
        }

        #expect(target.original == input)
        #expect(target.resolved == input)
        #expect(target.displayName == input)
    }

    @Test("Trims only surrounding whitespace from a wrapped URL")
    @MainActor
    func trimsSurroundingWhitespace() {
        let input = " \nmpv://https://example.com/video?q=a%20b#chapter-2 \t"
        let expected = "mpv://https://example.com/video?q=a%20b#chapter-2"

        guard case .success(let target) =
                MPVProcessManager.validatedTarget(input) else {
            Issue.record("Expected the trimmed mpv URL to pass validation")
            return
        }

        #expect(target.original == input)
        #expect(target.resolved == expected)
        #expect(target.displayName == expected)
    }
}
