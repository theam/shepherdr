import AVFoundation
import ImageIO
import Testing
@testable import ShepherdrCore

struct MediaSamplesTests {
    private func temporary(_ ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    }

    @Test func anOrientedThumbnailKeepsTheOriginalDisplaySize() async throws {
        let url = temporary("jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let bitmap = try #require(CGContext(data: nil, width: 120, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try #require(bitmap.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))

        let still = try await MediaSamples.frame(url, at: MediaTime(seconds: 5), maxSize: 40)
        #expect(still.time == .zero)
        #expect(still.width == 60 && still.height == 120)
        #expect(still.image.width == 20 && still.image.height == 40)
    }

    @Test func steppingFollowsTheActualVariableFrameDurations() async throws {
        let url = temporary("mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await variableRateMovie(url)
        func at(_ tick: Int64, step: Int = 0) async throws -> MediaFrame {
            try await MediaSamples.frame(url, at: MediaTime(value: tick, timescale: 30_000), maxSize: 64, step: step)
        }
        let frame = try await at(4_004)
        #expect(frame.width == 64 && frame.height == 128)
        #expect(frame.image.width == 32 && frame.image.height == 64)
        #expect(frame.time.cmTime == CMTime(value: 3_003, timescale: 30_000))
        #expect(try await at(6_005).time.cmTime == frame.time.cmTime)
        #expect(try await at(6_006).time.cmTime == CMTime(value: 6_006, timescale: 30_000))
        #expect(try await at(3_003, step: 1).time.cmTime == CMTime(value: 6_006, timescale: 30_000))
        #expect(try await at(6_006, step: -1).time.cmTime == frame.time.cmTime)
        #expect(try await at(0, step: -1).time.cmTime == .zero)
        #expect(try await at(12_012, step: 1).time.cmTime == CMTime(value: 9_009, timescale: 30_000))
    }

    @Test func aTrimmedTrackStepsInTheVisibleClock() async throws {
        let url = temporary("mov")
        defer { try? FileManager.default.removeItem(at: url) }
        try await variableRateMovie(url, start: 1_001)
        let frame = try await MediaSamples.frame(url, at: MediaTime(value: 4_004, timescale: 30_000), maxSize: 64)
        let next = try await MediaSamples.frame(url, at: frame.time, maxSize: 64, step: 1)
        #expect(frame.time.cmTime == CMTime(value: 2_002, timescale: 30_000))
        #expect(next.time.cmTime == CMTime(value: 5_005, timescale: 30_000))
    }

    /// Also used by the preview tests. A quarter turn and a hold of three ticks after frame three.
    func variableRateMovie(_ url: URL, start: Int64 = 0) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: 128, AVVideoHeightKey: 64
        ])
        writer.movieTimeScale = 30_000
        input.mediaTimeScale = 30_000
        input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 64, ty: 0)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        writer.add(input)
        try #require(writer.startWriting())
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: CMTime(value: start, timescale: 30_000))
        let pool = try #require(adaptor.pixelBufferPool)
        let deadline = ContinuousClock.now + .seconds(10)
        for tick in [0, 1_001, 2_002, 3_003, 6_006, 9_009] as [Int64] {
            while !input.isReadyForMoreMediaData {
                try #require(writer.status == .writing && .now < deadline)
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            try #require(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess)
            let frame = try #require(buffer)
            try #require(CVPixelBufferLockBaseAddress(frame, []) == kCVReturnSuccess)
            let bytes = try #require(CVPixelBufferGetBaseAddress(frame))
            memset(bytes, Int32(tick / 40), CVPixelBufferGetDataSize(frame))
            CVPixelBufferUnlockBaseAddress(frame, [])
            try #require(adaptor.append(frame, withPresentationTime: CMTime(value: tick, timescale: 30_000)))
        }
        writer.endSession(atSourceTime: CMTime(value: 12_012, timescale: 30_000))
        input.markAsFinished()
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }

    @Test func waveformTakesAbsolutePeaksAcrossChannelsAndBufferBoundaries() async throws {
        let url = temporary("wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100))
        buffer.frameLength = buffer.frameCapacity
        let channels = try #require(buffer.floatChannelData)
        for i in 0..<2 { channels[i].initialize(repeating: 0, count: 44_100) }
        channels[0][11_024] = 0.125
        channels[1][11_025] = -0.75
        channels[0][43_999] = -0.25
        channels[1][44_099] = 0.5
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        try AVAudioFile(forWriting: url, settings: settings).write(from: buffer)
        #expect(try await MediaSamples.waveform(url, bins: 4) == [0.125, 0.75, 0, 0.5])
        #expect(try await MediaSamples.waveform(url, bins: 1) == [0.75])
    }

    @Test func malformedAndNonlocalRequestsDoNotProducePlaceholderEvidence() async throws {
        let file = temporary("jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([1, 2, 3]).write(to: file)
        await #expect(throws: MediaProblem.self) { try await MediaSamples.frame(file, at: .zero, maxSize: 64) }
        await #expect(throws: MediaProblem.self) { try await MediaSamples.waveform(file, bins: 0) }
        let remote = try #require(URL(string: "https://example.invalid/video.mp4"))
        await #expect(throws: MediaProblem.self) { try await MediaSamples.frame(remote, at: .zero, maxSize: 64) }
        await #expect(throws: MediaProblem.self) { try await MediaSamples.waveform(remote, bins: 100) }
    }
}
