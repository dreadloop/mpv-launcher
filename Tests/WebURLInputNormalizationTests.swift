import Testing
@testable import MPVLauncher

@Suite("Web URL input normalization")
struct WebURLInputNormalizationTests {
    @Test("Adds HTTPS to a scheme-less web address")
    func addsHTTPSForSchemeLessWebAddress() {
        #expect(
            MPVProcessManager.normalizedWebURLInput(
                "example.com/watch?v=123#details"
            ) == "https://example.com/watch?v=123#details"
        )
    }

    @Test("Trims surrounding whitespace before adding HTTPS")
    func trimsWhitespaceBeforeAddingHTTPS() {
        #expect(
            MPVProcessManager.normalizedWebURLInput(
                "  www.example.com/video  \n"
            ) == "https://www.example.com/video"
        )
    }

    @Test("Preserves an explicit HTTPS URL")
    func preservesExplicitHTTPSURL() {
        #expect(
            MPVProcessManager.normalizedWebURLInput(
                "https://example.com/video"
            ) == "https://example.com/video"
        )
    }

    @Test("Preserves an explicit HTTP URL")
    func preservesExplicitHTTPURL() {
        #expect(
            MPVProcessManager.normalizedWebURLInput(
                "http://example.com/video"
            ) == "http://example.com/video"
        )
    }

    @Test("Preserves other explicit URL schemes")
    func preservesOtherExplicitSchemes() {
        #expect(
            MPVProcessManager.normalizedWebURLInput(
                "rtsp://media.example.com/live"
            ) == "rtsp://media.example.com/live"
        )
    }

    @Test("Completes a protocol-relative web address")
    func completesProtocolRelativeWebAddress() {
        #expect(
            MPVProcessManager.normalizedWebURLInput(
                "//media.example.com/video"
            ) == "https://media.example.com/video"
        )
    }

    @Test("Produces a URL accepted by target validation")
    @MainActor
    func producesURLAcceptedByTargetValidation() {
        let input = MPVProcessManager.normalizedWebURLInput(
            "media.example.com/video"
        )

        guard case .success(let target) =
                MPVProcessManager.validatedTarget(input) else {
            Issue.record("Expected normalized web URL to pass validation")
            return
        }

        #expect(target.resolved == "https://media.example.com/video")
    }

    @Test("Leaves empty input empty")
    func emptyInputRemainsEmpty() {
        #expect(
            MPVProcessManager.normalizedWebURLInput(" \n ").isEmpty
        )
    }
}
