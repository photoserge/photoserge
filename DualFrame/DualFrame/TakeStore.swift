import AVFoundation
import Combine
import UIKit

/// One recording: a horizontal file and a vertical file in their own folder.
struct Take: Identifiable, Hashable {
    let folder: URL
    let date: Date

    var id: String { folder.lastPathComponent }
    var horizontalURL: URL { folder.appendingPathComponent("horizontal.mov") }
    var verticalURL: URL { folder.appendingPathComponent("vertical.mov") }
    /// Saved transcript, so opening a take a second time is instant.
    var wordsURL: URL { folder.appendingPathComponent("words.json") }

    func url(vertical: Bool) -> URL { vertical ? verticalURL : horizontalURL }
}

/// Keeps takes in the app's Documents folder until you delete them.
final class TakeStore: ObservableObject {
    @Published private(set) var takes: [Take] = []

    static let root: URL = {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = documents.appendingPathComponent("Takes", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    init() { reload() }

    func reload() {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: Self.root, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles])) ?? []
        takes = folders
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("horizontal.mov").path)
                || FileManager.default.fileExists(atPath: $0.appendingPathComponent("vertical.mov").path) }
            .map { folder in
                let date = (try? folder.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                return Take(folder: folder, date: date)
            }
            .sorted { $0.date > $1.date }
    }

    static func newTakeFolder() -> URL {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let folder = root.appendingPathComponent("Take-\(formatter.string(from: Date()))", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func delete(_ take: Take) {
        try? FileManager.default.removeItem(at: take.folder)
        reload()
    }

    static func thumbnail(for take: Take) async -> UIImage? {
        let asset = AVURLAsset(url: take.verticalURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        guard let result = try? await generator.image(at: CMTime(seconds: 0.5, preferredTimescale: 600)) else { return nil }
        return UIImage(cgImage: result.image)
    }

    static func duration(of url: URL) async -> Double {
        let duration = try? await AVURLAsset(url: url).load(.duration)
        return duration.map(CMTimeGetSeconds) ?? 0
    }
}
