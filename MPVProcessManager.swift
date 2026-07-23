import Foundation
import AppKit

struct MPVProcessManager {
    /// Discovers the location of the `mpv` binary on the system.
    static func findMPVPath() -> String? {
        let candidates = [
            "/opt/homebrew/bin/mpv",
            "/usr/local/bin/mpv",
            "/usr/bin/mpv",
            NSString(string: "~/.homebrew/bin/mpv").expandingTildeInPath
        ]
        
        for candidate in candidates {
            if FileManager.default.fileExists(atPath: candidate) {
                return candidate
            }
        }
        
        // Fallback: search system PATH via `which mpv`
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        process.arguments = ["mpv"]
        let pipe = Pipe()
        process.standardOutput = pipe
        
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !output.isEmpty,
               FileManager.default.fileExists(atPath: output) {
                return output
            }
        } catch {
            // Process failed
        }
        
        return nil
    }
    
    /// Spawns `mpv` with the given target (file path or URL) and optionally quits the launcher.
    @discardableResult
    static func launch(target: String, quitAfterLaunch: Bool = true) -> Bool {
        guard let mpvPath = findMPVPath() else {
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "MPV Executable Not Found"
                alert.informativeText = "Could not locate 'mpv' at /opt/homebrew/bin/mpv or in your PATH.\n\nPlease install mpv via Homebrew:\n  brew install mpv"
                alert.alertStyle = .critical
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
            return false
        }
        
        let process = Process()
        process.executableURL = URL(fileURLWithPath: mpvPath)
        process.arguments = [target]
        
        var env = ProcessInfo.processInfo.environment
        let path = env["PATH"] ?? ""
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(path)"
        process.environment = env
        
        do {
            try process.run()
            if quitAfterLaunch {
                // Give process time to spawn, then exit cleanly
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    NSApp.terminate(nil)
                }
            }
            return true
        } catch {
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Failed to Launch MPV"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .critical
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
            return false
        }
    }
}
