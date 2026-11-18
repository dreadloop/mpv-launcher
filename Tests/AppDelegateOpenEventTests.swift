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

    @Test("A URL Apple event submits its direct object unchanged")
    func urlEventSubmitsDirectObject() async {
        let recorder = Recorder()
        let delegate = makeDelegate(recording: recorder)
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kAEGetURL), eventID: AEEventID(kAEGetURL),
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(string: "https://example.com/video?id=1"), forKeyword: keyDirectObject)
        delegate.handleGetURLEvent(event, withReplyEvent: .null())
        #expect(await TestSupport.waitUntil { recorder.targets == ["https://example.com/video?id=1"] })
    }
}
