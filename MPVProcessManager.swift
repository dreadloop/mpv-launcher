import Foundation
import AppKit

struct MPVProcessManager {
    /// Discovers the location of the `mpv` binary.
    static func findMPVPath() -> String {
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
        return "mpv"
    }

    /// Invisibly launches `mpv [target]` in the background, exactly like typing `mpv "target" &` in terminal.
    static func launch(target: String) {
        let mpvPath = findMPVPath()
        let escapedTarget = target.replacingOccurrences(of: "'", with: "'\\''")
        let command = "'\(mpvPath)' '\(escapedTarget)' >/dev/null 2>&1 &"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        try? process.run()
    }
}
