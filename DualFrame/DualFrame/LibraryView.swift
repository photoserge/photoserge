import SwiftUI

/// All takes kept in the app. Tap one to edit it again.
struct LibraryView: View {
    @StateObject private var store = TakeStore()
    @Environment(\.dismiss) private var dismiss
    @State private var editing: Take?

    var body: some View {
        NavigationStack {
            Group {
                if store.takes.isEmpty {
                    ContentUnavailableView("No takes yet", systemImage: "video",
                                           description: Text("Record something and it shows up here."))
                } else {
                    List {
                        ForEach(store.takes) { take in
                            Button { editing = take } label: { TakeRow(take: take) }
                        }
                        .onDelete { offsets in
                            offsets.map { store.takes[$0] }.forEach(store.delete)
                        }
                    }
                }
            }
            .navigationTitle("Takes")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
        .fullScreenCover(item: $editing, onDismiss: store.reload) { take in
            EditorView(take: take)
        }
    }
}

private struct TakeRow: View {
    let take: Take
    @State private var thumbnail: UIImage?
    @State private var duration: Double = 0

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    Color.gray.opacity(0.3)
                }
            }
            .frame(width: 54, height: 96)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(take.date.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                Text(String(format: "%d:%02d", Int(duration) / 60, Int(duration) % 60))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .task {
            thumbnail = await TakeStore.thumbnail(for: take)
            duration = await TakeStore.duration(of: take.verticalURL)
        }
    }
}
