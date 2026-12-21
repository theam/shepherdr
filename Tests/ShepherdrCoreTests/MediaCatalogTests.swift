import Foundation
import Testing
@testable import ShepherdrCore

@Suite struct MediaCatalogTests {
    private func withFolder(_ files: [String: String], _ body: (URL) throws -> Void) throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? manager.removeItem(at: root) }
        for (path, contents) in files {
            let url = root.appendingPathComponent(path)
            try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
        }
        try body(root)
    }

    @Test func aScriptOrASceneFileEnablesFolderSetupBeforeThereIsAPicture() throws {
        try withFolder([".git/HEAD": "ignored", "storyboard/inbox/a.json": "{}"]) { root in
            #expect(try !MediaCatalog.scan(root: root).hasFiles)
            for name in ["story.md", "s02.blend"] {
                let url = root.appendingPathComponent(name)
                try Data("draft".utf8).write(to: url)
                let inventory = try MediaCatalog.scan(root: root)
                #expect(inventory.hasFiles && inventory.assets.isEmpty)
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    @Test func inventoryIsReadOnlyAndSkipsLinksCachesAndPrivateFiles() throws {
        let sha = String(repeating: "1f", count: 32)
        let pointer = "version https://git-lfs.github.com/spec/v1\noid sha256:\(sha)\nsize 9876543210\n"
        try withFolder([
            "clips/take-10.MOV": pointer, "clips/take-2.mp4": "film",
            "pictures/óptica.jpg": "picture", "music.wav": "song",
            "DerivedData/cache/frame.jpg": "cache", "storyboard.json": "{}",
            "storyboard/frames/note.png": "evidence", ".git/test.png": "hidden",
            ".env": "private", "node_modules/lib/picture.jpg": "build", "board.html": "html"
        ]) { root in
            let manager = FileManager.default
            try manager.createSymbolicLink(at: root.appendingPathComponent("aliases"),
                                           withDestinationURL: root.appendingPathComponent("clips"))
            try manager.createSymbolicLink(at: root.appendingPathComponent("alias.wav"),
                                           withDestinationURL: root.appendingPathComponent("music.wav"))
            let before = try manager.subpathsOfDirectory(atPath: root.path).sorted()
            let scan = try MediaCatalog.scan(root: root)
            #expect(scan.assets.map(\.path) == ["clips/take-2.mp4", "clips/take-10.MOV", "music.wav", "pictures/óptica.jpg"])
            #expect(scan.assets.map(\.kind) == [.video, .video, .audio, .image])
            #expect(scan.assets.map(\.lfsSHA256) == [nil, sha, nil, nil])
            #expect(scan.assets.map(\.bytes) == [4, 9_876_543_210, 4, 7])
            #expect(!scan.warnings.isEmpty)
            #expect(try manager.subpathsOfDirectory(atPath: root.path).sorted() == before)
            #expect(try String(contentsOf: root.appendingPathComponent("clips/take-10.MOV"), encoding: .utf8) == pointer)
        }
    }

    @Test func aFolderLayoutNeverImpliesASelectionOrHidesOriginals() throws {
        try withFolder([
            "board/bars.json": #"{"shots":[{"id":"S01","a":1,"b":4}]}"#,
            "clips/S01.json": "{}", "out/animatic/final.mp4": "film", "out/looks/frame.png": "art",
            "production/review/project.json": "{}", "production/review/render.mov": "take"
        ]) { root in
            let scan = try MediaCatalog.scan(root: root)
            #expect(scan.assets.map(\.path) == ["out/animatic/final.mp4", "out/looks/frame.png", "production/review/render.mov"])
            #expect(scan.warnings.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("storyboard.json").path))
        }
    }
}
