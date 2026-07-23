import Foundation
import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    static var isSilentLaunch = false
    
    func applicationWillFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments.dropFirst().filter {
            !$0.hasPrefix("-psn") && !$0.hasPrefix("-NS") && !$0.hasPrefix("-apple")
        }
        
        if let firstArg = args.first, !firstArg.isEmpty {
            AppDelegate.isSilentLaunch = true
            MPVProcessManager.launch(target: firstArg)
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }
    
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        AppDelegate.isSilentLaunch = true
        for file in filenames {
            MPVProcessManager.launch(target: file)
        }
        // Acknowledge openFiles AppleEvent back to LaunchServices
        sender.reply(toOpenOrPrint: .success)
        
        // Defer termination to next runloop cycle so LaunchServices processes the reply cleanly
        DispatchQueue.main.async {
            NSApp.terminate(nil)
        }
    }
    
    func application(_ application: NSApplication, open urls: [URL]) {
        AppDelegate.isSilentLaunch = true
        for url in urls {
            let target = url.isFileURL ? url.path : url.absoluteString
            MPVProcessManager.launch(target: target)
        }
        DispatchQueue.main.async {
            NSApp.terminate(nil)
        }
    }
    
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        return !AppDelegate.isSilentLaunch
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }
}
