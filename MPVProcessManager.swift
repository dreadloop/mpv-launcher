import Foundation
import AppKit
import Darwin

// C constant for posix_spawnattr_setflags to set child process group
private let POSIX_SPAWN_SETPGRP_FLAG: Int16 = 0x0002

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
    
    /// Spawns `mpv` as a completely detached top-level process group via `posix_spawn`.
    @discardableResult
    static func launch(target: String) -> Bool {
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
        
        // 1. Initialize posix_spawn attributes with POSIX_SPAWN_SETPGRP_FLAG (0x0002) to detach process group completely
        var pid: pid_t = 0
        var attr: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attr)
        posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGRP_FLAG)
        
        // Prepare arguments: [mpvExecutablePath, target, nil]
        let args = [mpvPath, target]
        let cArgs = args.map { strdup($0) } + [nil]
        
        // Prepare environment with /opt/homebrew/bin in PATH
        var envDict = ProcessInfo.processInfo.environment
        let currentPath = envDict["PATH"] ?? ""
        envDict["PATH"] = "/opt/homebrew/bin:/usr/local/bin:\(currentPath)"
        let cEnv = envDict.map { strdup("\($0.key)=\($0.value)") } + [nil]
        
        // 2. Spawn mpv process independently
        let status = posix_spawn(&pid, mpvPath, nil, &attr, cArgs, cEnv)
        
        // Clean up C string allocations
        for ptr in cArgs where ptr != nil { free(ptr) }
        for ptr in cEnv where ptr != nil { free(ptr) }
        posix_spawnattr_destroy(&attr)
        
        if status != 0 {
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Failed to Launch MPV"
                alert.informativeText = "posix_spawn failed with error code \(status)."
                alert.alertStyle = .critical
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
            return false
        }
        
        return true
    }
}
