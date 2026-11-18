import Foundation
import Testing
@testable import MPVLauncher

@Suite("Recent target actions")
struct RecentTargetActionTests {
    @Test("URLs retain their exact stored text", arguments: [
        "https://user:password@example.com/a%2Fb?token=secret#chapter",
        "mpv://https://example.com/watch?token=secret",
        "custom:private-payload?token=secret",
        "rtsp://example.com/video",
        "  https://example.com/watch?token=secret#chapter\n"
    ])
    func exactURLs(_ target: String) {
        #expect(RecentTargetAction.classify(target) == .copyURL(target))
    }

    @Test("Local targets support absolute paths and decoded file URLs", arguments: [
        ("/tmp/Private Folder/映画.mkv", "/tmp/Private Folder/映画.mkv"),
        ("file:///tmp/Private%20Folder/%E6%98%A0%E7%94%BB.mkv", "/tmp/Private Folder/映画.mkv"),
        ("FILE:///tmp/movie.mkv", "/tmp/movie.mkv"),
        ("file://localhost/tmp/movie.mkv", "/tmp/movie.mkv"),
        ("FiLe://LOCALHOST/tmp/movie.mkv", "/tmp/movie.mkv"),
        ("/missing/movie.mkv", "/missing/movie.mkv"),
        ("/tmp/shortcut.webloc", "/tmp/shortcut.webloc"),
        ("/tmp/Folder.webloc", "/tmp/Folder.webloc")
    ])
    func localTargets(_ input: String, _ expectedPath: String) throws {
        let action = RecentTargetAction.classify(input)
        guard case .reveal(let url) = try #require(action) else {
            Issue.record("Expected a local target"); return
        }
        #expect(url.path == expectedPath)
    }

    @Test("Invalid targets have no copy or reveal action", arguments: [
        "", " \n ", "/tmp/null\0.mkv", "file:///tmp/null%00.mkv", "file://",
        "file://remote-host/tmp/movie.mkv", "file://user@localhost/tmp/movie.mkv",
        "file://localhost:123/tmp/movie.mkv", "file://user:password@localhost/tmp/movie.mkv",
        "https://", "http:///movie", "https://[broken", "://bad",
        "~/Movies/movie.mkv", "./movie.mkv", "../movie.mkv", "movie.mkv",
        "My Movie.mkv", "movie[final].mkv", "1:movie.mkv", "file:movie.mkv"
    ])
    func invalidTargets(_ target: String) {
        #expect(RecentTargetAction.classify(target) == nil)
    }

    @Test("Network URL shape rules match launch validation", arguments: [
        "http", "https", "ftp", "ftps", "rtmp", "rtsp"
    ])
    func networkRuleParity(_ scheme: String) {
        for target in ["\(scheme)://example.com/media", "\(scheme)://"] {
            let accepted: Bool
            switch MPVProcessManager.validatedTarget(target) {
            case .success: accepted = true
            case .failure: accepted = false
            }
            #expect((RecentTargetAction.classify(target) != nil) == accepted)
        }
    }

    @Test("Classification preserves symlink paths")
    func symlinkPath() throws {
        let directory = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(directory) }
        let link = directory.appendingPathComponent("link", isDirectory: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory)
        guard case .reveal(let url) = RecentTargetAction.classify(link.path) else {
            Issue.record("Expected a local target"); return
        }
        #expect(url.path == link.path)
    }

    @Test("Batch menus preserve positions, distinguish labels, and redact URLs")
    func batchMenu() {
        let url = "https://user:password@example.com/movie?token=secret#chapter"
        let launch = MPVLaunchPersistence.RecentLaunch(targets: [
            "/tmp/one/movie.mkv", url, "/tmp/two/movie.mkv", url, ""
        ])
        let items = RecentTargetAction.menuItems(for: launch)
        #expect(items.map(\.id) == [0, 1, 2, 3])
        #expect(items.map(\.label) == [
            "1. movie.mkv", "2. example.com/movie", "3. movie.mkv", "4. example.com/movie"
        ])
        #expect(items[1].action == .copyURL(url))
        #expect(items[3].action == .copyURL(url))
        #expect(!items.map(\.label).joined().contains("secret"))
    }

    @Test("Absolute local labels use the final component", arguments: [
        "file:///tmp/Private%20Folder/movie.mkv", "/tmp/Private Folder/movie.mkv"
    ])
    func localLabel(_ target: String) {
        #expect(RecentLaunchPresentation.targetLabel(target) == "movie.mkv")
    }

    @Test("Scheme-less stored targets keep generic labels and have no target action", arguments: [
        "watch?token=secret", "watch#secret", "private/token=secret", "movie.mkv", "My Movie.mkv"
    ])
    func schemeLessLabels(_ target: String) {
        #expect(RecentLaunchPresentation.targetLabel(target) == "Recently opened item")
        let launch = MPVLaunchPersistence.RecentLaunch(targets: [target])
        #expect(RecentTargetAction.menuItems(for: launch).isEmpty)
        let description = RecentLaunchPresentation.description(for: .init(targets: [target]))
        #expect(!description.title.contains("secret"))
    }

    @Test("The live reveal check recognizes dangling symlinks")
    @MainActor
    func danglingSymlink() async throws {
        let root = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(root) }
        let link = root.appendingPathComponent("broken", isDirectory: false)
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: root.appendingPathComponent("missing", isDirectory: false)
        )
        #expect(!FileManager.default.fileExists(atPath: link.path))
        #expect(await LauncherViewModel.Dependencies.live.localItemExists(link))
    }
}

