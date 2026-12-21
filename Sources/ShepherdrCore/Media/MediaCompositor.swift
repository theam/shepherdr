@preconcurrency import AVFoundation
import CoreImage
import CoreText

/// Use the same compositor for playback, paused inspection, MP4 and the offline presentation.
/// Timeline inputs are immutable because AVFoundation may request frames out of order.
final class MediaInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let track: CMPersistentTrackID
    let fit: CGAffineTransform
    let effects: [MediaEffect]
    let scene: CMTimeRange
    let lyrics: [MediaLyric]
    let position: MediaSettings.LyricPosition

    init(range: CMTimeRange, track: CMPersistentTrackID, fit: CGAffineTransform, span: MediaTimeline.Span?,
         lyrics: [MediaLyric], position: MediaSettings.LyricPosition) {
        timeRange = range
        self.track = track
        self.fit = fit
        requiredSourceTrackIDs = [NSNumber(value: track)]
        effects = span?.shot.effects ?? []
        scene = span.map { CMTimeRange(start: $0.start.cmTime, end: $0.end.cmTime) } ?? range
        self.lyrics = lyrics
        self.position = position
    }

    func line(at time: CMTime) -> MediaLyric? {
        var low = 0, high = lyrics.count
        while low < high {
            let mid = low + (high - low) / 2
            if lyrics[mid].end <= time { low = mid + 1 } else { high = mid }
        }
        guard low < lyrics.count, lyrics[low].start.cmTime <= time else { return nil }
        return lyrics[low]
    }

    func exposure(at time: CMTime) -> CGFloat {
        let length = min(0.5, scene.duration.seconds / 2)
        guard length > 0 else { return 1 }
        var scale = 1.0
        if effects.contains(.fadeIn) { scale = min(scale, (time - scene.start).seconds / length) }
        if effects.contains(.fadeOut) { scale = min(scale, (scene.end - time).seconds / length) }
        return max(0, scale)
    }
}

/// CIContext and NSCache support concurrent access. Keep the CPU drawing of a caption
/// off the hot path after its first frame, even when it crosses a cut.
final class MediaCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let captions: NSCache<NSString, CIImage> = {
        let cache = NSCache<NSString, CIImage>()
        cache.countLimit = 32
        return cache
    }()
    private let space = CGColorSpace(name: CGColorSpace.itur_709)
    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        autoreleasepool {
            guard let space, let edit = request.videoCompositionInstruction as? MediaInstruction,
                  let input = request.sourceFrame(byTrackID: edit.track),
                  let output = request.renderContext.newPixelBuffer() else {
                request.finish(with: MediaProblem("Missing frame or output buffer while rendering the edit."))
                return
            }
            let canvas = CGRect(origin: .zero, size: PreviewStill.size)
            let time = request.compositionTime
            // Source transform and fit are in top-left coordinates. Core Image uses bottom-left.
            let source = CIImage(cvPixelBuffer: input)
            func flip(_ h: CGFloat) -> CGAffineTransform { CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h) }
            let matrix = flip(source.extent.height).concatenating(edit.fit).concatenating(flip(canvas.height))
            var frame = source.transformed(by: matrix)
            if edit.effects.contains(.monochrome) {
                frame = frame.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            }
            let light = edit.exposure(at: time)
            if light < 1 {
                frame = frame.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: light, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: light, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: light, w: 0)
                ])
            }
            frame = frame.composited(over: CIImage(color: .black)).cropped(to: canvas)
            if let line = edit.line(at: time) {
                guard let image = caption(line.text) else {
                    request.finish(with: MediaProblem("Cannot draw lyric \(line.id)."))
                    return
                }
                let y: CGFloat = switch edit.position {
                case .bottom: 54
                case .center: canvas.midY - image.extent.height / 2
                case .top: canvas.height - image.extent.height - 54
                }
                let shift = CGAffineTransform(translationX: (canvas.midX - image.extent.midX).rounded(), y: y.rounded())
                frame = image.transformed(by: shift).composited(over: frame)
            }
            let bounds = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(output), height: CVPixelBufferGetHeight(output))
            let resize = CGAffineTransform(scaleX: bounds.width / canvas.width, y: bounds.height / canvas.height)
            context.render(frame.transformed(by: resize), to: output, bounds: bounds, colorSpace: space)
            request.finish(withComposedVideoFrame: output)
        }
    }

    private func caption(_ text: String) -> CIImage? {
        if let result = captions.object(forKey: text as NSString) { return result }
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 42, nil)
        let string = NSAttributedString(string: text.split(whereSeparator: \.isWhitespace).joined(separator: " "), attributes: [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ])
        let line = CTLineCreateWithAttributedString(string)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        let scale = min(1, 1080 / max(1, width))
        let w = Int(ceil(width * scale)) + 48, h = 78
        guard let space, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(gray: 0, alpha: 0.74)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerWidth: 13, cornerHeight: 13, transform: nil))
        ctx.fillPath()
        ctx.translateBy(x: 24, y: CGFloat(h) / 2 - 15 * scale)
        ctx.scaleBy(x: scale, y: scale)
        CTLineDraw(line, ctx)
        guard let cg = ctx.makeImage() else { return nil }
        let image = CIImage(cgImage: cg)
        captions.setObject(image, forKey: text as NSString)
        return image
    }
}
