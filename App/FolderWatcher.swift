import CoreServices
import Foundation

/// Tells when files inside a folder change, whoever writes them. FSEvents coalesces bursts,
/// so a long render doesn't wake the app on every write.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let box: Box

    /// The stream holds this, not the watcher, so a late event never reaches a freed object.
    private final class Box: Sendable {
        let changed: @MainActor ([String]) -> Void
        init(_ changed: @escaping @MainActor ([String]) -> Void) { self.changed = changed }
    }

    init(_ folder: URL, changed: @escaping @MainActor ([String]) -> Void) {
        box = Box(changed)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
                                           retain: { info in
                                               guard let info else { return nil }
                                               return UnsafeRawPointer(Unmanaged<Box>.fromOpaque(info).retain().toOpaque())
                                           },
                                           release: { info in if let info { Unmanaged<Box>.fromOpaque(info).release() } },
                                           copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, paths, _, _ in
            guard let info else { return }
            let box = Unmanaged<Box>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            MainActor.assumeIsolated { box.changed(list) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [folder.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
