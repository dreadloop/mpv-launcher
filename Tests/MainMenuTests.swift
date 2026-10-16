import AppKit
import Testing
@testable import MPVLauncher

@Suite("Main menu structure")
@MainActor
struct MainMenuTests {
    private struct ExpectedItem {
        let title: String
        let action: String?
        let keyEquivalent: String
        let modifiers: NSEvent.ModifierFlags
    }

    @Test("Top-level menus appear in App, File, Edit, Window order")
    func topLevelMenuOrder() {
        let delegate = makeDelegate()
        let menu = MPVLauncherApp.makeMainMenu(target: delegate)
        let titles = menu.items.compactMap { $0.submenu?.title }
        #expect(titles == ["mpv Launcher", "File", "Edit", "Window"])
        #expect(menu.item(withTitle: "Window")?.submenu?.title == "Window")
    }

    @Test("App menu names the launcher and preserves standard About, Hide, and Quit actions")
    func applicationMenuActions() throws {
        let delegate = makeDelegate()
        let menu = MPVLauncherApp.makeMainMenu(target: delegate)
        let applicationMenu = try #require(menu.items.first?.submenu)
        let items = applicationMenu.items.filter { !$0.isSeparatorItem }
        #expect(items.map(\.title) == [
            "About mpv Launcher", "Open mpv’s config folder",
            "Hide mpv Launcher", "Hide Others", "Show All", "Quit mpv Launcher"
        ])
        #expect(items.first?.action == #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        let expectations: [(String, Selector, String, NSEvent.ModifierFlags)] = [
            ("Hide mpv Launcher", #selector(NSApplication.hide(_:)), "h", [.command]),
            ("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            ("Show All", #selector(NSApplication.unhideAllApplications(_:)), "", []),
            ("Quit mpv Launcher", #selector(NSApplication.terminate(_:)), "q", [.command])
        ]
        for (title, action, keyEquivalent, modifiers) in expectations {
            let item = try #require(items.first { $0.title == title })
            #expect(item.action == action)
            #expect(item.keyEquivalent == keyEquivalent)
            #expect(item.keyEquivalentModifierMask == modifiers)
        }
    }

    @Test("File menu keeps its launcher actions")
    func fileMenuActions() throws {
        let delegate = makeDelegate()
        let menu = MPVLauncherApp.makeMainMenu(target: delegate)
        let fileMenu = try #require(menu.items.dropFirst().first?.submenu)

        let items = fileMenu.items.filter { !$0.isSeparatorItem }
        #expect(items.map(\.title) == [
            "Open File…",
            "Open URL…",
            "Open URL from Clipboard",
            "Recently Opened",
            "Reopen Most Recent",
            "History Labels",
            "Close Window"
        ])
        #expect(items.filter { $0.submenu == nil }.dropLast().allSatisfy { $0.target != nil })
        let close = try #require(items.last)
        #expect(close.action == #selector(NSWindow.performClose(_:)))
        #expect(close.target == nil)
        #expect(close.keyEquivalent == "w")
        #expect(close.keyEquivalentModifierMask == [.command])
        let recentlyOpened = try #require(items.first { $0.title == "Recently Opened" })
        #expect(recentlyOpened.keyEquivalent == "r")
        #expect(
            recentlyOpened.keyEquivalentModifierMask
                == [.command, .shift]
        )
        let reopenMostRecent = try #require(items.first { $0.title == "Reopen Most Recent" })
        #expect(reopenMostRecent.keyEquivalent == "r")
        #expect(reopenMostRecent.keyEquivalentModifierMask == [.command])
        let labelMenu = try #require(items.first { $0.title == "History Labels" }?.submenu)
        #expect(labelMenu.items.filter { !$0.isSeparatorItem }.map(\.title)
            == ["Filename", "Media Title", "Smart Title", "Next Mode"])
        for (item, mode) in zip(labelMenu.items.prefix(3), MPVRecentTitle.DisplayMode.allCases) {
            #expect(item.action == #selector(AppDelegate.selectRecentTitleDisplayMode(_:)))
            #expect(item.representedObject as? String == mode.rawValue)
        }
        let nextMode = try #require(labelMenu.items.last)
        #expect(nextMode.action == #selector(AppDelegate.cycleRecentTitleDisplayMode(_:)))
        #expect(nextMode.keyEquivalent == "t")
        #expect(nextMode.keyEquivalentModifierMask == [.command, .shift])
    }

    @Test("Edit menu exposes standard nil-target text actions")
    func editMenuTextActions() throws {
        let delegate = makeDelegate()
        let menu = MPVLauncherApp.makeMainMenu(target: delegate)
        let editMenu = try #require(menu.item(withTitle: "Edit")?.submenu)

        let expectations = [
            ExpectedItem(
                title: "Undo",
                action: "undo:",
                keyEquivalent: "z",
                modifiers: [.command]
            ),
            ExpectedItem(
                title: "Redo",
                action: "redo:",
                keyEquivalent: "z",
                modifiers: [.command, .shift]
            ),
            ExpectedItem(
                title: "Cut",
                action: "cut:",
                keyEquivalent: "x",
                modifiers: [.command]
            ),
            ExpectedItem(
                title: "Copy",
                action: "copy:",
                keyEquivalent: "c",
                modifiers: [.command]
            ),
            ExpectedItem(
                title: "Paste",
                action: "paste:",
                keyEquivalent: "v",
                modifiers: [.command]
            ),
            ExpectedItem(
                title: "Delete",
                action: "delete:",
                keyEquivalent: "",
                modifiers: []
            ),
            ExpectedItem(
                title: "Select All",
                action: "selectAll:",
                keyEquivalent: "a",
                modifiers: [.command]
            )
        ]

        let items = editMenu.items.filter { !$0.isSeparatorItem }
        #expect(editMenu.items.count == expectations.count + 1)
        #expect(editMenu.items[2].isSeparatorItem)
        #expect(items.count == expectations.count)
        for (item, expected) in zip(items, expectations) {
            #expect(item.title == expected.title)
            #expect(item.action.map(NSStringFromSelector) == expected.action)
            #expect(item.keyEquivalent == expected.keyEquivalent)
            #expect(item.keyEquivalentModifierMask == expected.modifiers)
            #expect(item.target == nil)
        }
    }

    @Test("Window menu exposes standard nil-target window actions")
    func windowMenuActions() throws {
        let delegate = makeDelegate()
        let menu = MPVLauncherApp.makeMainMenu(target: delegate)
        let windowMenu = try #require(menu.item(withTitle: "Window")?.submenu)
        let items = windowMenu.items.filter { !$0.isSeparatorItem }
        #expect(items.map(\.title) == ["Minimize", "Bring All to Front"])
        #expect(items.allSatisfy { $0.target == nil })
        #expect(items[0].action == #selector(NSWindow.performMiniaturize(_:)))
        #expect(items[0].keyEquivalent == "m")
        #expect(items[0].keyEquivalentModifierMask == [.command])
        #expect(items[1].action == #selector(NSApplication.arrangeInFront(_:)))
    }

    private func makeDelegate() -> AppDelegate {
        AppDelegate(viewModel: LauncherViewModel(dependencies: .init(
            validatedTarget: MPVProcessManager.validatedTarget,
            launch: { _, _, _, _, _ in nil },
            recentLaunches: { [] }, removeRecentLaunch: { _ in },
            clearRecentLaunches: {}, terminateApplication: {}, activateApplication: {}
        )))
    }

}
