import SwiftUI
import AppKit

/// Keyboard selection for the Recently Opened list. It starts with no row so a
/// stray Return or Backspace can't open or remove anything.
struct RecentListSelection: Equatable {
    typealias Launch = MPVLaunchPersistence.RecentLaunch

    private(set) var launch: Launch?

    mutating func move(_ direction: MoveCommandDirection, in launches: [Launch]) {
        guard let launch, let index = launches.firstIndex(of: launch) else {
            self.launch = launches.first
            return
        }
        switch direction {
        case .up:
            self.launch = launches[max(0, index - 1)]
        case .down:
            self.launch = launches[min(launches.count - 1, index + 1)]
        default:
            break
        }
    }

    mutating func clear() {
        launch = nil
    }

    mutating func reconcile(with launches: [Launch]) {
        if let launch, !launches.contains(launch) {
            self.launch = nil
        }
    }

    mutating func didRemove(_ removed: Launch, at index: Int, remaining: [Launch]) {
        guard removed == launch else { return }
        launch = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)]
    }
}

private struct RecentListBackground: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.035))
    }
}

private extension RecentLaunchPresentation.Kind {
    var symbolName: String {
        switch self {
        case .local: "internaldrive"
        case .network: "globe"
        case .batch: "rectangle.stack"
        }
    }
}

struct RecentLaunchList: View {
    @ObservedObject var viewModel: LauncherViewModel
    let selectionClearCount: Int

    @State private var selection = RecentListSelection()
    @State private var isScrolling = false
    @State private var scrollEndTask: Task<Void, Never>?

    var body: some View {
        // The event monitor sits outside the branches so Escape still works after
        // the last row is removed.
        ZStack {
            if viewModel.recentLaunches.isEmpty {
                emptyState
            } else {
                rows
            }
        }
        .background(
            RecentLaunchEventMonitor(
                onMove: { selection.move($0, in: viewModel.recentLaunches) },
                onOpen: openSelection,
                onRemove: removeSelection,
                onEscape: { selection.clear() },
                onScroll: hideTooltipsWhileScrolling
            )
            .frame(width: 0, height: 0)
        )
        .onChange(of: viewModel.recentLaunches) { _, launches in
            selection.reconcile(with: launches)
        }
        .onChange(of: selectionClearCount) {
            selection.clear()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 6) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 22))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text("Drop files, folders, or links\nanywhere in this window")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RecentListBackground())
    }

    private var rows: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(viewModel.recentLaunches, id: \.self) { launch in
                        RecentLaunchRow(
                            launch: launch,
                            isSelected: selection.launch == launch,
                            showsTooltip: !isScrolling,
                            onOpen: { viewModel.reopenRecentLaunch(launch) },
                            onRemove: { remove(launch) },
                            onTargetAction: { index in
                                Task {
                                    await viewModel.performRecentTargetAction(for: launch, at: index)
                                }
                            }
                        )
                        .id(launch)
                    }
                }
                .padding(3)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: selection.launch) { _, launch in
                guard let launch else { return }
                withAnimation {
                    proxy.scrollTo(launch, anchor: .center)
                }
            }
        }
        .background(RecentListBackground())
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // AppKit closes a tooltip when the pointer moves, not when a row scrolls out
    // from under it, so an open one would name the wrong row.
    private func hideTooltipsWhileScrolling() {
        if !isScrolling { isScrolling = true }
        scrollEndTask?.cancel()
        scrollEndTask = Task {
            do { try await Task.sleep(nanoseconds: 300_000_000) }
            catch { return }
            isScrolling = false
        }
    }

    private func openSelection() {
        guard let launch = selection.launch else { return }
        viewModel.reopenRecentLaunch(launch)
    }

    private func removeSelection() {
        guard let launch = selection.launch else { return }
        remove(launch)
    }

    private func remove(_ launch: MPVLaunchPersistence.RecentLaunch) {
        let index = viewModel.recentLaunches.firstIndex(of: launch) ?? 0
        viewModel.removeRecentLaunch(launch)
        selection.didRemove(launch, at: index, remaining: viewModel.recentLaunches)
    }
}

