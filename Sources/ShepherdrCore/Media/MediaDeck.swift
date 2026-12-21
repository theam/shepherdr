import AVFoundation
import Darwin
import Foundation

public enum MediaPresentationFormat: Sendable { case folder, singleHTML }

extension MediaPreview {
    /// A physical end-of-file at each speaker stop prevents sound or picture from
    /// bleeding across a pause, even when the browser throttles its timer callbacks.
    public func exportPresentation(_ project: MediaProject, to destination: URL,
                                   format: MediaPresentationFormat = .folder,
                                   progress: (Int, Int) -> Void = { _, _ in }) async throws {
        guard destination.isFileURL, !FileManager.default.fileExists(atPath: destination.path),
              format == .folder || destination.pathExtension.lowercased() == "html" else {
            throw MediaProblem(format == .folder ? "Choose a new folder for the presentation." : "Choose a new HTML file for the presentation.")
        }
        try project.validate()
        guard project.cut == plan, !inputsChanged, project.settings.playback == .presentation else {
            throw MediaProblem("Switch to Presentation in storyboard settings and refresh the cut before exporting.")
        }
        guard let template = Bundle.module.url(forResource: "player", withExtension: "html", subdirectory: "Presentation") else {
            throw MediaProblem("The offline presentation player is missing.")
        }
        let steps = project.steps(through: duration)
        // Publish only the step count and rendered bytes. Never interpolate titles,
        // paths, reviews, speaker notes or other project strings into HTML.
        let html = try String(contentsOf: template, encoding: .utf8)
            .replacingOccurrences(of: "__STEP_COUNT__", with: String(steps.count))
            .replacingOccurrences(of: "__EMBEDDED__", with: format == .singleHTML ? "true" : "false")
            .replacingOccurrences(of: "__MEDIA_POLICY__", with: format == .singleHTML ? "blob:" : "'self' file:")
        let files = FileManager.default
        let staging = destination.deletingLastPathComponent().appendingPathComponent(".deck-\(UUID())", isDirectory: true)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }
        let media = staging.appendingPathComponent("media", isDirectory: true)
        try files.createDirectory(at: media, withIntermediateDirectories: false)
        let timeline = MediaTimeline(project.shots)
        var first = 0
        for (i, step) in steps.enumerated() {
            try Task.checkCancellation()
            let range = CMTimeRange(start: step.start.cmTime, end: step.end.cmTime)
            guard range.duration >= Self.frameDuration else {
                throw MediaProblem("Step \(i + 1) is shorter than one draft frame. Extend it or use automatic advance.")
            }
            progress(i + 1, steps.count)
            // Cutting the master with AVAssetExportSession.timeRange can include the
            // preceding frame at fractional starts. Assemble this step at local zero.
            var last = first
            while last < timeline.spans.count && timeline.spans[last].start.cmTime < step.end.cmTime { last += 1 }
            let section = project.section(scenes: Array(project.shots[first..<last]), start: step.start,
                                          end: step.end, includeTail: step.end.cmTime > timeline.duration.cmTime)
            let piece = try await Self.build(root: root, project: section)
            guard abs(piece.duration.seconds - range.duration.seconds) < Self.frameDuration.seconds else {
                throw MediaProblem("The inputs to step \(i + 1) changed during export.")
            }
            try await piece.export(to: media.appendingPathComponent("\(i + 1).mp4"))
            first = last
        }
        let index = staging.appendingPathComponent("index.html")
        if format == .singleHTML {
            try await Self.embedMovies(in: html, media: media, count: steps.count, to: index)
        } else {
            try Data(html.utf8).write(to: index, options: .withoutOverwriting)
        }
        try Task.checkCancellation()
        guard !inputsChanged, project.cut == plan else {
            throw MediaProblem("Inputs changed during export. Refresh and try again.")
        }
        let output = format == .singleHTML ? index : staging
        guard renamex_np(output.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            throw MediaProblem("Cannot create the presentation. Choose a new name in a writable folder.")
        }
    }

    /// Keep a portable talk to one file. Stream Base64 off the main actor. Only the
    /// final block can have padding, even if a file read returns fewer bytes than asked.
    nonisolated private static func embedMovies(in html: String, media: URL, count: Int, to url: URL) async throws {
        guard let marker = html.range(of: "<!--MEDIA-->") else {
            throw MediaProblem("Cannot find the media section in the player.")
        }
        try Data(html[..<marker.lowerBound].utf8).write(to: url, options: .withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let writer = try FileHandle(forWritingTo: url)
        defer { try? writer.close() }
        try writer.seekToEnd()
        for step in 1...count {
            try Task.checkCancellation()
            let reader = try FileHandle(forReadingFrom: media.appendingPathComponent("\(step).mp4"))
            defer { try? reader.close() }
            let tag = #"<script type="application/octet-stream" id="clip-\#(step)">"#
            try writer.write(contentsOf: Data(tag.utf8))
            var pending = Data()
            while let block = try reader.read(upToCount: 3 * 256 * 1024), !block.isEmpty {
                try Task.checkCancellation()
                pending.append(block)
                let tail = pending.count % 3
                try writer.write(contentsOf: pending.dropLast(tail).base64EncodedData())
                pending = Data(pending.suffix(tail))
            }
            if !pending.isEmpty { try writer.write(contentsOf: pending.base64EncodedData()) }
            try writer.write(contentsOf: Data("</script>\n".utf8))
        }
        try writer.write(contentsOf: Data(html[marker.upperBound...].utf8))
        try writer.synchronize()
    }
}
