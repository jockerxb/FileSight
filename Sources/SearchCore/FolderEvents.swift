import Foundation
import CoreServices

package final class FolderEvents {
    package struct Change {
        let path: String
        let fileOnly: Bool
    }
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "filesight.folder-events")
    private final class Handler {
        let receive: ([Change], Bool, UInt64) -> Void
        init(_ receive: @escaping ([Change], Bool, UInt64) -> Void) { self.receive = receive }
    }
    private let handler: Handler

    package init(receive: @escaping ([Change], Bool, UInt64) -> Void) { self.handler = Handler(receive) }

    static var currentEventID: UInt64 { FSEventsGetCurrentEventId() }

    package func start(paths: [String], since eventID: UInt64 = UInt64(kFSEventStreamEventIdSinceNow),
                       latency: TimeInterval = 0.2) -> Bool {
        guard !paths.isEmpty else { return false }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<Handler>.fromOpaque(pointer).retain()
                return pointer
            },
            release: { pointer in
                if let pointer { Unmanaged<Handler>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        let options = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot
        guard let stream = FSEventStreamCreate(nil, { _, context, count, rawPaths, flags, eventIDs in
            guard let context else { return }
            let watcher = Unmanaged<Handler>.fromOpaque(context).takeUnretainedValue()
            let paths = unsafeBitCast(rawPaths, to: NSArray.self)
            let uncertain = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged |
                kFSEventStreamEventFlagEventIdsWrapped | kFSEventStreamEventFlagMount | kFSEventStreamEventFlagUnmount |
                kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped
            var changed: [Change] = []
            var rebuild = paths.count != count
            var latest: UInt64 = 0
            for offset in 0..<count {
                // HistoryDone is a stream marker, not a changed directory.
                if flags[offset] & UInt32(uncertain) != 0 { rebuild = true }
                if flags[offset] & UInt32(kFSEventStreamEventFlagHistoryDone) != 0 { continue }
                latest = max(latest, eventIDs[offset])
                if rebuild { continue }
                guard let path = paths[offset] as? String else { rebuild = true; continue }
                let unsafe = kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemIsSymlink |
                    kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemIsHardlink |
                    kFSEventStreamEventFlagItemIsLastHardlink
                let file = flags[offset] & UInt32(kFSEventStreamEventFlagItemIsFile) != 0 &&
                    flags[offset] & UInt32(unsafe) == 0
                changed.append(Change(path: path, fileOnly: file))
                // Bound temporary path storage without forcing a rescan for
                // thousands of changes to files inside a single directory.
                if changed.count == 1024 && offset + 1 < count {
                    // Only the final chunk may advance the checkpoint.
                    watcher.receive(changed, false, 0)
                    changed.removeAll(keepingCapacity: true)
                }
            }
            if rebuild || !changed.isEmpty { watcher.receive(rebuild ? [] : changed, rebuild, latest) }
        }, &context, paths as CFArray, FSEventStreamEventId(eventID), latency, UInt32(options)) else { return false }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
            return false
        }
        self.stream = stream
        return true
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
        }
    }
}