@Suite("Recent target action view model")
@MainActor
struct RecentTargetActionViewModelTests {
    @Test("Copy uses the chosen batch member without launching or changing history")
    func copiesChosenURL() async {
        let url = "mpv://https://user:password@example.com/a%2Fb?token=secret#chapter"
        let fixture = Fixture(targets: ["/tmp/movie.mkv", url, "custom:payload"])
        let model = fixture.makeModel()
        model.showRecentLaunches()
        let history = model.recentLaunches
        await model.performRecentTargetAction(for: fixture.launch, at: 1)
        await model.performRecentTargetAction(for: fixture.launch, at: 2)
        #expect(fixture.clipboardWrites == [url, "custom:payload"])
        #expect(fixture.existenceChecks.isEmpty && fixture.reveals.isEmpty)
        #expect(fixture.launchCount == 0 && fixture.mutationCount == 0 && fixture.terminationCount == 0)
        #expect(model.recentLaunches == history && model.isShowingRecentLaunchesPage)
        #expect(model.recentActionError == nil)
    }

    @Test("Clipboard failure leaves the history page open")
    func clipboardFailure() async {
        let fixture = Fixture(targets: ["https://example.com/watch"])
        fixture.clipboardSucceeds = false
        let model = fixture.makeModel()
        model.showRecentLaunches()
        await model.performRecentTargetAction(for: fixture.launch, at: 0)
        #expect(model.recentActionError?.title == "Couldn’t copy URL")
        #expect(model.isShowingRecentLaunchesPage && model.recentLaunches == [fixture.launch])
        #expect(fixture.launchCount == 0 && fixture.mutationCount == 0)
        model.recentActionError = nil
        #expect(model.recentActionError == nil)
    }

    @Test("Launcher rows offer the same actions without opening the history page")
    func launcherRowActions() async {
        let fixture = Fixture(targets: ["https://example.com/watch", "/tmp/movie.mkv"])
        let model = fixture.makeModel()
        #expect(!model.isShowingRecentLaunchesPage)
        await model.performRecentTargetAction(for: fixture.launch, at: 0)
        await model.performRecentTargetAction(for: fixture.launch, at: 1)
        #expect(fixture.clipboardWrites == ["https://example.com/watch"])
        #expect(fixture.reveals == [URL(fileURLWithPath: "/tmp/movie.mkv", isDirectory: false)])
        #expect(!model.isShowingRecentLaunchesPage && model.recentActionError == nil)
        #expect(fixture.launchCount == 0 && fixture.mutationCount == 0)
    }

