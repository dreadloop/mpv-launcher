import Foundation
import AppKit
import SwiftUI

enum WindowPlacement {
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
    private var launcherWindow: NSWindow?

    init(viewModel: LauncherViewModel = LauncherViewModel()) {
        self.viewModel = viewModel
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // AppKit recommends installing custom Apple-event handlers here,
        // before the application receives its first event. In particular, a
        // URL that caused a cold launch must not race handler registration.
        installURLEventHandler()
        // Stale cleanup need not delay the first window. The reaper verifies
        // age and ownership, so concurrent launches' fresh resources stay intact.
        Task.detached(priority: .utility) {
            MPVTemporaryResourceReaper.reapStaleResources()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        showLauncherWindow()
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.prepareForApplicationTermination()
        MPVLaunchSession.terminatePendingChildren()
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        guard !filenames.isEmpty else { return }
        showLauncherWindow()
        viewModel.launch(filenames)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        showLauncherWindow()
        let targets = urls.map(MPVProcessManager.inputTarget(from:))
        viewModel.launch(targets)
    }

    private func installURLEventHandler() {
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kAEGetURL),
            andEventID: AEEventID(kAEGetURL)
        )
    }

    @objc func handleGetURLEvent(
        _ event: NSAppleEventDescriptor,
        withReplyEvent replyEvent: NSAppleEventDescriptor
    ) {
        guard let urlString = event.paramDescriptor(
            forKeyword: keyDirectObject
        )?.stringValue,
            !urlString.isEmpty
        else { return }
        showLauncherWindow()
        viewModel.launch([urlString])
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

    @objc func showRecentLaunches(_ sender: Any?) {
        showLauncherWindow()
        viewModel.showRecentLaunches()
    }

    @objc func reopenMostRecentLaunch(_ sender: Any?) {
        showLauncherWindow()
        viewModel.reopenMostRecentLaunch()
    }

    @objc func selectRecentTitleDisplayMode(_ sender: NSMenuItem) {
        guard let rawValue = sender.representedObject as? String,
              let mode = MPVRecentTitle.DisplayMode(rawValue: rawValue) else { return }
        viewModel.selectRecentTitleDisplayMode(mode)
    }

    @objc func cycleRecentTitleDisplayMode(_ sender: Any?) {
        viewModel.cycleRecentTitleDisplayMode()
    }

    @objc func openMPVConfigFolder(_ sender: Any?) {
        viewModel.openMPVConfigDirectory()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(showRecentLaunches(_:)) {
            return viewModel.canShowRecentLaunches
        }
        if menuItem.action == #selector(reopenMostRecentLaunch(_:)) {
            return viewModel.hasRecentLaunches
        }
        if menuItem.action == #selector(selectRecentTitleDisplayMode(_:)) {
            guard let rawValue = menuItem.representedObject as? String,
                  let mode = MPVRecentTitle.DisplayMode(rawValue: rawValue) else { return false }
            menuItem.state = viewModel.recentTitleDisplayMode == mode ? .on : .off
            return viewModel.canSelectRecentTitleDisplayMode
        }
        if menuItem.action == #selector(cycleRecentTitleDisplayMode(_:)) {
            return viewModel.canSelectRecentTitleDisplayMode
        }
        return true
    }

    private func showLauncherWindow() {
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

        let titleModeAccessory = NSTitlebarAccessoryViewController()
        titleModeAccessory.layoutAttribute = .right
        titleModeAccessory.view = NSHostingView(
            rootView: RecentTitleModeControl(viewModel: viewModel)
        )
        titleModeAccessory.view.setFrameSize(titleModeAccessory.view.fittingSize)
        window.addTitlebarAccessoryViewController(titleModeAccessory)

        let contentRect = NSRect(
            origin: .zero,
            size: NSSize(width: 340, height: 338)
        )
        window.setFrame(
            window.frameRect(forContentRect: contentRect),
            display: false
        )
        centerWindowOnMainScreen(window)

        launcherWindow = window
        window.makeKeyAndOrderFront(nil)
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
