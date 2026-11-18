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

    private struct ListMetrics {
        let contentHeight: CGFloat
        let visibleHeight: CGFloat
    }

    private func measuredList(rowCount: Int) async throws -> ListMetrics {
        let launches = (0..<rowCount).map {
            MPVLaunchPersistence.RecentLaunch(targets: ["/tmp/item-\($0).mkv"])
        }
        let model = LauncherViewModel(dependencies: LauncherViewModel.Dependencies(
            validatedTarget: MPVProcessManager.validatedTarget,
            launch: { _, _, _, _, _ in nil },
            recentLaunches: { launches },
            removeRecentLaunch: { _ in },
            clearRecentLaunches: {},
            terminateApplication: {},
            activateApplication: {}
        ))
        let hostingView = NSHostingView(rootView: ContentView(viewModel: model))
        // SwiftUI builds the scroll view only once its host is in a window.
        let window = NSWindow(
            contentRect: NSRect(
                origin: NSPoint(x: -10_000, y: -10_000),
                size: WindowPlacement.contentSize
            ),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hostingView
        window.orderFrontRegardless()
        defer { window.close() }

        var metrics: ListMetrics?
        _ = await TestSupport.waitUntil {
            hostingView.layoutSubtreeIfNeeded()
            guard let scrollView = Self.scrollView(in: hostingView),
                  let contentHeight = scrollView.documentView?.frame.height,
                  contentHeight > 0 else { return false }
            metrics = ListMetrics(
                contentHeight: contentHeight,
                visibleHeight: scrollView.contentView.bounds.height
            )
            return true
        }
        return try #require(metrics)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView { return scrollView }
        return view.subviews.lazy.compactMap(scrollView(in:)).first
    }
}
