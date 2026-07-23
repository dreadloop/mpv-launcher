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
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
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
                    NSApp.terminate(nil)
                }
            }
        }
        return true
    }
}

struct ContentView: View {
    @StateObject private var viewModel = LauncherViewModel()

    var body: some View {
        VStack(spacing: 24) {
            // Header Section
            VStack(spacing: 8) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [.purple.opacity(0.8), .indigo.opacity(0.9), .blue.opacity(0.8)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 64, height: 64)
                        .shadow(color: .indigo.opacity(0.5), radius: 12, x: 0, y: 6)

                    Image(systemName: "play.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundColor(.white)
                        .offset(x: 2)
                }

                Text("MPV Launcher")
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .foregroundColor(.primary)

                Text("Select a media file or URL to launch in mpv")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(.secondary)
            }
            .padding(.top, 16)

            // Drag and Drop Zone
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(
                        viewModel.isTargeted ? Color.indigo : Color.secondary.opacity(0.3),
                        style: StrokeStyle(lineWidth: viewModel.isTargeted ? 2.5 : 1.5, dash: [8, 6])
                    )
                    .background(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(viewModel.isTargeted ? Color.indigo.opacity(0.12) : Color.primary.opacity(0.03))
                    )

                VStack(spacing: 12) {
                    Image(systemName: viewModel.isTargeted ? "arrow.down.circle.fill" : "arrow.down.doc")
                        .font(.system(size: 32, weight: .medium))
                        .foregroundColor(viewModel.isTargeted ? .indigo : .secondary)

                    VStack(spacing: 4) {
                        Text(viewModel.isTargeted ? "Drop media file here" : "Drag and drop video or audio file here")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(viewModel.isTargeted ? .indigo : .primary)

                        Text("Supports MP4, MKV, AVI, MOV, MP3, FLAC, and more")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(24)
            }
            .frame(height: 140)
            .onDrop(of: [.fileURL, .url], isTargeted: $viewModel.isTargeted) { providers in
                viewModel.handleDrop(providers: providers)
            }

            // Action Buttons
            HStack(spacing: 16) {
                Button(action: viewModel.openFilePicker) {
                    Label("Open File...", systemImage: "folder.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .controlSize(.large)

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
            }
            .padding(.bottom, 8)
        }
        .padding(28)
        .frame(width: 460, height: 380)
        .sheet(isPresented: $viewModel.isShowingURLSheet) {
            URLInputSheet(
                urlText: $viewModel.inputURL,
                onPlay: { urlString in
                    viewModel.isShowingURLSheet = false
                    MPVProcessManager.launch(target: urlString)
                    DispatchQueue.main.async {
                        NSApp.terminate(nil)
                    }
                },
                onCancel: {
                    viewModel.isShowingURLSheet = false
                }
            )
        }
        .onAppear {
            if AppDelegate.isSilentLaunch {
                NSApp.windows.forEach { $0.orderOut(nil) }
                NSApp.terminate(nil)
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
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Image(systemName: "link.circle.fill")
                    .font(.system(size: 24))
                    .foregroundColor(.indigo)
                Text("Open URL in MPV")
                    .font(.system(size: 18, weight: .bold))
            }

            Text("Enter a video or audio stream URL (YouTube, HLS, direct link):")
                .font(.system(size: 12))
                .foregroundColor(.secondary)

            TextField("https://www.youtube.com/watch?v=...", text: $urlText)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 13, design: .monospaced))
                .onSubmit {
                    playIfValid()
                }

            HStack {
                Button("Paste from Clipboard") {
                    if let string = NSPasteboard.general.string(forType: .string) {
                        urlText = string.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                }
                .buttonStyle(.link)
                .font(.system(size: 12))

                Spacer()

                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)

                Button("Launch MPV") {
                    playIfValid()
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .keyboardShortcut(.defaultAction)
                .disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    private func playIfValid() {
        let trimmed = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onPlay(trimmed)
    }
}
