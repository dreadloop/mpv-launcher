import AppKit
import Testing
@testable import MPVLauncher

@Suite("App open events")
@MainActor
struct AppDelegateOpenEventTests {
    private final class Recorder {
        var targets: [String] = []
    }

    private func makeDelegate(recording recorder: Recorder) -> AppDelegate {
        let model = LauncherViewModel(dependencies: .init(
            validatedTarget: { target in
                recorder.targets.append(target)
                return .failure(MPVLaunchFailure(title: "Failed", message: "", details: nil))
            },
            launch: { _, _, _, _, _ in nil },
            recentLaunches: { [] }, removeRecentLaunch: { _ in },
            clearRecentLaunches: {}, terminateApplication: {}, activateApplication: {}
        ))
        return AppDelegate(viewModel: model, showsWindow: false)
    }

    @Test("Opened URLs form one ordered batch and keep their absolute form")
    func openedURLsFormOneBatch() async {
        let recorder = Recorder()
        let delegate = makeDelegate(recording: recorder)
        delegate.application(NSApplication.shared, open: [
            URL(fileURLWithPath: "/tmp/first item.mkv"),
            URL(string: "mpv://https://example.com/video")!
        ])
        #expect(await TestSupport.waitUntil { recorder.targets.count == 2 })
        #expect(recorder.targets == ["file:///tmp/first%20item.mkv", "mpv://https://example.com/video"])
    }

    @Test("An opened web link keeps its credentials, query, and fragment")
    func openedWebLinkKeepsAbsoluteForm() async throws {
        let recorder = Recorder()
        let delegate = makeDelegate(recording: recorder)
        let link = "https://user:pw@example.com:8443/a%2Fb?id=1#frag"
        delegate.application(NSApplication.shared, open: [try #require(URL(string: link))])
        #expect(await TestSupport.waitUntil { recorder.targets == [link] })
    }
}