    @Test("Clearing history waits for confirmation, which blocks row actions")
    func confirmsClearing() async {
        let fixture = Fixture(targets: ["https://example.com/watch"])
        let model = fixture.makeModel()
        model.confirmClearRecentLaunches()
        #expect(model.isShowingClearRecentConfirmation && fixture.mutationCount == 0)
        #expect(!model.isShowingRecentLaunchesPage)
        await model.performRecentTargetAction(for: fixture.launch, at: 0)
        #expect(fixture.clipboardWrites.isEmpty)

        model.showURLInput()
        #expect(!model.isShowingClearRecentConfirmation && fixture.mutationCount == 0)
        model.isShowingURLSheet = false

        model.confirmClearRecentLaunches()
        model.clearRecentLaunches()
        #expect(!model.isShowingClearRecentConfirmation)
        #expect(fixture.mutationCount == 1 && model.recentLaunches.isEmpty)
        model.confirmClearRecentLaunches()
        #expect(!model.isShowingClearRecentConfirmation)
    }

    @Test("A launch dismisses the clear confirmation, and only the launcher offers it")
    func launchEndsClearConfirmation() async {
        let fixture = Fixture(targets: ["https://example.com/watch"])
        let model = fixture.makeModel()
        model.confirmClearRecentLaunches()

        model.launch(["/tmp/MPVLauncherTests-missing-\(UUID().uuidString)"])
        #expect(!model.isShowingClearRecentConfirmation)
        #expect(await TestSupport.waitUntil {
            if case .failure = model.launchState { return true }
            return false
        })

        model.confirmClearRecentLaunches()
        #expect(!model.isShowingClearRecentConfirmation && fixture.mutationCount == 0)
    }

    enum ErrorReplacement: CaseIterable {
        case navigation, picker, urlSheet, config, shutdown
    }

    @Test("Other entry points clear a displayed recent-action error", arguments: ErrorReplacement.allCases)
    func clearsRecentError(_ replacement: ErrorReplacement) async {
        let fixture = Fixture(targets: ["https://example.com/watch"])
        fixture.clipboardSucceeds = false
        let model = fixture.makeModel()
        model.showRecentLaunches()
        await model.performRecentTargetAction(for: fixture.launch, at: 0)
        #expect(model.recentActionError != nil)
        switch replacement {
        case .navigation: model.dismissRecentLaunches()
        case .picker: model.openFilePicker()
        case .urlSheet: model.showURLInput()
        case .config: model.openMPVConfigDirectory()
        case .shutdown: model.prepareForApplicationTermination()
        }
        #expect(model.recentActionError == nil)
    }

    @Test("Other alerts prevent recent target actions")
    func preventsAlertCollision() async {
        let fixture = Fixture(targets: ["https://example.com/watch"])
        let model = fixture.makeModel()
        model.showRecentLaunches()
        model.isShowingConfigCreationAlert = true
        await model.performRecentTargetAction(for: fixture.launch, at: 0)
        model.isShowingConfigCreationAlert = false
        model.isShowingConfigDirectoryError = true
        await model.performRecentTargetAction(for: fixture.launch, at: 0)
        model.isShowingConfigDirectoryError = false
        model.isShowingPartialValidationAlert = true
        await model.performRecentTargetAction(for: fixture.launch, at: 0)
        #expect(fixture.clipboardWrites.isEmpty && fixture.existenceChecks.isEmpty)
    }

    @Test("Reveal selects files and folders without changing history", arguments: [
        "/tmp/movie.mkv", "/tmp/Movies", "file:///tmp/Private%20Folder/movie.mkv"
    ])
    func revealsLocalItem(_ target: String) async {
        let fixture = Fixture(targets: ["https://example.com/watch", target])
        let model = fixture.makeModel()
        model.showRecentLaunches()
        #expect(fixture.existenceChecks.isEmpty)
        await model.performRecentTargetAction(for: fixture.launch, at: 1)
        #expect(fixture.existenceChecks.count == 1)
        #expect(fixture.reveals == fixture.existenceChecks)
        #expect(fixture.clipboardWrites.isEmpty && fixture.launchCount == 0 && fixture.mutationCount == 0)
        #expect(model.recentActionError == nil && model.isShowingRecentLaunchesPage)
        #expect(model.recentLaunches == [fixture.launch])
    }

    @Test("Missing items report an error and retain their history")
    func missingItem() async {
        let fixture = Fixture(targets: ["/missing/movie.mkv"])
        fixture.exists = { _ in false }
        let model = fixture.makeModel()
        model.showRecentLaunches()
        await model.performRecentTargetAction(for: fixture.launch, at: 0)
        #expect(model.recentActionError?.title == "Couldn’t reveal item")
        #expect(fixture.reveals.isEmpty && fixture.mutationCount == 0 && fixture.launchCount == 0)
        #expect(model.recentLaunches == [fixture.launch] && model.isShowingRecentLaunchesPage)
    }

    enum SupersedingAction: CaseIterable {
        case navigation, urlSheet, picker, newInput, removal, clearing, shutdown, copy, config, cancellation
    }

    @Test("Delayed reveal results cannot affect superseding work",
          arguments: SupersedingAction.allCases, [true, false])
    func staleReveal(_ action: SupersedingAction, _ exists: Bool) async {
        let fixture = Fixture(targets: ["/tmp/movie.mkv", "https://example.com/watch"])
        var continuation: CheckedContinuation<Bool, Never>?
        fixture.exists = { _ in await withCheckedContinuation { continuation = $0 } }
        let model = fixture.makeModel()
        model.showRecentLaunches()
        let task = Task { await model.performRecentTargetAction(for: fixture.launch, at: 0) }
        #expect(await TestSupport.waitUntil { continuation != nil })
        switch action {
        case .navigation:
            model.dismissRecentLaunches()
            model.showRecentLaunches()
        case .urlSheet:
            model.showURLInput()
            model.isShowingURLSheet = false
        case .picker:
            model.openFilePicker()
        case .newInput:
            model.launch("test:new")
            model.cancelLaunch()
        case .removal:
            model.removeRecentLaunch(fixture.launch)
            fixture.history = [fixture.launch]
            model.showRecentLaunches()
        case .clearing:
            model.clearRecentLaunches()
            fixture.history = [fixture.launch]
            model.showRecentLaunches()
        case .shutdown:
            model.prepareForApplicationTermination()
        case .copy:
            await model.performRecentTargetAction(for: fixture.launch, at: 1)
        case .config:
            model.openMPVConfigDirectory()
            model.isShowingConfigCreationAlert = false
        case .cancellation:
            task.cancel()
        }
        continuation?.resume(returning: exists)
        await task.value
        #expect(fixture.reveals.isEmpty)
        #expect(model.recentActionError == nil)
    }

    @Test("Unresolved stored paths do not invoke the filesystem or clipboard", arguments: [
        "My Movie.mkv", "./movie.mkv", "../movie.mkv", "~/Movies/movie.mkv",
        "file://remote-host/tmp/movie.mkv", "file://user@localhost/tmp/movie.mkv"
    ])
    func unresolvedStoredPath(_ target: String) async {
        let fixture = Fixture(targets: [target])
        let model = fixture.makeModel()
        model.showRecentLaunches()
        await model.performRecentTargetAction(for: fixture.launch, at: 0)
        #expect(fixture.existenceChecks.isEmpty && fixture.reveals.isEmpty && fixture.clipboardWrites.isEmpty)
        #expect(model.recentActionError == nil && fixture.launchCount == 0 && fixture.mutationCount == 0)
        #expect(model.recentLaunches == [fixture.launch])
    }

    @Test("Invalid, removed, and out-of-range targets do nothing")
    func unavailableActions() async {
        let fixture = Fixture(targets: ["", "https://", "file:///tmp/%00"])
        let model = fixture.makeModel()
        model.showRecentLaunches()
        for index in [-1, 0, 1, 2, 3] {
            await model.performRecentTargetAction(for: fixture.launch, at: index)
        }
        model.removeRecentLaunch(fixture.launch)
        await model.performRecentTargetAction(for: fixture.launch, at: 0)
        #expect(fixture.clipboardWrites.isEmpty && fixture.existenceChecks.isEmpty && fixture.reveals.isEmpty)
        #expect(model.recentActionError == nil && fixture.launchCount == 0)
    }

    @MainActor
    private final class Fixture {
        let launch: MPVLaunchPersistence.RecentLaunch
        var history: [MPVLaunchPersistence.RecentLaunch]
        var clipboardSucceeds = true
        var clipboardWrites: [String] = []
        var existenceChecks: [URL] = []
        var reveals: [URL] = []
        var exists: @MainActor (URL) async -> Bool = { _ in true }
        var launchCount = 0
        var mutationCount = 0
        var terminationCount = 0

        init(targets: [String]) {
            launch = .init(targets: targets)
            history = [launch]
        }

        func makeModel() -> LauncherViewModel {
            LauncherViewModel(dependencies: .init(
                validatedTarget: MPVProcessManager.validatedTarget,
                launch: { _, _, _, _, _ in self.launchCount += 1; return nil },
                recentLaunches: { self.history },
                removeRecentLaunch: { launch in
                    self.mutationCount += 1
                    self.history.removeAll { $0.targets == launch.targets }
                },
                clearRecentLaunches: { self.mutationCount += 1; self.history = [] },
                terminateApplication: { self.terminationCount += 1 },
                activateApplication: {},
                clipboardText: { nil },
                writeClipboard: { text in
                    self.clipboardWrites.append(text)
                    return self.clipboardSucceeds
                },
                localItemExists: { url in
                    self.existenceChecks.append(url)
                    return await self.exists(url)
                },
                revealInFinder: { self.reveals.append($0) },
                configDirectory: URL(fileURLWithPath: "/tmp/MPVLauncherTests-missing-config-\(UUID().uuidString)", isDirectory: true),
                chooseFiles: { nil }
            ))
        }
    }
}

