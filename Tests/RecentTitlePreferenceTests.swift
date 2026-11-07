import AppKit
import Foundation
import Testing
@testable import MPVLauncher

@Suite("Recent title preference")
@MainActor
struct RecentTitlePreferenceTests {
    @Test("All three modes survive relaunch without rewriting history")
    func remembersDisplayMode() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.persistence.store(["https://example.com/watch?token=secret"], titleSources: .init(
            mediaTitle: "Pilot", filename: "Show.S01E02.1080p.mkv",
            showName: "Show", season: "1", episode: "2"
        ))
        let historyData = fixture.defaults.data(forKey: MPVLaunchPersistence.recentLaunchesKey)
        let model = fixture.model()
        #expect(model.recentTitleDisplayMode == .smartTitle)
        model.showRecentLaunches()
        let launch = try #require(model.recentLaunches.first)

        for (mode, expected) in [
            (MPVRecentTitle.DisplayMode.filename, "Show.S01E02.1080p.mkv"),
            (.mediaTitle, "Pilot"), (.smartTitle, "Show - S01E02")
        ] {
            model.selectRecentTitleDisplayMode(mode)
            #expect(RecentLaunchPresentation.description(for: launch, mode: model.recentTitleDisplayMode).title == expected)
            #expect(fixture.model().recentTitleDisplayMode == mode)
            #expect(fixture.defaults.data(forKey: MPVLaunchPersistence.recentLaunchesKey) == historyData)
            model.dismissRecentLaunches()
            model.showRecentLaunches()
            #expect(model.recentTitleDisplayMode == mode)
        }
        model.selectRecentTitleDisplayMode(.filename)
        model.clearRecentLaunches()
        #expect(fixture.defaults.data(forKey: MPVLaunchPersistence.recentLaunchesKey) == nil)
        #expect(fixture.model().recentTitleDisplayMode == .filename)
    }

    @Test("Old parsing choices retain their display behavior", arguments: [true, false])
    func migratesOldPreference(_ parsing: Bool) throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.defaults.set(parsing, forKey: LauncherViewModel.legacyTitleParsingPreferenceKey)
        fixture.persistence.store(["test:one"])
        let model = fixture.model()
        #expect(model.recentTitleDisplayMode == (parsing ? .smartTitle : .mediaTitle))
        model.showRecentLaunches()
        model.selectRecentTitleDisplayMode(.filename)
        #expect(fixture.defaults.object(forKey: LauncherViewModel.legacyTitleParsingPreferenceKey) == nil)
        #expect(fixture.model().recentTitleDisplayMode == .filename)
    }

    @Test("Malformed modes default to Short Title; valid modes outrank the old key")
    func handlesPreferenceValues() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.defaults.set(false, forKey: LauncherViewModel.legacyTitleParsingPreferenceKey)
        for value: Any in ["unknown", 7, true] {
            fixture.defaults.set(value, forKey: LauncherViewModel.recentTitleDisplayModeKey)
            #expect(fixture.model().recentTitleDisplayMode == .smartTitle)
        }
        fixture.defaults.set("filename", forKey: LauncherViewModel.recentTitleDisplayModeKey)
        #expect(fixture.model().recentTitleDisplayMode == .filename)
    }

    @Test("Saved raw values keep their modes under the renamed labels")
    func rawValueCompatibility() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        #expect(MPVRecentTitle.DisplayMode.allCases.map(\.rawValue) == ["filename", "mediaTitle", "smartTitle"])
        #expect(MPVRecentTitle.DisplayMode.allCases.map(\.title) == ["Filename", "Full Title", "Short Title"])
        for (raw, mode) in [("mediaTitle", MPVRecentTitle.DisplayMode.mediaTitle), ("smartTitle", .smartTitle)] {
            fixture.defaults.set(raw, forKey: LauncherViewModel.recentTitleDisplayModeKey)
            #expect(fixture.model().recentTitleDisplayMode == mode)
        }
        fixture.persistence.store(["test:one"])
        let model = fixture.model()
        model.showRecentLaunches()
        model.selectRecentTitleDisplayMode(.filename)
        model.selectRecentTitleDisplayMode(.mediaTitle)
        #expect(fixture.defaults.string(forKey: LauncherViewModel.recentTitleDisplayModeKey) == "mediaTitle")
    }

    @Test("Menus reflect selection and cannot change modes outside idle history")
    func menuSelectionAndCycling() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        fixture.persistence.store(["test:one"])
        let model = fixture.model()
        let delegate = AppDelegate(viewModel: model)
        let menu = MPVLauncherApp.makeMainMenu(target: delegate)
        let labelMenu = try #require(menu.items[1].submenu?.items.first { $0.title == "History Labels" }?.submenu)
        let modeItems = Array(labelMenu.items.prefix(3))
        let cycle = try #require(labelMenu.items.last)
        for item in modeItems { #expect(!delegate.validateMenuItem(item)) }
        delegate.selectRecentTitleDisplayMode(modeItems[0])
        delegate.cycleRecentTitleDisplayMode(nil)
        #expect(model.recentTitleDisplayMode == .smartTitle)

        model.showRecentLaunches()
        for (selected, item) in modeItems.enumerated() {
            #expect(delegate.validateMenuItem(item))
            delegate.selectRecentTitleDisplayMode(item)
            for (index, candidate) in modeItems.enumerated() {
                #expect(delegate.validateMenuItem(candidate))
                #expect(candidate.state == (selected == index ? .on : .off))
            }
        }
        for expected in [MPVRecentTitle.DisplayMode.filename, .mediaTitle, .smartTitle] {
            #expect(delegate.validateMenuItem(cycle))
            delegate.cycleRecentTitleDisplayMode(nil)
            #expect(model.recentTitleDisplayMode == expected)
        }
        model.launch("test:pending")
        #expect(!delegate.validateMenuItem(cycle))
        delegate.selectRecentTitleDisplayMode(modeItems[0])
        #expect(model.recentTitleDisplayMode == .smartTitle)
        model.cancelLaunch()
        #expect(!model.canSelectRecentTitleDisplayMode)
    }

    @MainActor
    private struct Fixture {
        let suiteName = "MPVLauncherTests.TitlePreference.\(UUID().uuidString)"
        let defaults: UserDefaults
        var persistence: MPVLaunchPersistence { MPVLaunchPersistence(defaults: defaults) }

        init() throws { defaults = try #require(UserDefaults(suiteName: suiteName)) }

        func model() -> LauncherViewModel {
            let persistence = persistence
            return LauncherViewModel(dependencies: .init(
                validatedTarget: MPVProcessManager.validatedTarget,
                launch: { _, _, _, _, _ in nil },
                recentLaunches: { persistence.recentLaunches },
                removeRecentLaunch: { persistence.remove($0) },
                clearRecentLaunches: { persistence.clear() },
                terminateApplication: {}, activateApplication: {}, preferences: defaults
            ))
        }

        func cleanUp() { defaults.removePersistentDomain(forName: suiteName) }
    }
}
