// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MPVLauncher",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MPVLauncher",
            path: ".",
            exclude: [
                "AppIcon.icns",
                "AppIcon.icon",
                "Assets.car",
                "AGENTS.md",
                "CHANGELOG.md",
                "CLAUDE.md",
                "CONTRIBUTING.md",
                "Info.plist",
                "LICENSE",
                "mpv Launcher.app",
                "README.md",
                "SECURITY.md",
                "Tests",
                "build.sh",
                "package-release.sh",
                "dist",
                ".local-backups",
                "scripts",
                "docs",
                "icon.png"
            ],
            sources: [
                "MPVProcessManager.swift",
                "MPVLaunchSession.swift",
                "MPVControlChannel.swift",
                "MPVChildIdentity.swift",
                "BlockingWork.swift",
                "MPVIPCMessages.swift",
                "MPVLaunchPersistence.swift",
                "MPVChildProcess.swift",
                "MPVRecentDocuments.swift",
                "MPVRecentPresentation.swift",
                "MPVReleaseName.swift",
                "MPVRecentTitle.swift",
                "MPVPlayerBundle.swift",
                "MPVStartupOutputCapture.swift",
                "AppDelegate.swift",
                "ContentView.swift",
                "LauncherViewModel.swift",
                "RecentLaunchViews.swift",
                "MPVLauncherApp.swift"
            ]
        ),
        .executableTarget(
            name: "FakeMPV",
            path: "Tests/FakeMPV"
        ),
        .testTarget(
            name: "MPVLauncherTests",
            dependencies: ["MPVLauncher", "FakeMPV"],
            path: "Tests",
            exclude: ["FakeMPV", "package-release-tests.sh", "build-script-tests.sh"]
        )
    ]
)
