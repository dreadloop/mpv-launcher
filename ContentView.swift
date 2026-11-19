import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension Color {
    /// Fills and tints, including white-text prominent buttons.
    static let mpvPurple = Color(
        red: 0.56,
        green: 0.33,
        blue: 0.71
    )

    /// Purple text and glyphs. Dark mode lightens the brand purple so small
    /// text stays readable on dark backgrounds.
    static let mpvPurpleText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(red: 0.76, green: 0.60, blue: 0.91, alpha: 1)
            : NSColor(red: 0.56, green: 0.33, blue: 0.71, alpha: 1)
    })
}

struct ContentView: View {
    @ObservedObject var viewModel: LauncherViewModel
    @State private var backgroundClickCount = 0

    var body: some View {
        Group {
            switch viewModel.launchState {
            case .idle:
                LauncherPage(
                    viewModel: viewModel,
                    backgroundClickCount: backgroundClickCount
                )
            case .loading(_, let displayTargets, let status):
                LoadingView(
                    item: RecentLaunchPresentation.pendingItem(for: displayTargets),
                    status: status,
                    onCancel: viewModel.cancelLaunch
                )
            case .failure(let targets, let error):
                LaunchFailureView(
                    error: error,
                    onRetry: targets.isEmpty
                        ? nil
                        : { viewModel.retryLaunch() },
                    onBack: viewModel.dismissFailure,
                    onCopyDetails: viewModel.copyFailureDetails
                )
            }
        }
        .frame(
            width: WindowPlacement.contentSize.width,
            height: WindowPlacement.contentSize.height
        )
        // Controls handle their own clicks, so this only sees empty space.
        .contentShape(Rectangle())
        .onTapGesture { backgroundClickCount += 1 }
        .background(
            WindowFocusClearer(
                clickCount: backgroundClickCount,
                onTitleBarClick: { backgroundClickCount += 1 }
            )
            .frame(width: 0, height: 0)
        )
        .sheet(isPresented: $viewModel.isShowingURLSheet) {
            URLInputSheet(
                urlText: $viewModel.inputURL,
                onPaste: viewModel.pasteURLFromClipboard,
                onOpen: { target in
                    viewModel.launchURL(target)
                },
                onCancel: {
                    viewModel.isShowingURLSheet = false
                }
            )
        }
        .alert(
            "Some items can’t be opened",
            isPresented: $viewModel.isShowingPartialValidationAlert
        ) {
            Button("Cancel", role: .cancel, action: viewModel.cancelPartialLaunch)
            Button("Open Remaining", action: viewModel.openRemainingItems)
        } message: {
            Text(viewModel.partialValidationMessage)
        }
        .alert(
            "mpv config folder unavailable",
            isPresented: $viewModel.isShowingConfigCreationAlert
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Create Folder", action: viewModel.createMPVConfigDirectory)
        } message: {
            Text("Create ~/.config/mpv and open it in Finder?")
        }
        .alert(
            "mpv config folder unavailable",
            isPresented: $viewModel.isShowingConfigDirectoryError
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.configDirectoryErrorMessage)
        }
        .alert(
            "Clear Recently Opened?",
            isPresented: $viewModel.isShowingClearRecentConfirmation
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive, action: viewModel.clearRecentLaunches)
        } message: {
            Text("This can’t be undone.")
        }
        .alert(
            viewModel.recentActionError?.title ?? "Recently Opened",
            isPresented: Binding(
                get: { viewModel.recentActionError != nil },
                set: { if !$0 { viewModel.recentActionError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { viewModel.recentActionError = nil }
        } message: {
            Text(viewModel.recentActionError?.message ?? "")
        }
    }
}

private struct WindowFocusClearer: NSViewRepresentable {
    let clickCount: Int
    let onTitleBarClick: () -> Void

    func makeNSView(context: Context) -> ClearerView {
        let view = ClearerView()
        view.clickCount = clickCount
        view.onTitleBarClick = onTitleBarClick
        return view
    }

    func updateNSView(_ view: ClearerView, context: Context) {
        view.onTitleBarClick = onTitleBarClick
        guard view.clickCount != clickCount else { return }
        view.clickCount = clickCount
        view.window?.makeFirstResponder(nil)
    }

    // The transparent title bar looks like part of the page, but its clicks
    // never reach SwiftUI. The monitor passes them on so dragging still works.
    final class ClearerView: NSView {
        var clickCount = 0
        var onTitleBarClick: (() -> Void)?

        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                self?.handle(event)
                return event
            }
        }

        private func handle(_ event: NSEvent) {
            guard let window, event.window === window, window.attachedSheet == nil,
                  event.locationInWindow.y >= window.contentLayoutRect.maxY else { return }
            onTitleBarClick?()
        }
    }
}

