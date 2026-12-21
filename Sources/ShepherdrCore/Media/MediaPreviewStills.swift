import AVFoundation
import CoreText

/// One intra-coded frame per still or gap, with the next timestamp setting its hold.
/// A separate picture track covers this strip whenever a real clip is playing.
struct PreviewStill: Sendable {
    static let size = CGSize(width: 1280, height: 720)
    static let frameDuration = CMTime(value: 1, timescale: 30)
    let range: CMTimeRange
    let label: String
    let image: URL?
    let card: String?

    static func write(_ stills: [Self], until end: CMTime, to url: URL) async throws -> [Self] {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Tag the source as well as the composition. On macOS 15 the MP4
        // exporter can inherit an untagged JPEG track's NTSC interpretation.
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ])
        // A multiple of 30 keeps the last sample on the output grid. At 24,000 ticks/s
        // even a single 24-hour hold fits the writer's sample-duration field.
        writer.movieTimeScale = 24_000
        input.mediaTimeScale = writer.movieTimeScale
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        guard writer.canAdd(input) else { throw MediaProblem("Cannot create the stills track.") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? MediaProblem("Cannot start the stills track.") }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        guard let pool = pixels.pixelBufferPool else { throw MediaProblem("Cannot allocate preview pixels.") }
        func append(_ buffer: CVPixelBuffer, at time: CMTime) async throws {
            try Task.checkCancellation()
            let deadline = ContinuousClock.now + .seconds(10)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, .now < deadline else {
                    throw writer.error ?? MediaProblem("The stills encoder stopped responding.")
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard pixels.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? MediaProblem("Cannot encode a preview frame.")
            }
        }
        var unreadable: [Self] = []
        for (index, still) in stills.enumerated() {
            try Task.checkCancellation()
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
                throw MediaProblem("Cannot allocate a preview frame.")
            }
            var photo: CGImage?
            if let image = still.image {
                photo = try? await MediaSamples.frame(image, at: .zero, maxSize: Int(size.width)).image
                if photo == nil { unreadable.append(still) }
            }
            try still.draw(photo, into: buffer)
            let start: CMTime = index == 0 ? .zero : still.range.start
            try await append(buffer, at: start)
            if index == stills.count - 1 {
                // AVAssetExportSession can stop one frame after the last source timestamp,
                // cutting a long final hold short. Repeat its pixels at the last output frame.
                let last = end - frameDuration
                if last > start { try await append(buffer, at: last) }
                try await append(buffer, at: end)
            }
        }
        writer.endSession(atSourceTime: end)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MediaProblem("Cannot finish the stills track.") }
        return unreadable
    }

    private func draw(_ photo: CGImage?, into buffer: CVPixelBuffer) throws {
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
            throw MediaProblem("Cannot access preview pixels.")
        }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let size = Self.size
        guard let space = CGColorSpace(name: CGColorSpace.itur_709),
              let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(size.width),
                                     height: Int(size.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                     space: space,
                                     bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { throw MediaProblem("Cannot draw the stills track.") }
        let bounds = CGRect(origin: .zero, size: size)
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(bounds)
        if let photo {
            let rect = AVMakeRect(aspectRatio: CGSize(width: photo.width, height: photo.height), insideRect: bounds)
            context.draw(photo, in: rect)
            return
        }
        if let card {
            try drawCard(card, in: context, bounds: bounds)
            return
        }
        let text = NSAttributedString(string: label, attributes: [
            .init(kCTFontAttributeName as String): CTFontCreateWithName("Menlo" as CFString, 26, nil),
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 0.7, alpha: 1)
        ])
        let line = CTLineCreateWithAttributedString(text)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        context.textPosition = CGPoint(x: (size.width - width) / 2, y: size.height / 2)
        CTLineDraw(line, context)
    }

    /// The speaker's title and notes are private. Only explicit card text goes to the room.
    private func drawCard(_ text: String, in ctx: CGContext, bounds: CGRect) throws {
        let copy = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !copy.isEmpty else { return }
        ctx.setFillColor(red: 0.045, green: 0.055, blue: 0.085, alpha: 1)
        ctx.fill(bounds)
        let ink = CGColor(red: 0.96, green: 0.96, blue: 0.94, alpha: 1)
        let accent = CGColor(red: 0.79, green: 0.98, blue: 0.43, alpha: 1)
        let maxWidth = bounds.width - 188
        var size: CGFloat = 88
        while size >= 8 {
            let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
            let type = CTTypesetterCreateWithAttributedString(NSAttributedString(string: copy, attributes: [
                .init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): ink
            ]))
            var lines: [CTLine] = [], cursor = 0
            let count = copy.utf16.count, leading = size * 1.14
            while cursor < count {
                let length = CTTypesetterSuggestLineBreak(type, cursor, maxWidth)
                guard length > 0 else { break }
                lines.append(CTTypesetterCreateLine(type, CFRange(location: cursor, length: length)))
                cursor += length
            }
            let height = CGFloat(lines.count) * leading
            if height <= bounds.height - 198, cursor == count {
                let top = bounds.midY + height * 0.5
                ctx.setFillColor(accent)
                ctx.fill(CGRect(x: 96, y: top + 32, width: 76, height: 8))
                for (i, line) in lines.enumerated() {
                    ctx.textPosition = CGPoint(x: 92, y: top - size * 0.82 - CGFloat(i) * leading)
                    CTLineDraw(line, ctx)
                }
                return
            }
            size -= 4
        }
        throw MediaProblem("This title card has too many lines to fit. Shorten it or split the scene.")
    }
}
