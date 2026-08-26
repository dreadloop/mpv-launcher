import AppKit

@main
enum MPVLauncherApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.mainMenu = makeMainMenu(target: delegate)
        application.delegate = delegate
        application.run()
    }

    private static func makeMainMenu(target: AppDelegate) -> NSMenu {
        let mainMenu = NSMenu()
        let applicationMenuItem = NSMenuItem()
        let applicationMenu = NSMenu(title: "MPV Launcher")

        applicationMenu.addItem(
            withTitle: "About MPV Launcher",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        applicationMenu.addItem(.separator())
        addItem(
            "Open MPV Config Folder",
            action: #selector(AppDelegate.openMPVConfigFolder(_:)),
            keyEquivalent: "",
            modifiers: [],
            to: applicationMenu,
            target: target
        )
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(
            withTitle: "Quit MPV Launcher",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )

        applicationMenuItem.submenu = applicationMenu
        mainMenu.addItem(applicationMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        addItem(
            "Open File…",
            action: #selector(AppDelegate.openFile(_:)),
            keyEquivalent: "o",
            modifiers: [.command],
            to: fileMenu,
            target: target
        )
        addItem(
            "Open URL…",
            action: #selector(AppDelegate.openURL(_:)),
            keyEquivalent: "o",
            modifiers: [.command, .shift],
            to: fileMenu,
            target: target
        )
        addItem(
            "Open URL from Clipboard",
            action: #selector(AppDelegate.openURLFromClipboard(_:)),
            keyEquivalent: "u",
            modifiers: [.command],
            to: fileMenu,
            target: target
        )
        fileMenu.addItem(.separator())
        addItem(
            "Reopen Last",
            action: #selector(AppDelegate.reopenLast(_:)),
            keyEquivalent: "r",
            modifiers: [.command],
            to: fileMenu,
            target: target
        )
        addItem(
            "Recently Opened",
            action: #selector(AppDelegate.showRecentLaunches(_:)),
            keyEquivalent: "r",
            modifiers: [.command, .shift],
            to: fileMenu,
            target: target
        )

        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)
        return mainMenu
    }

    private static func addItem(
        _ title: String,
        action: Selector,
        keyEquivalent: String,
        modifiers: NSEvent.ModifierFlags,
        to menu: NSMenu,
        target: AnyObject
    ) {
        let item = NSMenuItem(
            title: title,
            action: action,
            keyEquivalent: keyEquivalent
        )
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        menu.addItem(item)
    }
}
