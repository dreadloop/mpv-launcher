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

    @Test("Top-level menus appear in App, File, Edit order")
    func topLevelMenuOrder() {
        let delegate = makeDelegate()
        let menu = MPVLauncherApp.makeMainMenu(target: delegate)
        let titles = menu.items.compactMap { $0.submenu?.title }
        #expect(titles == ["mpv Launcher", "File", "Edit"])
    }

    @Test("App menu names the launcher and preserves standard About and Quit actions")
    func applicationMenuActions() throws {
        let delegate = makeDelegate()
        let menu = MPVLauncherApp.makeMainMenu(target: delegate)
        let applicationMenu = try #require(menu.items.first?.submenu)
        let items = applicationMenu.items.filter { !$0.isSeparatorItem }
        #expect(items.map(\.title) == [
            "About mpv Launcher", "Open mpv Config Folder", "Quit mpv Launcher"
        ])
        #expect(items.first?.action == #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        let quit = try #require(items.last)
        #expect(quit.action == #selector(NSApplication.terminate(_:)))
        #expect(quit.keyEquivalent == "q")
        #expect(quit.keyEquivalentModifierMask == [.command])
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
            "History Labels"
        ])
        #expect(items.filter { $0.submenu == nil }.allSatisfy { $0.target != nil })
        let recentlyOpened = try #require(items.first { $0.title == "Recently Opened" })
        #expect(recentlyOpened.keyEquivalent == "r")
        #expect(
            recentlyOpened.keyEquivalentModifierMask
                == [.command, .shift]
        )
        let reopenMostRecent = try #require(items.first { $0.title == "Reopen Most Recent" })
        #expect(reopenMostRecent.keyEquivalent == "r")
        #expect(reopenMostRecent.keyEquivalentModifierMask == [.command])
        let labelMenu = try #require(items.last?.submenu)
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
        let editMenu = try #require(menu.items.last?.submenu)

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

    private func makeDelegate() -> AppDelegate {
        AppDelegate(viewModel: LauncherViewModel(dependencies: .init(
            validatedTarget: MPVProcessManager.validatedTarget,
            launch: { _, _, _, _, _ in nil },
            recentLaunches: { [] }, removeRecentLaunch: { _ in },
            clearRecentLaunches: {}, terminateApplication: {}, activateApplication: {}
        )))
    }

}
