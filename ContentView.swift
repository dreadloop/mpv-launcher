import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

private extension Color {
    static let mpvPurple = Color(
        red: 0.56,
        green: 0.33,
        blue: 0.71
    )
}

@MainActor
final class LauncherViewModel: ObservableObject {
    enum LaunchState {
        case idle
        case loading(target: String)
        case failure(target: String, error: MPVLaunchFailure)
    }

    @Published var isShowingURLSheet = false
    @Published var inputURL = ""
    @Published var isTargeted = false
    @Published var canReopenLastLaunch = MPVProcessManager.canReopenLastLaunch
    @Published var isShowingConfigCreationAlert = false
    @Published var isShowingConfigDirectoryError = false
    @Published private(set) var configDirectoryErrorMessage = ""
    @Published private(set) var launchState: LaunchState = .idle

    private var launchSession: MPVLaunchSession?

    func launch(_ target: String, remember: Bool = true) {
        cancelActiveLaunch()

        let displayTarget = MPVProcessManager.resolveTarget(target)
        isShowingURLSheet = false
        launchState = .loading(target: displayTarget)

        launchSession = MPVProcessManager.launch(
            target: target,
            remember: remember,
            onReady: { [weak self] in
                self?.launchSession = nil
                NSApp.terminate(nil)
            },
            onFailure: { [weak self] failure in
                guard let self else { return }
                self.launchSession = nil
                self.launchState = .failure(target: displayTarget, error: failure)
                self.canReopenLastLaunch = MPVProcessManager.canReopenLastLaunch
                NSApp.activate(ignoringOtherApps: true)
            }
        )
    }

    func cancelLaunch() {
        cancelActiveLaunch()
        launchState = .idle
    }

    func prepareForApplicationTermination() {
        cancelActiveLaunch()
    }

    func retryLaunch() {
        guard case .failure(let target, _) = launchState else { return }
        launch(target)
    }

    func dismissFailure() {
        launchState = .idle
    }

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.title = "Select Media File for MPV"
        panel.prompt = "Open in MPV"

        if panel.runModal() == .OK, let url = panel.url {
            launch(url.path)
        }
    }

    func launchURLFromClipboard() {
        let target = NSPasteboard.general
            .string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let target, !target.isEmpty else {
            launchState = .failure(
                target: "Clipboard",
                error: MPVLaunchFailure(
                    title: "No URL on Clipboard",
                    message: "Copy a URL, then try the clipboard button again.",
                    details: nil
                )
            )
            return
        }

        launch(target)
    }

    func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        _ = provider.loadObject(ofClass: URL.self) { [weak self] url, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let url {
                    let target = url.isFileURL ? url.path : url.absoluteString
                    self.launch(target)
                } else {
                    self.launchState = .failure(
                        target: "Dropped item",
                        error: MPVLaunchFailure(
                            title: "Couldn’t Read Dropped Item",
                            message: "MPV Launcher couldn’t obtain a file or URL from that item.",
                            details: error?.localizedDescription
                        )
                    )
                }
            }
        }
        return true
    }

    func reopenLastLaunch() {
        guard let target = MPVProcessManager.lastLaunchTarget else {
            canReopenLastLaunch = false
            return
        }
        launch(target, remember: false)
    }

    func clearLastLaunch() {
        MPVProcessManager.clearLastLaunch()
        canReopenLastLaunch = false
    }

    func openMPVConfigDirectory() {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(
            atPath: mpvConfigDirectory.path,
            isDirectory: &isDirectory
        )

        guard exists, isDirectory.boolValue else {
            isShowingConfigCreationAlert = true
            return
        }

        openConfigDirectoryInFinder()
    }

    func createMPVConfigDirectory() {
        do {
            try FileManager.default.createDirectory(
                at: mpvConfigDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            showConfigDirectoryError(
                "MPV Launcher couldn’t create “\(mpvConfigDirectory.path)”.\n\n\(error.localizedDescription)"
            )
            return
        }

        openConfigDirectoryInFinder()
    }

    private var mpvConfigDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/mpv", isDirectory: true)
    }

    private func openConfigDirectoryInFinder() {
        guard NSWorkspace.shared.open(mpvConfigDirectory) else {
            showConfigDirectoryError(
                "Finder couldn’t open “\(mpvConfigDirectory.path)”. Check the folder’s permissions and try again."
            )
            return
        }
    }

    private func showConfigDirectoryError(_ message: String) {
        configDirectoryErrorMessage = message
        isShowingConfigDirectoryError = true
    }

    private func cancelActiveLaunch() {
        let session = launchSession
        launchSession = nil
        session?.cancel()
    }
}

struct ContentView: View {
    @ObservedObject var viewModel: LauncherViewModel

