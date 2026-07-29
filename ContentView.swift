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
final class DropAccumulator {
    static let missingErrorDescription =
        "No additional error information was provided for the unreadable dropped item."

    private var targets: [String?]
    private var remainingCount: Int
    private var firstErrorDescription: String?

    init(count: Int) {
        targets = Array(repeating: nil, count: count)
        remainingCount = count
    }

    func record(
        target: String?,
        errorDescription: String?,
        at index: Int
    ) -> (targets: [String], errorDescription: String?)? {
        targets[index] = target
        if target == nil,
           firstErrorDescription == nil,
           let errorDescription,
           !errorDescription.trimmingCharacters(
                in: .whitespacesAndNewlines
           ).isEmpty {
            firstErrorDescription = errorDescription
        }

        remainingCount -= 1
        guard remainingCount == 0 else { return nil }

        let loadedTargets = targets.compactMap { $0 }
        let dropErrorDescription = loadedTargets.count == targets.count
            ? nil
            : firstErrorDescription ?? Self.missingErrorDescription
        return (loadedTargets, dropErrorDescription)
    }
}

enum DropTargetLoader {
    // NSItemProvider predates Swift's Sendable annotations even though its
    // loading API invokes @Sendable callbacks. Keep that bridge local here.
    private struct SendableProvider: @unchecked Sendable {
        let value: NSItemProvider
    }

    static func loadTarget(
        from provider: NSItemProvider,
        completion: @escaping @Sendable (String?, String?) -> Void
    ) {
        let sendableProvider = SendableProvider(value: provider)

        _ = sendableProvider.value.loadObject(
            ofClass: URL.self
        ) { url, urlError in
            if let url {
                completion(
                    url.isFileURL ? url.path : url.absoluteString,
                    nil
                )
                return
            }

            guard sendableProvider.value.hasItemConformingToTypeIdentifier(
                UTType.plainText.identifier
            ) else {
                completion(nil, urlError?.localizedDescription)
                return
            }

            _ = sendableProvider.value.loadObject(ofClass: NSString.self) {
                string,
                textError in
                completion(
                    string.map(String.init),
                    (textError ?? urlError)?.localizedDescription
                )
            }
        }
    }
}

@MainActor
final class LauncherViewModel: ObservableObject {
    struct Dependencies {
        typealias Launch = @MainActor (
            [MPVProcessManager.ValidatedTarget],
            Bool,
            @MainActor @escaping @Sendable () -> Void,
            @MainActor @escaping @Sendable (MPVLaunchFailure) -> Void
        ) -> (any MPVLaunchSessionControlling)?

        var validatedTarget: @MainActor (String) -> Result<
            MPVProcessManager.ValidatedTarget,
            MPVLaunchFailure
        >
        var launch: Launch
        var lastLaunchTargets: @MainActor () -> [String]
        var canReopenLastLaunch: @MainActor () -> Bool
        var clearLastLaunch: @MainActor () -> Void
        var terminateApplication: @MainActor () -> Void
        var activateApplication: @MainActor () -> Void

        static var live: Self {
            Self(
                validatedTarget: MPVProcessManager.validatedTarget,
                launch: { targets, remember, onReady, onFailure in
                    MPVProcessManager.launch(
                        validatedTargets: targets,
                        remember: remember,
                        onReady: onReady,
                        onFailure: onFailure
                    )
                },
                lastLaunchTargets: { MPVProcessManager.lastLaunchTargets },
                canReopenLastLaunch: {
                    MPVProcessManager.canReopenLastLaunch
                },
                clearLastLaunch: MPVProcessManager.clearLastLaunch,
                terminateApplication: { NSApp.terminate(nil) },
                activateApplication: {
                    NSApp.activate(ignoringOtherApps: true)
                }
            )
        }
    }

    private struct PendingPartialLaunch {
        let targets: [MPVProcessManager.ValidatedTarget]
        let remember: Bool
    }

    enum LaunchState {
        case idle
        case loading(targets: [String], description: String)
        case failure(
            targets: [String],
            description: String,
            error: MPVLaunchFailure
        )
    }

    @Published var isShowingURLSheet = false
    @Published var inputURL = ""
    @Published var isTargeted = false
    @Published var canReopenLastLaunch: Bool
    @Published var isShowingConfigCreationAlert = false
    @Published var isShowingConfigDirectoryError = false
    @Published var isShowingPartialValidationAlert = false
    @Published private(set) var configDirectoryErrorMessage = ""
    @Published private(set) var partialValidationMessage = ""
    @Published private(set) var launchState: LaunchState = .idle