private struct LauncherPage: View {
    @ObservedObject var viewModel: LauncherViewModel
    let backgroundClickCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                ActionTile("Open File…", systemImage: "folder", action: viewModel.openFilePicker)
                    .help("Choose files or folders to open in mpv")

                ActionTile("Open URL…", systemImage: "link", action: viewModel.showURLInput)
                    .help("Enter a URL to open in mpv")

                ActionTile("Paste URL", systemImage: "doc.on.clipboard", action: viewModel.launchURLFromClipboard)
                    .accessibilityHint("Opens the URL on the clipboard in mpv")
                    .help("Open the URL on the clipboard in mpv")
            }

            // The recent panel takes the remaining height in both states, so
            // the config link keeps the same place however many rows exist.
            recentSection
                .frame(maxHeight: .infinity, alignment: .top)

            Button(action: viewModel.openMPVConfigDirectory) {
                Label("Open mpv’s config folder", systemImage: "folder.badge.gearshape")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .help("Show the mpv config folder in Finder")
        }
        .padding(.horizontal, 20)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .overlay {
            if viewModel.isTargeted {
                DropOverlay()
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: viewModel.isTargeted)
        .onDrop(
            of: [.fileURL, .url, .plainText],
            isTargeted: $viewModel.isTargeted
        ) { providers in
            viewModel.handleDrop(providers: providers)
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recently Opened")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)

                Spacer()

                if !viewModel.recentLaunches.isEmpty {
                    Button("Clear History…", action: viewModel.confirmClearRecentLaunches)
                        .buttonStyle(.borderless)
                        .font(.subheadline)
                        .tint(.mpvPurpleText)
                        .help("Remove every item from Recently Opened")
                }
            }

            RecentLaunchList(
                viewModel: viewModel,
                selectionClearCount: backgroundClickCount
            )
        }
    }
}

private struct ActionTile: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        // Full white reads as too loud on the dark tint.
        let labelColor = colorScheme == .dark ? Color.white.opacity(0.82) : Color.primary
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(colorScheme == .dark ? labelColor : Color.mpvPurpleText)
                    .frame(height: 24)
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(labelColor)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(ActionTileStyle())
    }
}

// The macOS 26 bordered styles ignore custom corner radii, so the launcher's
// tiles draw their own shape.
private struct ActionTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Tile(configuration: configuration)
    }

    private struct Tile: View {
        let configuration: ButtonStyleConfiguration

        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.colorSchemeContrast) private var contrast
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let isDark = colorScheme == .dark
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            let fillOpacity = isDark
                ? (configuration.isPressed ? 0.55 : 0.4)
                : (configuration.isPressed ? 0.2 : 0.1)
            let edgeOpacity = contrast == .increased ? 0.9 : isDark ? 0.6 : 0.3
            configuration.label
                .background(shape.fill(Color.mpvPurple.opacity(fillOpacity)))
                .overlay(shape.strokeBorder(Color.mpvPurple.opacity(edgeOpacity)))
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.45)
        }
    }
}

private struct DropOverlay: View {
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            shape.fill(.regularMaterial)
            shape.fill(Color.mpvPurple.opacity(0.12))
            shape.strokeBorder(
                Color.mpvPurpleText,
                style: StrokeStyle(lineWidth: 2, dash: [6, 5])
            )
            VStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 40))
                Text("Release to open in mpv")
                    .font(.headline)
            }
            .foregroundStyle(Color.mpvPurpleText)
        }
        .padding(10)
        .allowsHitTesting(false)
    }
}

/// Centered page content sits above this fixed button row so the buttons stay
/// in the same place however much content the page shows.
private struct PageFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 8) {
            content
        }
        .controlSize(.large)
        // macOS 26 draws large buttons as capsules by default; match the
        // rectangular tiles and URL sheet buttons.
        .buttonBorderShape(.roundedRectangle)
        .frame(maxWidth: .infinity)
        .padding(.bottom, 20)
    }
}

