import AppKit
import SwiftUI
import Testing
@testable import MPVLauncher

@Suite("Launcher recent list")
@MainActor
struct LauncherRecentListTests {
    @Test("Four rows fit, and a fifth row is partly visible and reachable by scrolling")
    func fifthRowSignalsScrolling() async throws {
        let four = try await measuredList(rowCount: 4)
        let five = try await measuredList(rowCount: 5)

        #expect(four.contentHeight <= four.visibleHeight)
        #expect(five.contentHeight > five.visibleHeight)
        // One text line clears the row's top padding, so the cut-off row reads
        // as content rather than as a stray edge.
        #expect(five.visibleHeight - four.contentHeight >= 16)
    }

    @Test("The list holds every stored batch")
    func listsWholeHistory() async throws {
        let five = try await measuredList(rowCount: 5)
        let six = try await measuredList(rowCount: 6)
        let rowPitch = six.contentHeight - five.contentHeight
        let limit = MPVLaunchPersistence.maximumRecentLaunchCount

        let full = try await measuredList(rowCount: limit)

        #expect(rowPitch > 0)
        #expect(full.contentHeight == five.contentHeight + CGFloat(limit - 5) * rowPitch)
    }

    @Test("Return and Backspace do nothing until an arrow key selects a row")
    func keysNeedSelection() async throws {
        let list = try await HostedList(rowCount: 3)
        defer { list.close() }

        await list.press(.returnKey)
        await list.press(.backspace)
        #expect(list.opened.isEmpty && list.removed.isEmpty)

        await list.press(.down)
        await list.press(.down)
        await list.press(.up)
        await list.press(.down)
        await list.press(.returnKey)
        #expect(await TestSupport.waitUntil { list.opened == ["/tmp/item-1.mkv"] })
    }

    @Test("Key repeat cannot remove or open more rows")
    func keyRepeatDoesNotRepeatActions() async throws {
        let list = try await HostedList(rowCount: 3)
        defer { list.close() }

        await list.press(.down)
        await list.press(.backspace, isRepeat: true)
        await list.press(.returnKey, isRepeat: true)
        #expect(list.removed.isEmpty && list.opened.isEmpty)

        await list.press(.backspace)
        await list.press(.backspace, isRepeat: true)
        #expect(list.removed == ["/tmp/item-0.mkv"])
    }

    @Test("Escape returns from the failure page")
    func escapeLeavesFailurePage() async throws {
        let list = try await HostedList(rowCount: 1)
        defer { list.close() }

        await list.press(.down)
        await list.press(.returnKey)
        #expect(await TestSupport.waitUntil { list.isShowingFailure })
        try await Task.sleep(nanoseconds: 50_000_000)
        await list.press(.escape)
        #expect(await TestSupport.waitUntil { !list.isShowingFailure })
    }

    @Test("Backspace removes the selected row and selects the next one")
    func backspaceAdvances() async throws {
        let list = try await HostedList(rowCount: 3)
        defer { list.close() }

        await list.press(.down)
        await list.press(.backspace)
        await list.press(.backspace)

        #expect(list.removed == ["/tmp/item-0.mkv", "/tmp/item-1.mkv"])
    }

    @Test("Escape clears the launcher selection")
    func escapeClearsSelection() async throws {
        let list = try await HostedList(rowCount: 2)
        defer { list.close() }

        await list.press(.down)
        await list.press(.escape)
        await list.press(.backspace)

        #expect(list.removed.isEmpty)
    }

    @Test("Escape clears launcher keyboard focus", arguments: [2, 0])
    func escapeClearsKeyboardFocus(rowCount: Int) async throws {
        let list = try await HostedList(rowCount: rowCount)
        defer { list.close() }
        list.focusHostingView()

        await list.press(.escape, modifiers: .shift)
        #expect(!list.hasNoKeyboardFocus)

        await list.press(.escape)
        #expect(list.hasNoKeyboardFocus)
    }

    @Test("Keys with modifiers or for another window don't reach the list")
    func ignoresOtherKeys() async throws {
        let list = try await HostedList(rowCount: 2)
        defer { list.close() }
        let otherWindow = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 20, height: 20),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        otherWindow.isReleasedWhenClosed = false
        defer { otherWindow.close() }

