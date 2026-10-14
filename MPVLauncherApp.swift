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

    static func makeMainMenu(target: AppDelegate) -> NSMenu {
        let mainMenu = NSMenu()
        let applicationMenuItem = NSMenuItem()
        let applicationMenu = NSMenu(title: "mpv Launcher")

        applicationMenu.addItem(
            withTitle: "About mpv Launcher",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        applicationMenu.addItem(.separator())
        addItem(
            "Open mpv Config Folder",
            action: #selector(AppDelegate.openMPVConfigFolder(_:)),
            keyEquivalent: "",
            modifiers: [],
            to: applicationMenu,
            target: target
        )
        applicationMenu.addItem(.separator())
        applicationMenu.addItem(
            withTitle: "Quit mpv Launcher",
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

        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let editMenuItem = NSMenuItem()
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
