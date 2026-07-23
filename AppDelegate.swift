import Foundation
import AppKit

class AppDelegate: NSObject, NSApplicationDelegate {
    static var isSilentLaunch = false
    
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Filter out macOS internal flags like -psn_0_12345 or -NSDocumentRevisionsDebugMode
        let args = CommandLine.arguments.dropFirst().filter {
            !$0.hasPrefix("-psn") && !$0.hasPrefix("-NS") && !$0.hasPrefix("-apple")
        }
        
        if let firstArg = args.first, !firstArg.isEmpty {
            AppDelegate.isSilentLaunch = true
            MPVProcessManager.launch(target: firstArg, quitAfterLaunch: true)
        }
    }
    
    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        AppDelegate.isSilentLaunch = true
        for file in filenames {
            MPVProcessManager.launch(target: file, quitAfterLaunch: true)
        }
        sender.reply(toOpenOrPrint: .success)
    }
    
    func application(_ application: NSApplication, open urls: [URL]) {
        AppDelegate.isSilentLaunch = true
        for url in urls {
            let target = url.isFileURL ? url.path : url.absoluteString
            MPVProcessManager.launch(target: target, quitAfterLaunch: true)
        }
    }
    
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        return !AppDelegate.isSilentLaunch
    }
    
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }
}