// A local monitor reads the list's keys and scrolling without taking first
// responder, so Tab navigation keeps working and no focus needs restoring after
// a sheet or alert. Sheets are their own key windows, so their keys don't match.
private struct RecentLaunchEventMonitor: NSViewRepresentable {
    let onMove: (MoveCommandDirection) -> Void
    let onOpen: () -> Void
    let onRemove: () -> Void
    let onEscape: () -> Void
    let onScroll: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        update(view)
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        update(view)
    }

    private func update(_ view: MonitorView) {
        view.onMove = onMove
        view.onOpen = onOpen
        view.onRemove = onRemove
        view.onEscape = onEscape
        view.onScroll = onScroll
    }

    final class MonitorView: NSView {
        var onMove: ((MoveCommandDirection) -> Void)?
        var onOpen: (() -> Void)?
        var onRemove: (() -> Void)?
        var onEscape: (() -> Void)?
        var onScroll: (() -> Void)?

        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] event in
                guard let self else { return event }
                if event.type == .scrollWheel {
                    if event.window === self.window { self.onScroll?() }
                    return event
                }
                return self.handle(event) ? nil : event
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            let unsupportedModifiers: NSEvent.ModifierFlags = [
                .command, .control, .option, .shift
            ]
            guard event.window === window,
                  event.modifierFlags.intersection(unsupportedModifiers).isEmpty else {
                return false
            }

            switch event.keyCode {
            case 126:
                onMove?(.up)
            case 125:
                onMove?(.down)
            // A held key must not launch again or keep deleting history.
            case 36, 76:
                if !event.isARepeat { onOpen?() }
            case 51:
                if !event.isARepeat { onRemove?() }
            case 53:
                onEscape?()
                window?.makeFirstResponder(nil)
            default:
                return false
            }
            return true
        }
    }
}

private struct RecentLaunchTitle: View {
    let title: String

    var body: some View {
        if let parts = RecentLaunchPresentation.episodeTitleParts(title) {
            // A long side can only take what the other leaves, so the code stays visible.
            HStack(spacing: 0) {
                Text(parts.show)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(parts.episode)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
        } else {
            Text(title)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// SwiftUI's help modifier keeps an open tooltip on screen after its text is
// cleared. AppKit closes one when its view's tooltip is removed.
private struct RecentLaunchTooltip: NSViewRepresentable {
    let text: String?

    func makeNSView(context: Context) -> NSView {
        let view = PassthroughView()
        view.toolTip = text
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if view.toolTip != text { view.toolTip = text }
    }

    // Clicks belong to the row's button underneath.
    private final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

private struct RecentLaunchRow: View {
    private enum FocusedControl: Hashable {
        case open
        case remove
    }

    let launch: MPVLaunchPersistence.RecentLaunch
    let isSelected: Bool
    let showsTooltip: Bool
    let onOpen: () -> Void
    let onRemove: () -> Void
    let onTargetAction: (Int) -> Void

    @State private var isHovered = false
    @FocusState private var focusedControl: FocusedControl?

    var body: some View {
        let description = RecentLaunchPresentation.description(for: launch)
        let hoverText = RecentLaunchPresentation.hoverText(for: launch)
        let showsRemove = isHovered || focusedControl != nil
        HStack(spacing: 4) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    Image(systemName: RecentLaunchPresentation.kind(of: launch).symbolName)
                        .font(.system(size: 14))
                        .foregroundStyle(isSelected ? Color.mpvPurpleText : Color.secondary)
                        .frame(width: 20)
                        .accessibilityHidden(true)

                    // Every row reserves the two-line height, so a row without
                    // a subtitle doesn't leave a gap below the launcher's list.
                    ZStack(alignment: .leading) {
                        VStack(spacing: 1) {
                            Text(verbatim: " ")
                            Text(verbatim: " ").font(.caption)
                        }
                        .hidden()
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 1) {
                            RecentLaunchTitle(title: description.title)
                            if let subtitle = description.subtitle {
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.leading, 8)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focusedControl, equals: .open)
            .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            .accessibilityHint(hoverText)
            .overlay(RecentLaunchTooltip(text: showsTooltip ? hoverText : nil))

            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.tertiary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focusedControl, equals: .remove)
            .opacity(showsRemove ? 1 : 0)
            .allowsHitTesting(showsRemove)
            .accessibilityLabel("Remove \(description.title) from Recently Opened")
            .help("Remove from Recently Opened")
            .padding(.trailing, 4)
        }
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(
                    isSelected
                        ? Color.mpvPurple.opacity(0.18)
                        : isHovered
                            ? Color.primary.opacity(0.06)
                            : .clear
                )
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .contextMenu {
            RecentLaunchMenu(
                launch: launch,
                onOpen: onOpen,
                onRemove: onRemove,
                onTargetAction: onTargetAction
            )
        }
    }
}

// SwiftUI evaluates a contextMenu closure with every row redraw. A separate view
// delays building one entry per item, up to thousands, until the menu opens.
private struct RecentLaunchMenu: View {
    let launch: MPVLaunchPersistence.RecentLaunch
    let onOpen: () -> Void
    let onRemove: () -> Void
    let onTargetAction: (Int) -> Void

    var body: some View {
        Button("Open in mpv", action: onOpen)
        ForEach(RecentTargetAction.menuItems(for: launch)) { item in
            if launch.targets.count == 1 {
                targetActionButton(item)
            } else {
                Menu(item.label) { targetActionButton(item) }
            }
        }
        Divider()
        Button("Remove from Recently Opened", role: .destructive, action: onRemove)
    }

    private func targetActionButton(_ item: RecentTargetAction.MenuItem) -> some View {
        let title: String
        switch item.action {
        case .copyURL: title = "Copy URL"
        case .reveal: title = "Reveal in Finder"
        }
        return Button(title) { onTargetAction(item.id) }
    }
}
