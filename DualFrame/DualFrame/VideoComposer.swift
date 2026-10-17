import AVFoundation
import UIKit

/// Builds the finished video: pauses cut out, subtitles and hook burned in.
enum VideoComposer {
    enum ComposerError: LocalizedError {
        case noVideo
        case exportFailed(String)

        var errorDescription: String? {
            switch self {
            case .noVideo: "This take has no video."
            case .exportFailed(let reason): "Could not make the video: \(reason)"
            }
        }
    }

    static func export(source: URL, keep: [ClosedRange<Double>], words: [Word], captions: Bool,
                       hook: String?, style: CaptionStyle, to output: URL,
                       progress: @escaping (Float) -> Void) async throws {
        let asset = AVURLAsset(url: source)
        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else { throw ComposerError.noVideo }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let assetDuration = try await asset.load(.duration)

        // 1. Put the kept parts back to back.
        let composition = AVMutableComposition()
        guard let compositionVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw ComposerError.noVideo
        }
        let compositionAudio = audioTrack == nil ? nil
            : composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)

        let audioParameters = compositionAudio.map { AVMutableAudioMixInputParameters(track: $0) }
        let fade = CMTime(seconds: 0.02, preferredTimescale: 600)
        var cursor = CMTime.zero
        for range in keep {
            let start = CMTime(seconds: range.lowerBound, preferredTimescale: 600)
            let end = CMTimeMinimum(CMTime(seconds: range.upperBound, preferredTimescale: 600), assetDuration)
            guard end > start else { continue }
            let timeRange = CMTimeRange(start: start, end: end)
            try compositionVideo.insertTimeRange(timeRange, of: videoTrack, at: cursor)
            if let audioTrack, let compositionAudio {
                try compositionAudio.insertTimeRange(timeRange, of: audioTrack, at: cursor)
                // Very short fades at each cut so jump cuts don't click.
                if keep.count > 1, timeRange.duration > fade + fade {
                    audioParameters?.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1,
                                                   timeRange: CMTimeRange(start: cursor, duration: fade))
                    audioParameters?.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0,
                                                   timeRange: CMTimeRange(start: cursor + timeRange.duration - fade, duration: fade))
                }
            }
            cursor = cursor + timeRange.duration
        }
        guard cursor > .zero else { throw ComposerError.noVideo }

        // 2. Turn the video upright (the files store their rotation as metadata).
        let rotated = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let renderSize = CGSize(width: abs(rotated.width).rounded(), height: abs(rotated.height).rounded())
        let upright = preferredTransform.concatenating(CGAffineTransform(translationX: -rotated.minX, y: -rotated.minY))

        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compositionVideo)
        layerInstruction.setTransform(upright, at: .zero)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: cursor)
        instruction.layerInstructions = [layerInstruction]

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: 30)
        videoComposition.instructions = [instruction]

        // 3. Subtitles and hook on top.
        let chunks = captions ? Overlay.chunks(words: words, keep: keep, vertical: renderSize.height > renderSize.width) : []
        let hasHook = !(hook ?? "").trimmingCharacters(in: .whitespaces).isEmpty
        if !chunks.isEmpty || hasHook {
            let frame = CGRect(origin: .zero, size: renderSize)
            let parent = CALayer()
            parent.frame = frame
            let videoLayer = CALayer()
            videoLayer.frame = frame
            parent.addSublayer(videoLayer)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            parent.addSublayer(Overlay.layer(chunks: chunks, hook: hook, style: style, renderSize: renderSize))
            CATransaction.commit()
            videoComposition.animationTool = AVVideoCompositionCoreAnimationTool(postProcessingAsVideoLayer: videoLayer, in: parent)
        }

        // 4. Export.
        try? FileManager.default.removeItem(at: output)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHEVCHighestQuality) else {
            throw ComposerError.exportFailed("export not supported")
        }
        export.videoComposition = videoComposition
        if let audioParameters {
            let mix = AVMutableAudioMix()
            mix.inputParameters = [audioParameters]
            export.audioMix = mix
        }
        export.outputURL = output
        export.outputFileType = .mov
        export.shouldOptimizeForNetworkUse = true

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 0.2)
        timer.setEventHandler { progress(export.progress) }
        timer.resume()
        await withCheckedContinuation { continuation in
            export.exportAsynchronously { continuation.resume() }
        }
        timer.cancel()

        guard export.status == .completed else {
            throw ComposerError.exportFailed(export.error?.localizedDescription ?? "unknown error")
        }
        progress(1)
    }
}