        await list.press(.down, in: otherWindow)
        await list.press(.down, modifiers: .shift)
        await list.press(.backspace)
        #expect(list.removed.isEmpty)

        await list.press(.down)
        await list.press(.backspace, in: otherWindow)
        await list.press(.backspace, modifiers: .command)
        #expect(list.removed.isEmpty)
    }

    @Test("Clicking empty space clears keyboard focus and the launcher selection")
    func emptySpaceClickClearsFocus() async throws {
        for location in [HostedList.EmptySpace.margin, .recentPanel] {
            let list = try await HostedList(rowCount: 2)
            defer { list.close() }
            list.focusHostingView()
            await list.press(.down)

            await list.click(location)

            #expect(await TestSupport.waitUntil { list.hasNoKeyboardFocus })
            await list.press(.backspace)
            #expect(list.removed.isEmpty)
        }
    }

    @Test("Clicking the title bar clears keyboard focus and the launcher selection")
    func titleBarClickClearsFocus() async throws {
        let list = try await HostedList(rowCount: 2, hasTitleBar: true)
        defer { list.close() }
        list.focusHostingView()
        await list.press(.down)

        await list.clickTitleBar()

        #expect(await TestSupport.waitUntil { list.hasNoKeyboardFocus })
        await list.press(.backspace)
        #expect(list.removed.isEmpty)
    }

    @Test("Pressing the mouse in the content isn't treated as a title bar click")
    func contentMouseDownKeepsSelection() async throws {
        let list = try await HostedList(rowCount: 2, hasTitleBar: true)
        defer { list.close() }
        await list.press(.down)

        await list.sendMouse(.leftMouseDown, at: NSPoint(x: 6, y: 6))
        await list.press(.backspace)
        await list.sendMouse(.leftMouseUp, at: NSPoint(x: 6, y: 6))

        #expect(list.removed == ["/tmp/item-0.mkv"])
    }

    @Test("A title bar click leaves the selection alone while a sheet is open")
    func titleBarClickIgnoredUnderSheet() async throws {
        let list = try await HostedList(rowCount: 2, hasTitleBar: true)
        defer { list.close() }
        await list.press(.down)
        list.model.isShowingURLSheet = true
        #expect(await TestSupport.waitUntil { list.hasAttachedSheet })

        await list.clickTitleBar()
        list.model.isShowingURLSheet = false
        #expect(await TestSupport.waitUntil { !list.hasAttachedSheet })

        await list.press(.backspace)
        #expect(list.removed == ["/tmp/item-0.mkv"])
    }

    @Test("Scrolling the list closes row tooltips until it stops")
    func scrollingHidesTooltips() async throws {
        let list = try await HostedList(rowCount: 10)
        defer { list.close() }
        #expect(await TestSupport.waitUntil { list.tooltips.contains { $0.contains("item-0.mkv") } })

        // Older macOS versions apply the change on a later update. Keep scrolling,
        // so the tooltips can't return before the check sees them closed.
        #expect(await TestSupport.waitUntil {
            list.sendScroll()
            return list.tooltips.isEmpty
        })
        #expect(await TestSupport.waitUntil { !list.tooltips.isEmpty })
    }

    @Test("Clicking a row still opens it")
    func rowClickOpens() async throws {
        let list = try await HostedList(rowCount: 2)
        defer { list.close() }

        await list.clickFirstRow()

        #expect(await TestSupport.waitUntil { list.opened == ["/tmp/item-0.mkv"] })
    }

    @Test("Clear History in the section header asks for confirmation",
          .enabled(if: SyntheticClicks.reachAppKitButtons, "Clear History is an AppKit button before macOS 26"))
    func clearHistoryButtonConfirms() async throws {
        let list = try await HostedList(rowCount: 2)
        defer { list.close() }

        // AppKit drops a synthetic press that is not released at once, since the
        // real mouse button is up. A busy machine can cause that, so send the
        // click again before treating it as a failure.
        for _ in 0..<3 where !list.model.isShowingClearRecentConfirmation {
            await list.clickClearHistory()
            _ = await TestSupport.waitUntil(timeoutNanoseconds: 1_000_000_000) {
                list.model.isShowingClearRecentConfirmation
            }
        }

        #expect(list.model.isShowingClearRecentConfirmation)
        #expect(list.removed.isEmpty && list.model.recentLaunches.count == 2)
        list.model.isShowingClearRecentConfirmation = false
        #expect(await TestSupport.waitUntil { !list.hasAttachedSheet })
    }

    private func measuredList(rowCount: Int) async throws -> ListMetrics {
        let list = try await HostedList(rowCount: rowCount)
        defer { list.close() }
        return try #require(list.metrics())
    }
}