private struct LoadingView: View {
    let item: RecentLaunchPresentation.PendingItem?
    let status: LauncherViewModel.LoadingStatus
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)

            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                    .accessibilityLabel("Opening")
                    .accessibilityValue(status.message)

                Text("Opening…")
                    .font(.system(size: 18, weight: .semibold))

                if let item {
                    PendingItemCard(item: item)
                }

                Text(status.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.horizontal, 24)

            Spacer(minLength: 0)

            PageFooter {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}

private struct PendingItemCard: View {
    let item: RecentLaunchPresentation.PendingItem

    var body: some View {
        HStack(spacing: 10) {
            icon
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let detail = item.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var icon: some View {
        if let localURL = item.localURL {
            Image(nsImage: Self.icon(for: localURL))
                .resizable()
                .interpolation(.high)
        } else {
            Image(systemName: "globe")
                .font(.system(size: 20))
                .foregroundStyle(.secondary)
        }
    }

    // NSWorkspace.icon(forFile:) reads the item and can stall on an offline
    // volume, so the icon comes from the name alone.
    private static func icon(for url: URL) -> NSImage {
        let type = url.pathExtension.isEmpty
            ? UTType.folder
            : UTType(filenameExtension: url.pathExtension) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

private struct LaunchFailureView: View {
    let error: MPVLaunchFailure
    let onRetry: (() -> Void)?
    let onBack: () -> Void
    let onCopyDetails: () -> Bool

    var body: some View {
        let details = error.details.flatMap { $0.isEmpty ? nil : $0 }
        VStack(spacing: 0) {
            Spacer(minLength: 12)

            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)

                Text(error.title)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                Text(error.message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    // Details take the remaining room; long paths truncate in
                    // the middle so both ends stay visible.
                    .lineLimit(details == nil ? 8 : 4)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)

                if let details {
                    FailureDetails(text: details, onCopy: onCopyDetails)
                }
            }
            .padding(.horizontal, 20)

            Spacer(minLength: 12)

            PageFooter {
                if let onRetry {
                    Button("Retry", action: onRetry)
                }

                Button("Back", action: onBack)
                    .buttonStyle(.borderedProminent)
                    .tint(.mpvPurple)
                    .keyboardShortcut(.defaultAction)
            }
        }
        // No control has focus here, so onExitCommand would never run.
        .background {
            Button("", action: onBack)
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .focusable(false)
                .accessibilityHidden(true)
        }
    }
}

private struct FailureDetails: View {
    let text: String
    let onCopy: () -> Bool

    @State private var didCopy = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        ScrollView {
            Text(text)
                .font(.system(size: 10.5, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                // Keeps the last line clear of the floating copy button.
                .padding(.bottom, 26)
        }
        .frame(maxHeight: 128)
        .fixedSize(horizontal: false, vertical: true)
        .background(shape.fill(Color.primary.opacity(0.04)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1)))
        .clipShape(shape)
        .overlay(alignment: .bottomTrailing) {
            Button(action: copy) {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 16, height: 16)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel("Copy Details")
            .help("Copy details")
            .padding(6)
        }
        .onDisappear { resetTask?.cancel() }
    }

    private func copy() {
        guard onCopy() else { return }
        withAnimation { didCopy = true }
        AccessibilityNotification.Announcement("Copied").post()
        resetTask?.cancel()
        resetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { didCopy = false }
        }
    }
}

private struct URLInputSheet: View {
    @Binding var urlText: String
    @FocusState private var isURLFieldFocused: Bool
    var onPaste: () -> Void
    var onOpen: (String) -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open URL")
                .font(.headline)

            TextField("URL", text: $urlText, prompt: Text("example.com/video"))
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($isURLFieldFocused)
                .onSubmit {
                    openIfValid()
                }

            HStack {
                Button {
                    onPaste()
                    isURLFieldFocused = true
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.borderless)
                .tint(.mpvPurpleText)
                .help("Paste a URL from the clipboard")

                Spacer()

                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Button("Open") {
                    openIfValid()
                }
                .buttonStyle(.borderedProminent)
                .tint(.mpvPurple)
                .keyboardShortcut(.defaultAction)
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Open this URL in mpv")
            }
        }
        .padding(18)
        .frame(width: 400)
        .onAppear { isURLFieldFocused = true }
    }

    private func openIfValid() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onOpen(trimmed)
    }
}
