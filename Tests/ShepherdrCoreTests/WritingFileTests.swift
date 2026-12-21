import Foundation
import Testing
@testable import ShepherdrCore

struct WritingFileTests {
    private func fixture(_ contents: Data = Data("# Scene\n".utf8), body: (URL, URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = MediaFiles.canonicalRoot(directory)
        let file = root.appendingPathComponent("Guión final.MD")
        try contents.write(to: file)
        try body(root, file)
    }

    @Test func discoversWritingWithoutMakingItPlayable() throws {
        try fixture { root, file in
            for name in ["lyrics.md", "notes.txt", "song.lrc", "scene.fountain", ".private.md", "render.py", "frame.jpg"] {
                try Data().write(to: root.appendingPathComponent(name))
            }
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("shortcut.md"), withDestinationURL: file)
            let catalog = try MediaCatalog.scan(root: root)
            #expect(Set(catalog.documents) == ["Guión final.MD", "lyrics.md", "notes.txt", "song.lrc", "scene.fountain"])
            #expect(catalog.assets.map(\.path) == ["frame.jpg"])
            #expect(catalog.documents.allSatisfy { MediaReference(path: $0).playable == nil })
        }
    }

    @Test func savingPreservesUTF8BOMLineEndingsTrailingSpacesAndMode() throws {
        for newline in ["\r\n", "\n", "\r"] {
            let bom = Data([0xef, 0xbb, 0xbf])
            let original = bom + Data("# Canción  \(newline)Noche 🎤\(newline)".utf8)
            try fixture(original) { root, file in
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                let snapshot = try WritingFile(reading: file)
                #expect(snapshot.text == "# Canción  \nNoche 🎤\n")
                #expect(snapshot.encoded(snapshot.text) == original)
                #expect(try snapshot.save(snapshot.text).stamp == snapshot.stamp)
                let updated = try snapshot.save(snapshot.text + "Otra línea")
                #expect(updated.text == "# Canción  \nNoche 🎤\nOtra línea")
                #expect(try Data(contentsOf: file) == original + Data("Otra línea".utf8))
                #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
                #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [file.lastPathComponent])
            }
        }
        let mixed = Data("a\r\nb\nc\rd".utf8)
        try fixture(mixed) { _, file in
            let snapshot = try WritingFile(reading: file)
            #expect(snapshot.encoded(snapshot.text) == mixed)
        }
    }

    @Test func refusesConflictingBytesEvenWithIdenticalUnicodeOrMissingFile() throws {
        try fixture(Data("é".utf8)) { root, file in
            let document = try WritingFile(reading: file)
            #expect(throws: MediaProblem.self) { try document.save("version https://git-lfs.github.com/spec/v1\n") }
            #expect(try Data(contentsOf: file) == Data("é".utf8))
            let agent = Data("e\u{301}".utf8)
            try agent.write(to: file, options: .atomic)
            #expect(throws: MediaProblem.self) { try document.save("mine") }
            #expect(throws: (any Error).self) { try document.copy("mine", to: file) }
            #expect(try Data(contentsOf: file) == agent)
            let recovery = root.appendingPathComponent("my edits.md")
            try document.copy("mine", to: recovery)
            #expect(try Data(contentsOf: recovery) == Data("mine".utf8))
            try FileManager.default.removeItem(at: file)
            #expect(throws: MediaProblem.self) { try document.save("mine") }
            #expect(!FileManager.default.fileExists(atPath: file.path))
            try FileManager.default.createSymbolicLink(at: file, withDestinationURL: recovery)
            #expect(throws: MediaProblem.self) { try document.save("new draft") }
            #expect(throws: MediaProblem.self) { try WritingFile(reading: file) }
            #expect(try Data(contentsOf: recovery) == Data("mine".utf8))
        }
    }

    @Test func refusesPointersBinaryOversizedAndNonlocalFiles() throws {
        for data in [Data([255, 254, 253]), Data([48, 0]), Data(repeating: 65, count: 2_097_153),
                     Data("version https://git-lfs.github.com/spec/v1\noid sha256:…\nsize 100\n".utf8)] {
            try fixture(data) { _, file in
                #expect(throws: MediaProblem.self) { try WritingFile(reading: file) }
                let unchanged = try Data(contentsOf: file)
                #expect(unchanged == data)
            }
        }
        for address in ["file://other.local/share/file.md", "https://example.org/a.md", "file:///tmp/x%2Fy.md"] {
            #expect(WritingFile.location(URL(string: address)!) == nil)
        }
    }

    @Test func explicitLinksAndAutomaticImagesHaveDifferentBoundaries() throws {
        try fixture { root, file in
            let data = Data("pixels".utf8)
            let image = root.appendingPathComponent("sky 1.png")
            try data.write(to: image)
            try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("alias.png"), withDestinationURL: image)
            #expect(WritingFile.imageData("sky%201.png", beside: file) == data)
            #expect(WritingFile.imageData("./sky%201.png", beside: file) == data)
            for path in ["alias.png", "https://example.org/x.png", "../sky.png", "%2e%2e/sky.png", image.absoluteString,
                         "/private/tmp/sky.png", ".secret.png", "song.md"] {
                #expect(WritingFile.imageData(path, beside: file) == nil)
            }
            #expect(WritingFile.link("lyrics%201.md#chorus", from: file)?.path == root.appendingPathComponent("lyrics 1.md").path)
            #expect(WritingFile.link("#intro", from: file)?.fragment == "intro")
            #expect(WritingFile.link("https://example.org", from: file)?.host() == "example.org")
            for target in ["//example.org/file", "file://elsewhere/file", "javascript:void(0)", "data:text/html,test", "custom://op"] {
                #expect(WritingFile.link(target, from: file) == nil)
            }
        }
    }
}
