import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

final class LauncherViewModel: ObservableObject {
    @Published var isShowingURLSheet: Bool = false
    @Published var inputURL: String = ""
    @Published var isTargeted: Bool = false
    
    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.title = "Select Media File for MPV"
        panel.prompt = "Open in MPV"
        
        if panel.runModal() == .OK, let url = panel.url {
            MPVProcessManager.launch(target: url.path)
            exit(0)
        }
    }
    
    func checkClipboardForURL() {
        if let clipboardString = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           clipboardString.hasPrefix("http://") || clipboardString.hasPrefix("https://") || clipboardString.hasPrefix("rtmp://") || clipboardString.hasPrefix("ytdl://") {
            inputURL = clipboardString
        }
    }
    
    func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            if let url = url {
                DispatchQueue.main.async {
                    let target = url.isFileURL ? url.path : url.absoluteString
                    MPVProcessManager.launch(target: target)
                    exit(0)
                }
            }
        }
        return true
    }
}

struct ContentView: View {
    @StateObject private var viewModel = LauncherViewModel()

    var body: some View {
        VStack(spacing: 14) {
            // 1. Open File Button (Top)
            Button(action: viewModel.openFilePicker) {
                Label("Open File...", systemImage: "folder.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(.indigo)
            .controlSize(.large)

            // 2. Open URL Button (Middle)
            Button(action: {
                viewModel.isShowingURLSheet = true
                viewModel.checkClipboardForURL()
            }) {
                Label("Open URL...", systemImage: "link")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            // 3. Drop Zone with Icon (Bottom)
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        viewModel.isTargeted ? Color.indigo : Color.secondary.opacity(0.3),
                        style: StrokeStyle(lineWidth: viewModel.isTargeted ? 2.5 : 1.5, dash: [6, 5])
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(viewModel.isTargeted ? Color.indigo.opacity(0.15) : Color.primary.opacity(0.03))
                    )

                Image(systemName: viewModel.isTargeted ? "arrow.down.circle.fill" : "arrow.down.doc")
                    .font(.system(size: 32, weight: .medium))
                    .foregroundColor(viewModel.isTargeted ? .indigo : .secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onDrop(of: [.fileURL, .url], isTargeted: $viewModel.isTargeted) { providers in
                viewModel.handleDrop(providers: providers)
            }
        }
        .padding(20)
        .frame(width: 340, height: 250)
        .sheet(isPresented: $viewModel.isShowingURLSheet) {
            URLInputSheet(
                urlText: $viewModel.inputURL,
                onPlay: { urlString in
                    viewModel.isShowingURLSheet = false
                    MPVProcessManager.launch(target: urlString)
                    exit(0)
                },
                onCancel: {
                    viewModel.isShowingURLSheet = false
                }
            )
        }
        .onAppear {
            if AppDelegate.isSilentLaunch {
                NSApp.windows.forEach { $0.orderOut(nil) }
                exit(0)
            }
        }
    }
}

// MARK: - Modal URL Input Sheet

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
                Button("Paste Clipboard") {
                    if let string = NSPasteboard.general.string(forType: .string) {
                        urlText = string.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 12))

                Spacer()

                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Button("Launch") {
                    playIfValid()
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .keyboardShortcut(.defaultAction)
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func playIfValid() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onPlay(trimmed)
    }
}