private struct ListMetrics {
    let contentHeight: CGFloat
    let visibleHeight: CGFloat
}

/// Before macOS 26, an AppKit-backed SwiftUI button tracks a mouse-down until
/// it dequeues a real mouse-up. A synthetic up arrives only afterwards, so the
/// click never returns, and pressing the button directly runs the event loop,
/// which ends the test process.
private enum SyntheticClicks {
    static let reachAppKitButtons = ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 26
}

@MainActor
private final class HostedList {
    enum Key: UInt16 {
        case up = 126
        case down = 125
        case returnKey = 36
        case backspace = 51
        case escape = 53
    }

    private(set) var opened: [String] = []
    private(set) var removed: [String] = []
    private(set) var model: LauncherViewModel!
    private let hostingWindow: NSWindow
    private var launches: [MPVLaunchPersistence.RecentLaunch]

    init(rowCount: Int, hasTitleBar: Bool = false) async throws {
        launches = (0..<rowCount).map {
            MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/item-\($0).mkv"])
        }
        // SwiftUI builds the scroll view only once its host is in a window.
        hostingWindow = NSWindow(
            contentRect: NSRect(
                origin: NSPoint(x: -10_000, y: -10_000),
                size: WindowPlacement.contentSize
            ),
            styleMask: hasTitleBar ? .titled : .borderless,
            backing: .buffered,
            defer: false
        )
        hostingWindow.isReleasedWhenClosed = false
        model = LauncherViewModel(dependencies: LauncherViewModel.Dependencies(
            validatedTarget: { [weak self] target in
                self?.opened.append(target)
                return .failure(MPVLaunchFailure(title: "Failed", message: "", details: nil))
            },
            launch: { _, _, _, _, _ in nil },
            recentLaunches: { [weak self] in self?.launches ?? [] },
            removeRecentLaunch: { [weak self] launch in
                self?.removed.append(launch.targets[0])
                self?.launches.removeAll { $0 == launch }
            },
            clearRecentLaunches: {},
            terminateApplication: {},
            presentLauncher: {}
        ))
        hostingWindow.contentView = NSHostingView(rootView: ContentView(viewModel: model))
        hostingWindow.orderFrontRegardless()
        _ = await TestSupport.waitUntil { [self] in metrics() != nil }
    }

    enum EmptySpace {
        case margin
        case recentPanel
    }

    var hasNoKeyboardFocus: Bool {
        hostingWindow.firstResponder === hostingWindow
    }

    func close() {
        hostingWindow.close()
    }

    func focusHostingView() {
        hostingWindow.makeFirstResponder(hostingWindow.contentView)
    }

    func click(_ location: EmptySpace) async {
        switch location {
        case .margin:
            await click(at: NSPoint(x: 6, y: 6))
        case .recentPanel:
            guard let panel = panelFrame else { return }
            await click(at: NSPoint(x: panel.midX, y: panel.minY + 12))
        }
    }

    var hasAttachedSheet: Bool {
        hostingWindow.attachedSheet != nil
    }

    func clickTitleBar() async {
        let location = NSPoint(x: 170, y: hostingWindow.frame.height - 6)
        await click(at: location, send: NSApplication.shared.sendEvent)
    }

    func clickFirstRow() async {
        guard let panel = panelFrame else { return }
        await click(at: NSPoint(x: panel.midX - 30, y: panel.maxY - 24))
    }

