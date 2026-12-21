import Accelerate
import AVFoundation
import ImageIO

/// A decoded still and its actual position on the asset's playback clock. Marks refer to
/// the full oriented display dimensions, even when the image was decoded at thumbnail size.
public struct MediaFrame: Sendable {
    public let image: CGImage
    public let time: MediaTime
    public let width: Int
    public let height: Int
}

public enum MediaSamples {
    /// Decode the frame covering the requested time, optionally stepping one sample in
    /// presentation order. Stepping stops at the ends. A still image always has time zero.
    public static func frame(_ url: URL, at time: MediaTime, maxSize: Int, step: Int = 0) async throws -> MediaFrame {
        try Task.checkCancellation()
        guard url.isFileURL, maxSize > 0, time.isValid, (-1...1).contains(step) else {
            throw MediaProblem("Invalid frame request.")
        }
        let limit = min(maxSize, 16_384)
        switch MediaKind.detect(url.path) {
        case .image: return try still(url, maxSize: limit)
        case .video: break
        default: throw MediaProblem("Choose an image or a video to inspect a frame.")
        }

        let asset = MediaFiles.avAsset(url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = tracks.first, tracks.count == 1 else {
            throw MediaProblem("Frame review needs a single video track.")
        }
        let (size, transform, range) = try await track.load(.naturalSize, .preferredTransform, .timeRange)
        guard range.duration.isNumeric, range.duration > .zero else { throw MediaProblem("Empty video track.") }
        let position = min(max(time.cmTime, range.start), range.end)
        let sample = try await sampleTime(track, at: position, step: step)
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: limit, height: limit)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let (image, actual) = try await generator.image(at: sample ?? position)
        try Task.checkCancellation()
        guard actual.isNumeric, actual >= .zero, sample.map({ actual == $0 }) ?? (actual <= position) else {
            throw MediaProblem("The decoder could not confirm the requested video frame.")
        }
        let display = CGRect(origin: .zero, size: size).applying(transform)
        guard let width = Int(exactly: display.width.rounded()), let height = Int(exactly: display.height.rounded()),
              width > 0, height > 0 else { throw MediaProblem("Invalid video dimensions.") }
        return MediaFrame(image: image, time: MediaTime(actual), width: width, height: height)
    }