    private let dependencies: Dependencies
    private var launchSession: (any MPVLaunchSessionControlling)?
    private var pendingPartialLaunch: PendingPartialLaunch?

    init(dependencies: Dependencies = .live) {
        self.dependencies = dependencies
        canReopenLastLaunch = dependencies.canReopenLastLaunch()
    }

    func launch(_ target: String, remember: Bool = true) {
        launch([target], remember: remember)
    }

    func launchURL(_ target: String, remember: Bool = true) {
        launch(
            MPVProcessManager.normalizedWebURLInput(target),
            remember: remember
        )
    }

    func launch(_ targets: [String], remember: Bool = true) {
        cancelActiveLaunch()
        clearPendingPartialLaunch()
        isShowingURLSheet = false
        launchState = .idle

        var validTargets: [MPVProcessManager.ValidatedTarget] = []
        var skippedItems: [(target: String, failure: MPVLaunchFailure)] = []

        for target in targets {
            switch dependencies.validatedTarget(target) {
            case .success(let validTarget):
                validTargets.append(validTarget)
            case .failure(let failure):
                skippedItems.append((target, failure))
            }
        }

        if !validTargets.isEmpty, !skippedItems.isEmpty {
            pendingPartialLaunch = PendingPartialLaunch(
                targets: validTargets,
                remember: remember
            )
            partialValidationMessage = partialValidationDescription(
                skippedItems: skippedItems,
                validCount: validTargets.count
            )
            isShowingPartialValidationAlert = true
            return
        }

        guard !validTargets.isEmpty else {
            let failure = skippedItems.first?.failure ?? MPVLaunchFailure(
                title: "Nothing to Open",
                message: "Choose one or more media files.",
                details: nil
            )
            launchState = .failure(
                targets: targets,
                description: targets.count == 1 ? targets[0] : "\(targets.count) items",
                error: failure
            )
            return
        }

        startLaunch(validTargets, remember: remember)
    }

    func openRemainingItems() {
        guard let pendingPartialLaunch else { return }
        clearPendingPartialLaunch()
        startLaunch(
            pendingPartialLaunch.targets,
            remember: pendingPartialLaunch.remember
        )
    }

    func cancelPartialLaunch() {
        clearPendingPartialLaunch()
    }

    private func startLaunch(
        _ targets: [MPVProcessManager.ValidatedTarget],
        remember: Bool
    ) {
        let retryTargets = targets.map(\.original)
        let displayTarget = displayDescription(for: targets)
        isShowingURLSheet = false
        launchState = .loading(
            targets: retryTargets,
            description: displayTarget
        )

        launchSession = dependencies.launch(
            targets,
            remember,
            { [weak self] in
                self?.launchSession = nil
                self?.dependencies.terminateApplication()
            },
            { [weak self] failure in
                guard let self else { return }
                self.launchSession = nil
                self.launchState = .failure(
                    targets: retryTargets,
                    description: displayTarget,
                    error: failure
                )
                self.canReopenLastLaunch =
                    self.dependencies.canReopenLastLaunch()
                self.dependencies.activateApplication()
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
        guard case .failure(let targets, _, _) = launchState,
              !targets.isEmpty else {
            return
        }
        launch(targets)
    }

    func dismissFailure() {
        launchState = .idle
    }

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.title = "Select Files or Folders for MPV"
        panel.prompt = "Open in MPV"

        if panel.runModal() == .OK, !panel.urls.isEmpty {
            launch(panel.urls.map(\.path))
        }
    }

    func launchURLFromClipboard() {
        let target = NSPasteboard.general
            .string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard let target, !target.isEmpty else {
            launchState = .failure(
                targets: [],
                description: "Clipboard",
                error: MPVLaunchFailure(
                    title: "No URL on Clipboard",
                    message: "Copy a URL, then try the clipboard button again.",
                    details: nil
                )
            )
            return
        }

        launchURL(target)
    }

    func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }

        let providerCount = providers.count
        let accumulator = DropAccumulator(count: providerCount)

