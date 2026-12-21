import CoreServices
import Foundation

/// Watches a folder tree with FSEvents and reports changes on the main queue.
final class FileWatcher {
    struct Event {
        let path: String
        let flags: FSEventStreamEventFlags
        var isRename: Bool { flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemRenamed) != 0 }
    }

    private var stream: FSEventStreamRef?
    private let handler: ([Event]) -> Void

    init(url: URL, handler: @escaping ([Event]) -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FileWatcher>.fromOpaque(info).takeUnretainedValue()
            guard let list = unsafeBitCast(paths, to: NSArray.self) as? [String] else { return }
            let events = (0..<count).map { Event(path: list[$0], flags: flags[$0]) }
            watcher.handler(events)
        }
        let createFlags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes
                                                   | kFSEventStreamCreateFlagFileEvents
                                                   | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [url.path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, createFlags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
