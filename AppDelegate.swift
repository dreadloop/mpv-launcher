import Foundation
import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let viewModel = LauncherViewModel()
    private var launcherWindow: NSWindow?
    private var pendingLaunchTargets: [String] = []

    func applicationWillFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments.dropFirst().filter {
            !$0.hasPrefix("-psn") && !$0.hasPrefix("-NS") && !$0.hasPrefix("-apple")
        }
        pendingLaunchTargets = Array(args)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        showLauncherWindow()
        if !pendingLaunchTargets.isEmpty {
            let targets = pendingLaunchTargets
            pendingLaunchTargets.removeAll()
            viewModel.launch(targets)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel.prepareForApplicationTermination()
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        guard !filenames.isEmpty else { return }
        showLauncherWindow()
        viewModel.launch(filenames)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        showLauncherWindow()
        let targets = urls.map { url in
            url.isFileURL ? url.path : url.absoluteString
        }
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

    private func showLauncherWindow() {
        if let launcherWindow {
            launcherWindow.center()
            launcherWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentController = NSHostingController(rootView: ContentView(viewModel: viewModel))
        let window = NSWindow(contentViewController: contentController)
        window.title = "MPV Launcher"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.isRestorable = false

        let contentRect = NSRect(
            origin: .zero,
            size: NSSize(width: 340, height: 338)
        )
        var windowFrame = window.frameRect(forContentRect: contentRect)
        if let screenFrame = NSScreen.main?.visibleFrame {
            windowFrame.origin = NSPoint(
                x: screenFrame.midX - windowFrame.width / 2,
                y: screenFrame.midY - windowFrame.height / 2
            )
        }
        window.setFrame(windowFrame, display: false)

        launcherWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
