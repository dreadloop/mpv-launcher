import Foundation
import AppKit
import SwiftUI

class AppDelegate: NSObject, NSApplicationDelegate {
    static var isSilentLaunch = false
    private var launcherWindow: NSWindow?
    
    func applicationWillFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments.dropFirst().filter {
            !$0.hasPrefix("-psn") && !$0.hasPrefix("-NS") && !$0.hasPrefix("-apple")
        }
        
        if let firstArg = args.first, !firstArg.isEmpty {
            AppDelegate.isSilentLaunch = true
            MPVProcessManager.launch(target: firstArg)
            exit(0)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !AppDelegate.isSilentLaunch else { return }
        showLauncherWindow()
    }
    
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        AppDelegate.isSilentLaunch = true
        for file in filenames {
            MPVProcessManager.launch(target: file)
        }
        exit(0)
    }
    
    func application(_ application: NSApplication, open urls: [URL]) {
        AppDelegate.isSilentLaunch = true
        for url in urls {
            let target = url.isFileURL ? url.path : url.absoluteString
            MPVProcessManager.launch(target: target)
        }
        exit(0)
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

        let contentController = NSHostingController(rootView: ContentView())
        let window = NSWindow(contentViewController: contentController)
        window.title = "MPV Launcher"
        window.styleMask = [.titled, .closable, .miniaturizable]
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
