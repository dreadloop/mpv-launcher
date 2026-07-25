import Foundation
import AppKit

struct MPVProcessManager {
    private static let lastTargetKey = "lastMPVLaunchTarget"

    /// Whether MPV Launcher has a previous target that can be reopened.
    static var canReopenLastLaunch: Bool {
        guard let target = UserDefaults.standard.string(forKey: lastTargetKey) else {
            return false
        }
        return !target.isEmpty
    }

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

    /// Resolves target string, extracting actual web URL if a .webloc file is dropped
    static func resolveTarget(_ target: String) -> String {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("file://"), let fileURL = URL(string: trimmed) {
            return resolveTarget(fileURL.path)
        }
        if trimmed.hasSuffix(".webloc") {
            let fileURL = URL(fileURLWithPath: trimmed)
            if let plist = NSDictionary(contentsOf: fileURL),
               let actualURL = plist["URL"] as? String {
                return actualURL
            }
        }
        return trimmed
    }

    /// Invisibly launches `mpv [target]` in the background with full PATH for yt-dlp support.
    static func launch(target: String, remember: Bool = true) {
        let resolved = resolveTarget(target)
        guard !resolved.isEmpty else { return }

        if remember {
            UserDefaults.standard.set(resolved, forKey: lastTargetKey)
        }

        let mpvPath = findMPVPath()

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        
        var env = ProcessInfo.processInfo.environment
        let currentPath = env["PATH"] ?? ""
        env["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:\(currentPath)"
        process.environment = env

        let escapedTarget = resolved.replacingOccurrences(of: "'", with: "'\\''")
        let command = "export PATH=\"/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:$PATH\"; '\(mpvPath)' '\(escapedTarget)' >/dev/null 2>&1 &"

        process.arguments = ["-c", command]
        try? process.run()
    }

    /// Repeats the most recent MPV launch exactly as it was resolved at the time.
    @discardableResult
    static func reopenLastLaunch() -> Bool {
        guard let target = UserDefaults.standard.string(forKey: lastTargetKey),
              !target.isEmpty else {
            return false
        }

        launch(target: target, remember: false)
        return true
    }
}
