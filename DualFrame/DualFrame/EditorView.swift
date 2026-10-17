import AVKit
import SwiftUI

/// After recording: pick a hook, a subtitle style and how hard to cut pauses, then make both videos.
struct EditorView: View {
    @StateObject private var session: EditSession
    @Environment(\.dismiss) private var dismiss
    @State private var showVertical = true
    @State private var player = AVPlayer()

    init(take: Take) {
        _session = StateObject(wrappedValue: EditSession(take: take))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    preview
                    status
                    if session.phase != .done {
                        hookCard
                        captionsCard
                        cutCard
                        makeButton
                    }
                }
                .padding()
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Make it")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(session.isExporting)
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Picker("Language", selection: $session.language) {
                            ForEach(SpeechLanguage.allCases) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Label(session.language.title, systemImage: "globe")
                    }
                    .disabled(session.isBusy)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task { await session.analyze() }
        .onAppear(perform: loadPlayer)
        .onChange(of: showVertical) { _, _ in loadPlayer() }
        .onChange(of: session.phase) { _, phase in
            if phase == .done { loadPlayer() }
        }
        .onDisappear { player.pause() }
    }

    // MARK: - Preview

    private var preview: some View {
        VStack(spacing: 10) {
            Picker("Format", selection: $showVertical) {
                Text("Instagram 9:16").tag(true)
                Text("YouTube 16:9").tag(false)
            }
            .pickerStyle(.segmented)

            ZStack {
                VideoPlayer(player: player)
                if session.phase != .done { styleMock }
            }
            .aspectRatio(showVertical ? 9 / 16 : 16 / 9, contentMode: .fit)
            .frame(maxHeight: 460)
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    /// A still sample of the hook and subtitle look, drawn over the raw video.
    private var styleMock: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            ZStack {
                if session.hookOn, !session.hookText.isEmpty {
                    let hookSize = showVertical ? width * 0.11 : height * 0.12
                    Image(uiImage: TextArt.image(words: session.hookText.split(separator: " ").map(String.init),
                                                 style: session.style, hook: true,
                                                 fontSize: hookSize * 2, maxWidth: width * (showVertical ? 0.88 : 0.75) * 2))
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: width * (showVertical ? 0.88 : 0.75))
                        .position(x: width / 2, y: height * (showVertical ? 0.24 : 0.3))
                }
                if session.captionsOn {
                    let captionSize = showVertical ? width * 0.075 : height * 0.07
                    Image(uiImage: TextArt.image(words: ["Subtitles", "look", "like"], highlight: 1, style: session.style,
                                                 hook: false, fontSize: captionSize * 2,
                                                 maxWidth: width * (showVertical ? 0.86 : 0.7) * 2))
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: width * (showVertical ? 0.86 : 0.7))
                        .position(x: width / 2, y: height * (showVertical ? 0.7 : 0.86))
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func loadPlayer() {
        let url: URL
        if session.phase == .done,
           let final = session.exportedURLs.first(where: { $0.lastPathComponent.contains(showVertical ? "vertical" : "horizontal") }) {
            url = final
        } else {
            url = session.take.url(vertical: showVertical)
        }
        player.replaceCurrentItem(with: AVPlayerItem(url: url))
        if session.phase == .done { player.play() }
    }

    // MARK: - Status

    @ViewBuilder
    private var status: some View {
        switch session.phase {
        case .analyzing(let message):
            HStack(spacing: 10) {
                ProgressView()
                Text(message)
            }
            .foregroundStyle(.secondary)
        case .exporting(let progress):
            VStack(spacing: 6) {
                ProgressView(value: progress)
                Text("Making your 2 videos… \(Int(progress * 100))%").foregroundStyle(.secondary)
            }
        case .done:
            VStack(spacing: 12) {
                Label(session.savedToPhotos ? "Both videos are in your Photos" : "Your videos are ready",
                      systemImage: "checkmark.circle.fill")
                    .font(.headline)
                    .foregroundStyle(.green)
                ShareLink(items: session.exportedURLs) {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Button("Change something and make again") {
                    Task { await session.analyze() }
                }
            }
        case .failed(let message):
            Text(message).foregroundStyle(.red)
        case .ready:
            EmptyView()
        }
        if let note = session.note {
            Text(note)
                .font(.footnote)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Controls

    private var hookCard: some View {
        Card(title: "Hook", subtitle: "Big title for the first 3 seconds", isOn: $session.hookOn) {
            TextField("Type your hook", text: $session.hookText, axis: .vertical)
                .font(.title3.weight(.bold))
                .textFieldStyle(.roundedBorder)
            ForEach(session.hookIdeas, id: \.self) { idea in
                Button {
                    session.hookText = idea
                } label: {
                    HStack {
                        Text(idea).multilineTextAlignment(.leading)
                        Spacer()
                        if idea == session.hookText { Image(systemName: "checkmark") }
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
            Button {
                Task { await session.newHookIdeas() }
            } label: {
                Label(session.isWritingHooks ? "Writing…" : "More hook ideas", systemImage: "sparkles")
            }
            .disabled(session.isWritingHooks || session.words.isEmpty)
        }
        .disabled(session.isBusy)
    }

    private var captionsCard: some View {
        Card(title: "Subtitles", subtitle: session.words.isEmpty ? "No words found in this take" : "Pick a look",
             isOn: $session.captionsOn) {
            HStack(spacing: 8) {
                ForEach(CaptionStyle.allCases) { style in
                    Button {
                        session.style = style
                    } label: {
                        VStack(spacing: 6) {
                            Image(uiImage: TextArt.image(words: ["Say", "it"], highlight: 1, style: style, hook: false,
                                                         fontSize: 44, maxWidth: 300))
                                .resizable()
                                .scaledToFit()
                                .frame(height: 30)
                                .frame(maxWidth: .infinity, minHeight: 56)
                                .background(Color.gray.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8)
                                    .stroke(style == session.style ? Color.yellow : .clear, lineWidth: 3))
                            Text(style.title).font(.caption)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .disabled(session.isBusy || session.words.isEmpty)
    }

    private var cutCard: some View {
        Card(title: "Cut pauses", subtitle: "Removes silences and \"um\"s") {
            Picker("Cut pauses", selection: $session.cutMode) {
                ForEach(CutMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if session.cutMode != .off && session.phase == .ready {
                Text("Removes \(formatted(session.removedSeconds)) of \(formatted(session.duration))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(session.isBusy)
    }

    private var makeButton: some View {
        Button {
            player.pause()
            Task { await session.makeVideos() }
        } label: {
            Text("Make my 2 videos")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .tint(.red)
        .controlSize(.large)
        .disabled(session.isBusy)
    }

    private func formatted(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total < 60 ? "\(total) s" : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// A rounded panel with a title and an optional on/off switch.
private struct Card<Content: View>: View {
    let title: String
    let subtitle: String
    var isOn: Binding<Bool>?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if let isOn { Toggle("", isOn: isOn).labelsHidden() }
            }
            if isOn?.wrappedValue ?? true {
                content
            }
        }
        .padding()
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
    }
}
