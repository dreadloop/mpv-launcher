// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MPVLauncher",
    platforms: [.macOS(.v12)],
    targets: [
        .executableTarget(
            name: "MPVLauncher",
            path: ".",
            exclude: [
                "AppIcon.icns",
                "AGENTS.md",
                "Info.plist",
                "MPV Launcher.app",
                "README.md",
                "Tests",
                "build.sh",
                "docs",
                "icon.jpg",
                "icon.png"
            ],
            sources: [
                "MPVProcessManager.swift",
                "AppDelegate.swift",
                "ContentView.swift",
                "MPVLauncherApp.swift"
            ]
        ),
        .testTarget(
            name: "MPVLauncherTests",
            dependencies: ["MPVLauncher"],
            path: "Tests"
        )
    ]
)
