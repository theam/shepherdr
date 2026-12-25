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
    let layers: [Layer]

    /// A graphic of this stretch, from the bottom to the top.
    struct Layer: Sendable {
        let graphic: MediaGraphic
        let track: CMPersistentTrackID
        let fit: CGAffineTransform
        let straight: Bool
    }

    init(range: CMTimeRange, track: CMPersistentTrackID, fit: CGAffineTransform, span: MediaTimeline.Span?,
         lyrics: [MediaLyric], position: MediaSettings.LyricPosition, layers: [Layer] = []) {
        timeRange = range
        self.track = track
        self.fit = fit
        self.layers = layers
        requiredSourceTrackIDs = ([track] + layers.map(\.track)).map { NSNumber(value: $0) }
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
    /// The space Core Video gives Rec. 709 movies. The one CoreGraphics calls ITU-R 709 has another
    /// curve and would brighten every midtone.
    private let space = CVImageBufferCreateColorSpaceFromAttachments([
        kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
        kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
        kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2
    ] as CFDictionary)?.takeRetainedValue()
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
            func flip(_ h: CGFloat) -> CGAffineTransform { CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h) }
            func placed(_ image: CIImage, _ fit: CGAffineTransform) -> CIImage {
                image.transformed(by: flip(image.extent.height).concatenating(fit).concatenating(flip(canvas.height)))
            }
            var frame = placed(CIImage(cvPixelBuffer: input), edit.fit)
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
            for layer in edit.layers {
                // The decoder can run out a frame before the container says. Leave the picture clean.
                guard let buffer = request.sourceFrame(byTrackID: layer.track) else { continue }
                let look = layer.graphic.look(at: time)
                guard look.opacity > 0, look.scale > 0 else { continue }
                var image = CIImage(cvPixelBuffer: buffer)
                // Core Image multiplies the pixels of a buffer marked as straight by itself.
                let mode = CVBufferCopyAttachment(buffer, kCVImageBufferAlphaChannelModeKey, nil)
                let marked = mode.map { CFEqual($0, kCVImageBufferAlphaChannelMode_StraightAlpha) } ?? false
                if layer.straight, !marked { image = image.premultiplyingAlpha() }
                image = placed(image, layer.fit)
                if look.scale != 1 || look.x != 0 || look.y != 0 {
                    image = image.transformed(by: CGAffineTransform(translationX: -canvas.midX, y: -canvas.midY)
                        .concatenating(CGAffineTransform(scaleX: look.scale, y: look.scale))
                        .concatenating(CGAffineTransform(translationX: canvas.midX + look.x * canvas.width, y: canvas.midY - look.y * canvas.height)))
                }
                if look.opacity < 1 {
                    // Premultiplied pixels fade in every channel.
                    let fade = CGFloat(look.opacity)
                    image = image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: fade)])
                }
                // Editors and renderers mix video as it is encoded. In Core Image's linear light
                // half opacity would come out much brighter than the graphic was designed.
                guard let above = image.matchedFromWorkingSpace(to: space), let below = frame.matchedFromWorkingSpace(to: space),
                      let mixed = above.composited(over: below).matchedToWorkingSpace(from: space) else {
                    request.finish(with: MediaProblem("Cannot mix graphic \(layer.graphic.name)."))
                    return
                }
                frame = mixed.cropped(to: canvas)
            }
            if let line = edit.line(at: time) {
                guard let image = caption(line.text, lit: line.litToken(at: time)) else {
                    request.finish(with: MediaProblem("Cannot draw lyric \(line.id)."))
                    return
                }
                let y: CGFloat = switch line.position ?? edit.position {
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

    /// The layout never depends on the lit word: only its color changes.
    private func caption(_ text: String, lit: Int?) -> CIImage? {
        let key = "\(lit ?? -1) \(text)" as NSString
        if let result = captions.object(forKey: key) { return result }
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 42, nil)
        let words = MediaLyric.tokens(text)
        let string = NSMutableAttributedString(string: words.joined(separator: " "), attributes: [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
        ])
        if let lit, words.indices.contains(lit) {
            let start = words[..<lit].reduce(0) { $0 + $1.utf16.count + 1 }
            string.addAttribute(.init(kCTForegroundColorAttributeName as String), value: CGColor(red: 1, green: 0.84, blue: 0.2, alpha: 1),
                                range: NSRange(location: start, length: words[lit].utf16.count))
        }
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
        captions.setObject(image, forKey: key)
        return image
    }
}
