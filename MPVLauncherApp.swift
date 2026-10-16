import AppKit

@main
enum MPVLauncherApp {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        let mainMenu = makeMainMenu(target: delegate)
        application.mainMenu = mainMenu
        // AppKit appends the window list and tiling commands to this menu.
        application.windowsMenu = mainMenu.item(withTitle: "Window")?.submenu
        application.delegate = delegate
        application.run()
    }

    static func makeMainMenu(target: AppDelegate) -> NSMenu {
        let mainMenu = NSMenu()
        let applicationMenuItem = NSMenuItem(title: "mpv Launcher", action: nil, keyEquivalent: "")
        let applicationMenu = NSMenu(title: "mpv Launcher")

        applicationMenu.addItem(
            withTitle: "About mpv Launcher",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        applicationMenu.addItem(.separator())
        addItem(
            "Open mpv’s config folder",
            action: #selector(AppDelegate.openMPVConfigFolder(_:)),
            keyEquivalent: "",
            modifiers: [],
            to: applicationMenu,
            target: target
        )
        applicationMenu.addItem(.separator())
        addItem(
            "Hide mpv Launcher",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h",
            modifiers: [.command],
            to: applicationMenu,
            target: nil
        )
        addItem(
            "Hide Others",
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h",
            modifiers: [.command, .option],
            to: applicationMenu,
            target: nil
        )
        addItem(
            "Show All",
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: "",
            modifiers: [],
            to: applicationMenu,
            target: nil
        )
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(
            withTitle: "Quit mpv Launcher",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )

        applicationMenuItem.submenu = applicationMenu
        mainMenu.addItem(applicationMenuItem)

        let fileMenuItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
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
            "Recently Opened",
            action: #selector(AppDelegate.showRecentLaunches(_:)),
            keyEquivalent: "r",
            modifiers: [.command, .shift],
            to: fileMenu,
            target: target
        )
        addItem(
            "Reopen Most Recent",
            action: #selector(AppDelegate.reopenMostRecentLaunch(_:)),
            keyEquivalent: "r",
            modifiers: [.command],
            to: fileMenu,
            target: target
        )
        let historyLabelsItem = NSMenuItem(title: "History Labels", action: nil, keyEquivalent: "")
        let historyLabelsMenu = NSMenu(title: "History Labels")
        for mode in MPVRecentTitle.DisplayMode.allCases {
            let item = NSMenuItem(
                title: mode.title,
                action: #selector(AppDelegate.selectRecentTitleDisplayMode(_:)),
                keyEquivalent: ""
            )
            item.target = target
            item.representedObject = mode.rawValue
            historyLabelsMenu.addItem(item)
        }
        historyLabelsMenu.addItem(.separator())
        addItem(
            "Next Mode",
            action: #selector(AppDelegate.cycleRecentTitleDisplayMode(_:)),
            keyEquivalent: "t",
            modifiers: [.command, .shift],
            to: historyLabelsMenu,
            target: target
        )
        historyLabelsItem.submenu = historyLabelsMenu
        fileMenu.addItem(historyLabelsItem)
        fileMenu.addItem(.separator())
        addItem(
            "Close Window",
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w",
            modifiers: [.command],
            to: fileMenu,
            target: nil
        )

        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
        let editMenu = NSMenu(title: "Edit")
        addItem(
            "Undo",
            action: Selector(("undo:")),
            keyEquivalent: "z",
            modifiers: [.command],
            to: editMenu,
            target: nil
        )
        addItem(
            "Redo",
            action: Selector(("redo:")),
            keyEquivalent: "z",
            modifiers: [.command, .shift],
            to: editMenu,
            target: nil
        )
        editMenu.addItem(.separator())
        addItem(
            "Cut",
            action: #selector(NSText.cut(_:)),
            keyEquivalent: "x",
            modifiers: [.command],
            to: editMenu,
            target: nil
        )
        addItem(
            "Copy",
            action: #selector(NSText.copy(_:)),
            keyEquivalent: "c",
            modifiers: [.command],
            to: editMenu,
            target: nil
        )
        addItem(
            "Paste",
            action: #selector(NSText.paste(_:)),
            keyEquivalent: "v",
            modifiers: [.command],
            to: editMenu,
            target: nil
        )
        addItem(
            "Delete",
            action: #selector(NSText.delete(_:)),
            keyEquivalent: "",
            modifiers: [],
            to: editMenu,
            target: nil
        )
        addItem(
            "Select All",
            action: #selector(NSText.selectAll(_:)),
            keyEquivalent: "a",
            modifiers: [.command],
            to: editMenu,
            target: nil
        )

        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
        let windowMenu = NSMenu(title: "Window")
        addItem(
            "Minimize",
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m",
            modifiers: [.command],
            to: windowMenu,
            target: nil
        )
        windowMenu.addItem(.separator())
        addItem(
            "Bring All to Front",
            action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: "",
            modifiers: [],
            to: windowMenu,
            target: nil
        )
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)
        return mainMenu
    }

    private static func addItem(
        _ title: String,
        action: Selector,
        keyEquivalent: String,
        modifiers: NSEvent.ModifierFlags,
        to menu: NSMenu,
        target: AnyObject?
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