    var body: some View {
        Group {
            switch viewModel.launchState {
            case .idle:
                launcherContent
            case .loading(let target):
                LoadingView(target: target, onCancel: viewModel.cancelLaunch)
            case .failure(_, let error):
                LaunchFailureView(
                    error: error,
                    onRetry: viewModel.retryLaunch,
                    onBack: viewModel.dismissFailure
                )
            }
        }
        .frame(width: 340, height: 338)
        .alert(
            "MPV Config Folder Not Found",
            isPresented: $viewModel.isShowingConfigCreationAlert
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Create Folder", action: viewModel.createMPVConfigDirectory)
        } message: {
            Text("Would you like to create ~/.config/mpv and open it in Finder?")
        }
        .alert(
            "Couldn’t Open MPV Config Folder",
            isPresented: $viewModel.isShowingConfigDirectoryError
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.configDirectoryErrorMessage)
        }
    }

    private var launcherContent: some View {
        VStack(spacing: 14) {
            Button(action: viewModel.openFilePicker) {
                Label("Open File...", systemImage: "folder.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(.mpvPurple)
            .controlSize(.large)
            .keyboardShortcut("o", modifiers: .command)
            .help("Choose a file to open in MPV")

            HStack(spacing: 10) {
                Button(action: {
                    viewModel.inputURL = ""
                    viewModel.isShowingURLSheet = true
                }) {
                    Label("Open URL...", systemImage: "link")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .help("Enter a URL to open in MPV")

                Button(action: viewModel.launchURLFromClipboard) {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.clipboard")
                        Image(systemName: "bolt.fill")
                        Text("URL")
                    }
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .keyboardShortcut("u", modifiers: .command)
                .accessibilityLabel("Open Clipboard URL")
                .help("Open URL from clipboard")
            }

            HStack(spacing: 8) {
                Button(action: viewModel.reopenLastLaunch) {
                    Label("Reopen Last", systemImage: "arrow.counterclockwise")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(!viewModel.canReopenLastLaunch)
                .help("Open the last file or URL again")

                Button(action: viewModel.clearLastLaunch) {
                    Image(systemName: "trash")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 18)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!viewModel.canReopenLastLaunch)
                .accessibilityLabel("Clear Last Launch")
                .help("Forget the last file or URL")
            }

            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        viewModel.isTargeted ? Color.indigo : Color.secondary.opacity(0.3),
                        style: StrokeStyle(
                            lineWidth: viewModel.isTargeted ? 2.5 : 1.5,
                            dash: [6, 5]
                        )
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                viewModel.isTargeted
                                    ? Color.indigo.opacity(0.15)
                                    : Color.primary.opacity(0.03)
                            )
                    )

                Image(systemName: viewModel.isTargeted ? "arrow.down.circle.fill" : "arrow.down.doc")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundColor(viewModel.isTargeted ? .indigo : .secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL, .url], isTargeted: $viewModel.isTargeted) { providers in
                viewModel.handleDrop(providers: providers)
            }
            .help("Drop a file or URL to open it in MPV")

            Button(action: viewModel.openMPVConfigDirectory) {
                Label("Open MPV Config Folder", systemImage: "folder.badge.gearshape")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Show the MPV config folder in Finder")
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .sheet(isPresented: $viewModel.isShowingURLSheet) {
            URLInputSheet(
                urlText: $viewModel.inputURL,
                onPlay: { target in
                    viewModel.launch(target)
                },
                onCancel: {
                    viewModel.isShowingURLSheet = false
                }
            )
        }
    }
}

private struct LoadingView: View {
    let target: String
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            ProgressView()
                .controlSize(.large)

            Text("Opening in MPV…")
                .font(.system(size: 18, weight: .semibold))

            Text("The launcher will close after MPV has accepted the target and opened its window.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text(target)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)

            Button("Cancel", action: onCancel)
                .keyboardShortcut(.cancelAction)
        }
        .padding(28)
    }
}

private struct LaunchFailureView: View {
    let error: MPVLaunchFailure
    let onRetry: () -> Void
    let onBack: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.orange)

            Text(error.title)
                .font(.system(size: 17, weight: .semibold))
                .multilineTextAlignment(.center)

            Text(error.message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if let details = error.details, !details.isEmpty {
                ScrollView {
                    Text(details)
                        .font(.system(size: 10.5, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(8)
                .background(Color.primary.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .frame(maxHeight: 100)
            }

            HStack {
                Button("Back", action: onBack)
                    .keyboardShortcut(.cancelAction)
                Button("Try Again", action: onRetry)
                    .buttonStyle(.borderedProminent)
                    .tint(.mpvPurple)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
    }
}

struct URLInputSheet: View {
    @Binding var urlText: String
    var onPlay: (String) -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Open URL in MPV")
                .font(.system(size: 16, weight: .bold))

            TextField("https://...", text: $urlText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
                .onSubmit {
                    playIfValid()
                }

            HStack {
                Button(action: {
                    if let string = NSPasteboard.general.string(forType: .string) {
                        urlText = string.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }) {
                    Label("Paste from clipboard", systemImage: "doc.on.clipboard")
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12))
                .help("Paste a URL from the clipboard")

                Spacer()

                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Button("Launch") {
                    playIfValid()
                }
                .buttonStyle(.borderedProminent)
                .tint(.mpvPurple)
                .keyboardShortcut(.defaultAction)
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Open this URL in MPV")
            }
        }
        .padding(20)
        .frame(width: 400)
    }

    private func playIfValid() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onPlay(trimmed)
    }
}