    // The button ends at the panel's right edge, in the row just above it.
    func clickClearHistory() async {
        guard let panel = panelFrame else { return }
        await click(at: NSPoint(x: panel.maxX - 20, y: panel.maxY + 12))
    }

    func sendScroll() {
        let scroll = CGEvent(
            scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: -1, wheel2: 0, wheel3: 0
        )
        // AppKit reads an event's window number from this field, which has no
        // public name. Without it the event belongs to no window.
        if let field = CGEventField(rawValue: 51) {
            scroll?.setIntegerValueField(field, value: Int64(hostingWindow.windowNumber))
        }
        guard let event = scroll.flatMap(NSEvent.init(cgEvent:)), event.window === hostingWindow else {
            Issue.record("Couldn't aim a scroll event at the test window")
            return
        }
        NSApplication.shared.sendEvent(event)
    }

    var tooltips: [String] {
        func collect(_ view: NSView) -> [String] {
            (view.toolTip.map { [$0] } ?? []) + view.subviews.flatMap(collect)
        }
        return hostingWindow.contentView.map(collect) ?? []
    }

    private var panelFrame: NSRect? {
        guard let hostingView = hostingWindow.contentView,
              let scrollView = Self.scrollView(in: hostingView) else { return nil }
        return scrollView.convert(scrollView.bounds, to: nil)
    }

    private func click(at location: NSPoint) async {
        await click(at: location, send: hostingWindow.sendEvent)
    }

    // These go through the application, where local monitors run.
    func sendMouse(_ type: NSEvent.EventType, at location: NSPoint) async {
        if let event = mouseEvent(type, at: location) {
            NSApplication.shared.sendEvent(event)
        }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    private func click(at location: NSPoint, send: (NSEvent) -> Void) async {
        // AppKit routes a click by hit-testing the window's root view, in
        // window coordinates; the SwiftUI content view itself is flipped. Only
        // buttons track the mouse; a title-bar label, for example, does not.
        if !SyntheticClicks.reachAppKitButtons,
           let root = hostingWindow.contentView?.superview,
           let hit = root.hitTest(location),
           sequence(first: hit, next: \.superview).contains(where: { $0 is NSButton }) {
            Issue.record("A synthetic click can't press an AppKit button on this macOS version.")
            return
        }
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            if let event = mouseEvent(type, at: location) { send(event) }
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    private func mouseEvent(_ type: NSEvent.EventType, at location: NSPoint) -> NSEvent? {
        NSEvent.mouseEvent(
            with: type,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: hostingWindow.windowNumber,
            context: nil,
            eventNumber: 1,
            clickCount: 1,
            pressure: 1
        )
    }

    func metrics() -> ListMetrics? {
        guard let hostingView = hostingWindow.contentView else { return nil }
        hostingView.layoutSubtreeIfNeeded()
        guard let scrollView = Self.scrollView(in: hostingView),
              let contentHeight = scrollView.documentView?.frame.height,
              contentHeight > 0 else { return nil }
        return ListMetrics(
            contentHeight: contentHeight,
            visibleHeight: scrollView.contentView.bounds.height
        )
    }

    var isShowingFailure: Bool {
        if case .failure = model.launchState { return true }
        return false
    }

    func press(
        _ key: Key,
        in window: NSWindow? = nil,
        modifiers: NSEvent.ModifierFlags = [],
        isRepeat: Bool = false
    ) async {
        // SwiftUI matches keyboard shortcuts by character, not key code.
        let characters = key == .escape ? "\u{1B}" : ""
        let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: (window ?? hostingWindow).windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: isRepeat,
            keyCode: key.rawValue
        )
        if let event {
            // This window is not key, so AppKit would not route a shortcut to it.
            if key == .escape, window == nil, isShowingFailure {
                _ = hostingWindow.performKeyEquivalent(with: event)
            } else {
                NSApplication.shared.sendEvent(event)
            }
        }
        // SwiftUI applies the selection change on its next update.
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        return view.subviews.lazy.compactMap(scrollView(in:)).first
    }
}
