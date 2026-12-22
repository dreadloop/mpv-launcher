import Foundation
import AppKit
import SwiftUI

enum WindowPlacement {
    // Overlay scroll bars stay hidden at rest, so this height leaves part of a
    // fifth recent row showing as the cue that the launcher's list scrolls.
    static let contentSize = NSSize(width: 340, height: 358)

    static func centeredOrigin(
        windowFrame: NSRect,
        visibleFrame: NSRect
    ) -> NSPoint {
        NSPoint(
            x: visibleFrame.midX - windowFrame.width / 2,
            y: visibleFrame.midY - windowFrame.height / 2
        )
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private let viewModel: LauncherViewModel
    private let showsWindow: Bool
    private var launcherWindow: NSWindow?

    init(viewModel: LauncherViewModel = LauncherViewModel(), showsWindow: Bool = true) {
        self.viewModel = viewModel
        self.showsWindow = showsWindow
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        showLauncherWindow()
        viewModel.reconcileRecentDocumentsIfIdle()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A handed-off mpv must finish its last writes before this end of its
        // connection stops being read, or mpv cannot quit later. Quit again once
        // they finish; terminateLater would wait inside the current main-actor
        // work, which the drain may need.
        // Postponing a logout, restart, or shutdown would cancel it, so let those
        // proceed even if mpv may later fail to quit.
        let isSystemQuit = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil
        guard MPVLaunchSession.hasPendingHandoffs, !isSystemQuit else { return .terminateNow }
        MPVLaunchSession.afterPendingHandoffs { sender.terminate(nil) }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.prepareForApplicationTermination()
        MPVLaunchSession.terminatePendingChildren()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        showLauncherWindow()
        let targets = urls.map(MPVProcessManager.inputTarget(from:))
        viewModel.launch(targets)
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        if !flag {
            showLauncherWindow()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(
        _ sender: NSApplication
    ) -> Bool {
        true
    }

    @objc func openFile(_ sender: Any?) {
        viewModel.openFilePicker()
    }

    @objc func openURL(_ sender: Any?) {
        viewModel.showURLInput()
    }

    @objc func openURLFromClipboard(_ sender: Any?) {
        viewModel.launchURLFromClipboard()
    }

    @objc func reopenMostRecentLaunch(_ sender: Any?) {
        viewModel.reopenMostRecentLaunch()
    }

    @objc func openMPVConfigFolder(_ sender: Any?) {
        viewModel.openMPVConfigDirectory()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(reopenMostRecentLaunch(_:)) {
            return viewModel.hasRecentLaunches
        }
        return true
    }

    /// Also restores a minimized window, which activating the app does not do.
    func showLauncherWindow() {
        guard showsWindow else { return }
        // A launch can fail while the file picker is open. Leave its keyboard
        // focus alone; the picker's own action already restored the window.
        guard NSApp.modalWindow == nil else {
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        if let launcherWindow {
            launcherWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentController = NSHostingController(rootView: ContentView(viewModel: viewModel))
        let window = NSWindow(contentViewController: contentController)
        window.title = "mpv Launcher"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.isRestorable = false

        let contentRect = NSRect(origin: .zero, size: WindowPlacement.contentSize)
        window.setFrame(
            window.frameRect(forContentRect: contentRect),
            display: false
        )
        centerWindowOnMainScreen(window)

        launcherWindow = window
        window.makeKeyAndOrderFront(nil)
        // With macOS keyboard navigation on, AppKit would focus the first tile
        // and draw its ring on open. The first Tab still enters the controls.
        window.makeFirstResponder(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func centerWindowOnMainScreen(_ window: NSWindow) {
        guard let visibleFrame = NSScreen.main?.visibleFrame else {
            window.center()
            return
        }
        window.setFrameOrigin(
            WindowPlacement.centeredOrigin(
                windowFrame: window.frame,
                visibleFrame: visibleFrame
            )
        )
    }
}