    private static func still(_ url: URL, maxSize: Int) throws -> MediaFrame {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSize
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = info[kCGImagePropertyPixelHeight] as? Int, height > 0,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw MediaProblem("Could not decode this image.")
        }
        try Task.checkCancellation()
        let rotated = (5...8).contains(info[kCGImagePropertyOrientation] as? Int ?? 1)
        return MediaFrame(image: image, time: .zero, width: rotated ? height : width, height: rotated ? width : height)
    }

    /// A cursor traverses raw samples. Even a normal H.264 file can have an edit shifting
    /// the first sample away from zero. Map both ways before asking the player for a still.
    private static func sampleTime(_ track: AVAssetTrack, at time: CMTime, step: Int) async throws -> CMTime? {
        let (available, segments) = try await track.load(.canProvideSampleCursors, .segments)
        guard available, !segments.isEmpty else {
            guard step == 0 else { throw MediaProblem("Frame stepping is unavailable for this format.") }
            return nil
        }
        let edits = segments.filter { !$0.isEmpty }.map(\.timeMapping)
        guard let index = edits.lastIndex(where: { $0.target.start <= time }) ?? edits.indices.first else {
            throw MediaProblem("No picture at this position.")
        }
        var edit = edits[index]
        guard time < edit.target.end || index == edits.endIndex - 1 else {
            throw MediaProblem("No picture in this gap.")
        }
        var cursor = try locate(track, at: time, in: edit)
        if step == -1 {
            if cursor.presentationTimeStamp > edit.source.start {
                cursor.stepInPresentationOrder(byCount: -1)
            } else if index > 0 {
                edit = edits[index - 1]
                cursor = try locate(track, at: edit.target.end, in: edit)
            }
        } else if step == 1 {
            let moved = cursor.stepInPresentationOrder(byCount: 1)
            if moved == 0 || cursor.presentationTimeStamp >= edit.source.end {
                if index + 1 < edits.count {
                    edit = edits[index + 1]
                    cursor = try locate(track, at: edit.target.start, in: edit)
                } else if moved != 0 {
                    cursor.stepInPresentationOrder(byCount: -1)
                }
            }
        }
        let chosen = cursor.presentationTimeStamp
        // A timestamp alone cannot uniquely identify samples tied at that timestamp.
        if cursor.stepInPresentationOrder(byCount: -1) != 0 {
            guard cursor.presentationTimeStamp < chosen else { throw MediaProblem("Ambiguous frame timestamp.") }
            cursor.stepInPresentationOrder(byCount: 1)
        }
        if cursor.stepInPresentationOrder(byCount: 1) != 0, cursor.presentationTimeStamp <= chosen {
            throw MediaProblem("Ambiguous frame timestamp.")
        }
        let result = CMTimeMapTimeFromRangeToRange(max(chosen, edit.source.start), fromRange: edit.source, toRange: edit.target)
        guard result.isNumeric, result < edit.target.end else { throw MediaProblem("Invalid video sample time.") }
        return result
    }

    private static func locate(_ track: AVAssetTrack, at time: CMTime, in edit: CMTimeMapping) throws -> AVSampleCursor {
        let requested = max(edit.target.start, min(time, edit.target.end))
        let media = CMTimeMapTimeFromRangeToRange(requested, fromRange: edit.target, toRange: edit.source)
        guard media.isNumeric, let cursor = track.makeSampleCursor(presentationTimeStamp: media) else {
            throw MediaProblem("Could not locate the video sample.")
        }
        // The end boundary is exclusive. A preceding partial frame can start before this edit.
        if cursor.presentationTimeStamp >= edit.source.end { cursor.stepInPresentationOrder(byCount: -1) }
        return cursor
    }

    /// Peak magnitude across all channels of the first audio track, on the asset's clock.
    /// Only the bins and the decoder's current PCM buffer need to be resident.
    public static func waveform(_ url: URL, bins: Int) async throws -> [Float] {
        try Task.checkCancellation()
        guard url.isFileURL, (1...1_000_000).contains(bins) else { throw MediaProblem("Invalid waveform request.") }
        let asset = MediaFiles.avAsset(url)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw MediaProblem("No audio track to inspect.")
        }
        let duration = try await asset.load(.duration)
        guard duration.isNumeric, duration > .zero, MediaTime(duration).isValid else {
            throw MediaProblem("Invalid audio duration.")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MediaProblem("Unsupported audio format.") }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaProblem("Could not start decoding audio.") }
        defer { if reader.status == .reading { reader.cancelReading() } }
        var peaks = [Float](repeating: 0, count: bins)
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard sample.numSamples > 0 else { continue }
            try collect(sample, duration: duration, peaks: &peaks)
        }
        guard reader.status == .completed else { throw reader.error ?? MediaProblem("Could not finish decoding audio.") }
        return peaks
    }

    private static func collect(_ sample: CMSampleBuffer, duration: CMTime, peaks: inout [Float]) throws {
        guard let rate = sample.formatDescription?.audioStreamBasicDescription?.mSampleRate,
              let scale = Int32(exactly: rate), (1...768_000).contains(scale), sample.presentationTimeStamp.isNumeric else {
            throw MediaProblem("Invalid audio sample timing.")
        }
        let count = peaks.count
        let total = Int(duration.convertScale(scale, method: .roundHalfAwayFromZero).value)
        let start = Int(sample.presentationTimeStamp.convertScale(scale, method: .roundHalfAwayFromZero).value)
        guard total > 0, start < total, start > -sample.numSamples else { return }
        try sample.withAudioBufferList { buffers, _ in
            guard buffers.count == 1, let samples = buffers[0].mData?.assumingMemoryBound(to: Float.self) else {
                throw MediaProblem("Missing decoded audio.")
            }
            let channels = Int(buffers[0].mNumberChannels)
            guard channels > 0, Int(buffers[0].mDataByteSize) / 4 / channels >= sample.numSamples else {
                throw MediaProblem("Truncated audio buffer.")
            }
            var frame = max(start, 0)
            let end = min(start + sample.numSamples, total)
            while frame < end {
                let bin = frame * count / total
                let next = min(end, ((bin + 1) * total + count - 1) / count)
                var peak: Float = 0
                vDSP_maxmgv(samples + (frame - start) * channels, 1, &peak, vDSP_Length((next - frame) * channels))
                if peak.isFinite { peaks[bin] = min(1, max(peaks[bin], peak)) }
                frame = next
            }
        }
    }
}
