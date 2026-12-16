import AppKit
import ImageIO
import SearchCore

/// One preview session. Keep only the current still image and its two neighbours.
final class PreviewImages {
    private struct Key: Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanos: Int
        let bytes: Int64

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanos = info.st_ctimespec.tv_nsec
            bytes = info.st_size
        }
    }

    private static let formats: Set<String> = ["jpg", "jpeg", "png", "heic", "heif", "webp", "avif", "tif", "tiff", "bmp"]
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    // Only the lightweight neighbours stay cached. The panel owns its sharp frame.
    private var cache: [String: (Key, CGImage)] = [:]
    private static let settleDelay = 0.08
    private var refinement: DispatchWorkItem?

    static func limits(size: CGSize, scale: CGFloat) -> (nearby: Int, displayed: Int) {
        let edge = max(1, max(size.width, size.height))
        return (min(720, Int(ceil(edge))), min(1360, Int(ceil(edge * max(1, scale)))))
    }
    private var generation = 0
    private var lastNavigation: TimeInterval?
    private var pending: DispatchWorkItem?

    static func neighbors(in rows: [LauncherResult], at index: Int) -> [String] {
        guard rows.indices.contains(index), case .file(let current) = rows[index],
              ResultIcon(kind: current.kind) == .image else { return [] }
        return [1, -1].compactMap { step -> String? in
            var i = index + step
            while rows.indices.contains(i) {
                if case .file(let file) = rows[i], file.kind != "文件夹" {
                    return formats.contains(file.kind) ? file.path : nil
                }
                i += step
            }
            return nil
        }
    }

    func image(for path: String, metadata: stat) -> CGImage? {
        guard let (key, image) = cache[path], key == Key(metadata) else { return nil }
        return image
    }

    func prepare(current: String, neighbors: [String], roots: [String],
                 size: CGSize, scale: CGFloat, displayed: CGImage?, refine: @escaping (CGImage?) -> Void) {
        let limits = Self.limits(size: size, scale: scale)
        refinement?.cancel()
        refinement = nil
        generation &+= 1
        let token = generation
        queue.cancelAllOperations()
        pending?.cancel()
        pending = nil
        cache = cache.filter { $0.key == current || neighbors.contains($0.key) }
        let now = ProcessInfo.processInfo.systemUptime
        let rapid = lastNavigation.map { now - $0 < Self.settleDelay } ?? false
        lastNavigation = now
        if let displayed, let (key, cached) = cache[current], cached === displayed,
           max(displayed.width, displayed.height) < limits.displayed {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.generation == token else { return }
                self.load(current, roots: roots, limit: limits.displayed, token: token, expected: key) { _, bitmap in
                    refine(bitmap)
                }
            }
            refinement = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
        }
        guard neighbors.contains(where: { cache[$0] == nil }) else { return }
        // Uncached files use Quick Look immediately during key repeat.
        // Start speculative reads only after the selection settles.
        if rapid {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.generation == token else { return }
                self.pending = nil
                self.prefetch(neighbors, roots: roots, token: token, limit: limits.nearby)
            }
            pending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleDelay, execute: work)
        } else {
            prefetch(neighbors, roots: roots, token: token, limit: limits.nearby)
        }
    }

    private func prefetch(_ neighbors: [String], roots: [String], token: Int, limit: Int) {
        for path in neighbors where cache[path] == nil {
            load(path, roots: roots, limit: limit, token: token) { [weak self] key, bitmap in
                if let key, let bitmap { self?.cache[path] = (key, bitmap) }
            }
        }
    }

    private func load(_ path: String, roots: [String], limit: Int, token: Int, expected: Key? = nil,
                      completion: @escaping (Key?, CGImage?) -> Void) {
        let op = BlockOperation()
        if expected != nil { op.queuePriority = .veryHigh; op.qualityOfService = .userInitiated }
        op.addExecutionBlock { [weak self, weak op] in
            guard let op, !op.isCancelled else { return }
            let key = LocalFiles.authorizedFile(at: path, roots: roots).map { Key($0.metadata) }
            let bitmap = key.flatMap { key -> CGImage? in
                guard expected == nil || key == expected else { return nil }
                return Self.decode(path, key: key, limit: limit, operation: op)
            }
            guard !op.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                guard self?.generation == token, expected == nil || expected == key else { return }
                completion(key, bitmap)
            }
        }
        queue.addOperation(op)
    }

    func clear() {
        generation &+= 1
        queue.cancelAllOperations()
        pending?.cancel()
        pending = nil
        refinement?.cancel()
        refinement = nil
        lastNavigation = nil
        cache.removeAll()
    }

    // Read the verified file without following a link substituted after authorization.
    // Big files, animations and unsupported formats keep their normal Quick Look path.
    private static func decode(_ path: String, key: Key, limit: Int, operation: Operation) -> CGImage? {
        guard !operation.isCancelled, key.bytes > 0, key.bytes <= 32 * 1024 * 1024 else { return nil }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var actual = stat()
        guard fstat(fd, &actual) == 0, Key(actual) == key else { return nil }
        let length = Int(key.bytes)
        var data = Data(capacity: length)
        while data.count < length {
            guard !operation.isCancelled,
                  let chunk = try? handle.read(upToCount: min(length - data.count, 512 * 1024)),
                  !chunk.isEmpty else { return nil }
            data.append(chunk)
        }
        guard !operation.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) == 1 else { return nil }
        // Avoid creating a second, same-size thumbnail for an upright original.
        // Rotated images must still go through the orientation-aware transform.
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > 0, max(width, height) <= limit,
           (properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1,
           !operation.isCancelled,
           let original = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
           original.bytesPerRow * original.height <= 8 * 1024 * 1024 {
            return original
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard !operation.isCancelled, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              image.bytesPerRow * image.height <= 8 * 1024 * 1024 else { return nil }
        return image
    }
}