@Suite("Recent local item probe")
@MainActor
struct RecentLocalItemProbeTests {
    @Test("Timeouts return without accumulating checks or accepting late results")
    func boundedTimeout() async throws {
        let fixture = SuspendedCheck()
        let probe = RecentLocalItemProbe(timeoutNanoseconds: 20_000_000, check: { await fixture.check($0) })
        let url = URL(fileURLWithPath: "/tmp/synthetic", isDirectory: false)
        let request = Task { await probe.itemExists(url) }
        #expect(await TestSupport.waitUntil { fixture.continuation != nil })
        #expect(await request.value == false)
        for _ in 0..<5 { #expect(await probe.itemExists(url) == false) }
        #expect(fixture.checkCount == 1)
        fixture.continuation?.resume(returning: true)
        fixture.continuation = nil

        fixture.suspend = false
        #expect(await waitForAvailableProbe(probe, url: url))
        #expect(fixture.checkCount == 2)
    }

    @Test("Canceling the caller resumes it while retaining the outstanding check's slot")
    func cancellation() async {
        let fixture = SuspendedCheck()
        let probe = RecentLocalItemProbe(check: { await fixture.check($0) })
        let url = URL(fileURLWithPath: "/tmp/synthetic", isDirectory: false)
        let request = Task { await probe.itemExists(url) }
        #expect(await TestSupport.waitUntil { fixture.continuation != nil })
        request.cancel()
        #expect(await request.value == false)
        #expect(await probe.itemExists(url) == false)
        #expect(fixture.checkCount == 1)
        fixture.continuation?.resume(returning: true)
        fixture.continuation = nil
        #expect(await TestSupport.waitUntil { fixture.finished })
    }

    @Test("The live probe checks regular files, directories, and absent entries")
    func liveProbe() async throws {
        let root = try TestSupport.temporaryDirectory()
        defer { TestSupport.removeTemporaryItem(root) }
        let file = root.appendingPathComponent("movie.mkv", isDirectory: false)
        try Data().write(to: file)
        let probe = RecentLocalItemProbe()
        #expect(await probe.itemExists(root))
        #expect(await probe.itemExists(file))
        #expect(await probe.itemExists(root.appendingPathComponent("missing", isDirectory: false)) == false)
    }

    private func waitForAvailableProbe(_ probe: RecentLocalItemProbe, url: URL) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        while clock.now < deadline {
            if await probe.itemExists(url) { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    @MainActor
    private final class SuspendedCheck {
        var checkCount = 0
        var continuation: CheckedContinuation<Bool, Never>?
        var suspend = true
        var finished = false

        func check(_ url: URL) async -> Bool {
            checkCount += 1
            if !suspend { return true }
            let result = await withCheckedContinuation { continuation = $0 }
            finished = true
            return result
        }
    }
}