        for (index, provider) in providers.enumerated() {
            DropTargetLoader.loadTarget(from: provider) {
                [weak self] target, errorDescription in
                DispatchQueue.main.async {
                    guard let self else { return }
                    guard let result = accumulator.record(
                        target: target,
                        errorDescription: errorDescription,
                        at: index
                    ) else {
                        return
                    }

                    if result.targets.count == providerCount {
                        self.launch(result.targets)
                    } else {
                        self.launchState = .failure(
                            targets: [],
                            description: "Dropped items",
                            error: MPVLaunchFailure(
                                title: "Couldn’t Read Dropped Items",
                                message: "MPV Launcher couldn’t obtain every file, URL, or text item from that drop.",
                                details: result.errorDescription
                            )
                        )
                    }
                }
            }
        }
        return true
    }

    func reopenLastLaunch() {
        let targets = dependencies.lastLaunchTargets()
        guard !targets.isEmpty else {
            canReopenLastLaunch = false
            return
        }
        launch(targets, remember: false)
    }

    func clearLastLaunch() {
        dependencies.clearLastLaunch()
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

    private func clearPendingPartialLaunch() {
        pendingPartialLaunch = nil
        partialValidationMessage = ""
        isShowingPartialValidationAlert = false
    }

    private func partialValidationDescription(
        skippedItems: [(target: String, failure: MPVLaunchFailure)],
        validCount: Int
    ) -> String {
        let maximumListedItems = 5
        var lines = skippedItems.prefix(maximumListedItems).map { item in
            "• \(displayName(for: item.target)): \(item.failure.message)"
        }

        if skippedItems.count > maximumListedItems {
            let remainingCount = skippedItems.count - maximumListedItems
            let remainingWord = remainingCount == 1 ? "item" : "items"
            lines.append(
                "• \(remainingCount) more \(remainingWord)"
            )
        }

        let skippedWord = skippedItems.count == 1 ? "item" : "items"
        let itemWord = validCount == 1 ? "item" : "items"
        return """
        \(skippedItems.count) \(skippedWord) can’t be opened and will be skipped:

        \(lines.joined(separator: "\n"))

        Open the remaining \(validCount) \(itemWord)?
        """
    }

    private func displayName(for target: String) -> String {
        let normalized = MPVProcessManager.normalizedTarget(target)
        if normalized.hasPrefix("/")
            || normalized.hasPrefix("./")
            || normalized.hasPrefix("../") {
            return URL(fileURLWithPath: normalized).lastPathComponent
        }
        return normalized
    }

    private func displayDescription(
        for targets: [MPVProcessManager.ValidatedTarget]
    ) -> String {
        if targets.count == 1, let target = targets.first {
            return target.resolved
        }

        let names = targets.map(\.displayName)
        return "\(targets.count) items:\n\(names.joined(separator: "\n"))"
    }
}

struct ContentView: View {
    @ObservedObject var viewModel: LauncherViewModel

    var body: some View {
        Group {
            switch viewModel.launchState {
            case .idle:
                launcherContent
            case .loading(_, let description):
                LoadingView(target: description, onCancel: viewModel.cancelLaunch)
            case .failure(let targets, _, let error):
                LaunchFailureView(
                    error: error,
                    onRetry: targets.isEmpty
                        ? nil
                        : { viewModel.retryLaunch() },
                    onBack: viewModel.dismissFailure
                )
            }
        }
        .frame(width: 340, height: 338)
        .alert(
            "Some Items Can’t Be Opened",
            isPresented: $viewModel.isShowingPartialValidationAlert
        ) {
            Button("Cancel", role: .cancel, action: viewModel.cancelPartialLaunch)
            Button("Open Remaining", action: viewModel.openRemainingItems)
        } message: {
            Text(viewModel.partialValidationMessage)
        }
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
            .help("Choose one or more files or folders to open in MPV")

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
            .onDrop(
                of: [.fileURL, .url, .plainText],
                isTargeted: $viewModel.isTargeted
            ) { providers in
                viewModel.handleDrop(providers: providers)
            }
            .help("Drop files, URLs, or URL text to open them in MPV")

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
                    viewModel.launchURL(target)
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
    let onRetry: (() -> Void)?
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
                    .buttonStyle(.borderedProminent)
                    .tint(.mpvPurple)
                    .keyboardShortcut(.defaultAction)

                if let onRetry {
                    Button("Retry", action: onRetry)
                }
            }
        }
        .padding(22)
        .onExitCommand(perform: onBack)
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

            VStack(alignment: .leading, spacing: 5) {
                TextField("example.com/video", text: $urlText)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))
                    .onSubmit {
                        playIfValid()
                    }

                Text("You can leave off https:// — it will be added automatically.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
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
