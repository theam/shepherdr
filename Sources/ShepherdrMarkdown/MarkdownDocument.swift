import Foundation
import Observation
import ShepherdrCore

/// One in-memory working copy per tab. Session persistence records only the URL.
/// The tab, not a transient SwiftUI view, owns the unsaved copy.
@MainActor @Observable
public final class MarkdownDocument: Identifiable {
    public let id = UUID()
    public let url: URL
    public let isAttachment: Bool
    public let isPreview: Bool
    public let commands = MarkdownCommands()
    public private(set) var file: WritingFile?
    public private(set) var text = ""
    public private(set) var isDirty = false
    public private(set) var changedElsewhere = false
    public private(set) var error: String?
    public private(set) var revision = 0
    public var source: Bool
    @ObservationIgnored private var reading = false
    @ObservationIgnored private var conflictStamp: MediaFiles.Stamp?

    public init(url: URL, preview: Bool = false) {
        self.url = WritingFile.location(url) ?? url
        self.isAttachment = self.url.path.hasPrefix(MediaFiles.canonicalRoot(Mailbox.inbox()).path + "/")
        self.isPreview = preview
        self.source = WritingFile.Format(url.path) != .markdown
    }

    public var editable: Bool { !isAttachment && !isPreview && file?.isWritable == true }
    public var canSave: Bool { editable && isDirty && !changedElsewhere }
    public var isMarkdown: Bool { WritingFile.Format(url.path) == .markdown }
    public var isCode: Bool { WritingFile.Format(url.path) == .code }

    public func edit(_ draft: String, revision expected: Int) {
        // The native editor publishes asynchronously. An edit queued by the
        // previous text view must not replace a freshly reloaded document.
        guard expected == revision, editable, let file else { return }
        text = draft
        isDirty = !draft.utf8.elementsEqual(file.text.utf8)
    }

    public func reload(discard: Bool = false) async {
        guard discard || !isDirty else { return }
        await read(reconciling: false)
    }

    private func read(reconciling: Bool) async {
        guard !reading else { return }
        reading = true
        defer { reading = false }
        let original = text
        let version = revision
        let previous = file
        let result = await Task.detached(priority: .userInitiated) { [url] in
            Result { try WritingFile(reading: url) }
        }.value
        guard version == revision, file?.stamp == previous?.stamp,
              text.utf8.elementsEqual(original.utf8) else { return }
        switch result {
        case .success(let snapshot):
            // A touch, chmod or an agent publishing the same bytes should not
            // discard the draft, reset selection or block a later save.
            if reconciling, let previous {
                if snapshot.hasSameContents(as: previous) || text.utf8.elementsEqual(snapshot.text.utf8) {
                    file = snapshot
                    isDirty = !text.utf8.elementsEqual(snapshot.text.utf8)
                } else if isDirty {
                    conflictStamp = snapshot.stamp
                    changedElsewhere = true
                    return
                } else {
                    replace(with: snapshot)
                }
            } else {
                replace(with: snapshot)
            }
            error = nil
            changedElsewhere = false
            conflictStamp = nil
        case .failure(let failure):
            error = failure.localizedDescription
            changedElsewhere = file != nil
        }
    }

    private func replace(with snapshot: WritingFile) {
        file = snapshot
        text = snapshot.text
        isDirty = false
        revision += 1
    }

    /// Check only a visible editor. A clean file follows the agent's replacements.
    /// Keep a dirty buffer visible and double-check the actual bytes at Save.
    public func checkForChanges() async {
        guard let file else { return }
        let stamp = await Task.detached(priority: .utility) { MediaFiles.Stamp(file.url) }.value
        guard self.file?.stamp == file.stamp, !Task.isCancelled else { return }
        if file.stamp == stamp {
            if changedElsewhere { changedElsewhere = false; conflictStamp = nil; error = nil }
        } else if isDirty, changedElsewhere, let stamp, conflictStamp == stamp {
            return
        } else {
            await read(reconciling: true)
        }
    }

    public func watch() async {
        if file == nil { await reload() }
        else { await checkForChanges() }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            await checkForChanges()
        }
    }

    public func releaseIfClean() {
        guard !isDirty else { return }
        revision += 1
        file = nil
        text = ""
        error = nil
        changedElsewhere = false
        conflictStamp = nil
    }

    @discardableResult
    public func save() -> Bool {
        guard let file, canSave else { return !isDirty }
        do {
            self.file = try file.save(text)
            isDirty = false
            changedElsewhere = false
            conflictStamp = nil
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            changedElsewhere = MediaFiles.Stamp(url) != file.stamp
            return false
        }
    }

    @discardableResult
    public func saveCopy(to url: URL) -> Bool {
        guard let file else { return false }
        do {
            try file.copy(text, to: url)
            error = nil
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }
}
