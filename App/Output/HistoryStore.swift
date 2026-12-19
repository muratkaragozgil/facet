import AppKit
import AVFoundation
import Combine
import ImageIO

/// Every capture, kept for the time set in Settings → History. Files live in
/// ~/Library/Application Support/Facet/History with an index.json beside them.
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let url = base.appendingPathComponent("Facet/History", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// Posted on the main queue when an item's file changes; `object` is the item's UUID.
    static let itemDidChange = Notification.Name("FacetHistoryItemDidChange")

    @Published private(set) var items: [CaptureItem] = []

    private let indexURL = HistoryStore.folder.appendingPathComponent("index.json")
    private let thumbnails = NSCache<NSString, NSImage>()
    /// Index writes go through one serial queue so an older snapshot never lands after a newer one.
    private let ioQueue = DispatchQueue(label: "io.target1m.facet.history", qos: .utility)

    private init() {
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([CaptureItem].self, from: data) {
            items = decoded.filter { FileManager.default.fileExists(atPath: $0.fileURL.path) }
        }
    }

    func item(id: UUID) -> CaptureItem? { items.first { $0.id == id } }

    var latestImage: CaptureItem? { items.first { $0.isImage } }

    // MARK: Adding

    /// Stores a screenshot as PNG (lossless; Save converts to the chosen format).
    @discardableResult
    func add(image: CGImage, scale: CGFloat, kind: CaptureKind, temporary: Bool = false) -> CaptureItem? {
        let id = UUID()
        let name = "\(id.uuidString).png"
        guard let data = image.pngData(scale: scale) else { return nil }
        do {
            try data.write(to: HistoryStore.folder.appendingPathComponent(name), options: .atomic)
        } catch {
            NSLog("Facet: could not write capture: \(error)")
            return nil
        }
        var item = CaptureItem(
            id: id, kind: kind, fileName: name, createdAt: Date(),
            pixelWidth: image.width, pixelHeight: image.height, scale: Double(scale)
        )
        if temporary { item.temporary = true }
        insert(item)
        return item
    }

    /// Moves (or copies) a finished recording or GIF into history, with its Studio events file if
    /// there is one next to it.
    @discardableResult
    func add(mediaAt url: URL, kind: CaptureKind, scale: CGFloat = 2, move: Bool = true) -> CaptureItem? {
        let id = UUID()
        let ext = url.pathExtension.isEmpty ? (kind == .gif ? "gif" : "mp4") : url.pathExtension.lowercased()
        let name = "\(id.uuidString).\(ext)"
        let destination = HistoryStore.folder.appendingPathComponent(name)
        let fm = FileManager.default
        do {
            if move { try fm.moveItem(at: url, to: destination) } else { try fm.copyItem(at: url, to: destination) }
            let events = RecordingEventLog.url(forVideo: url)
            if fm.fileExists(atPath: events.path) {
                let target = RecordingEventLog.url(forVideo: destination)
                if move { try? fm.moveItem(at: events, to: target) } else { try? fm.copyItem(at: events, to: target) }
            }
        } catch {
            NSLog("Facet: could not store recording: \(error)")
            return nil
        }
        var item = CaptureItem(
            id: id, kind: kind, fileName: name, createdAt: Date(),
            pixelWidth: 0, pixelHeight: 0, scale: Double(scale)
        )
        if kind == .gif, let source = CGImageSourceCreateWithURL(destination as CFURL, nil) {
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                item.pixelWidth = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
                item.pixelHeight = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
            }
            item.duration = Self.gifDuration(source)
        } else {
            let asset = AVURLAsset(url: destination)
            let semaphore = DispatchSemaphore(value: 0)
            var size = CGSize.zero
            var seconds = 0.0
            Task.detached {
                if let track = try? await asset.loadTracks(withMediaType: .video).first,
                   let natural = try? await track.load(.naturalSize),
                   let transform = try? await track.load(.preferredTransform) {
                    let rect = CGRect(origin: .zero, size: natural).applying(transform)
                    size = CGSize(width: abs(rect.width), height: abs(rect.height))
                }
                if let duration = try? await asset.load(.duration) { seconds = duration.seconds }
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 3)
            item.pixelWidth = Int(size.width)
            item.pixelHeight = Int(size.height)
            item.duration = seconds.isFinite ? seconds : nil
        }
        insert(item)
        return item
    }

    private static func gifDuration(_ source: CGImageSource) -> Double {
        var total = 0.0
        for index in 0..<CGImageSourceGetCount(source) {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any] else { continue }
            let delay = (gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            total += delay
        }
        return total
    }

    private func insert(_ item: CaptureItem) {
        items.insert(item, at: 0)
        persist()
    }

    // MARK: Changing

    /// Replaces a still capture's image (after annotating). Returns the updated item.
    @discardableResult
    func replaceImage(of item: CaptureItem, with image: CGImage, scale: CGFloat) -> CaptureItem? {
        guard let index = items.firstIndex(where: { $0.id == item.id }), let data = image.pngData(scale: scale) else { return nil }
        var updated = items[index]
        do {
            try data.write(to: updated.fileURL, options: .atomic)
        } catch {
            NSLog("Facet: could not update capture: \(error)")
            return nil
        }
        updated.pixelWidth = image.width
        updated.pixelHeight = image.height
        updated.scale = Double(scale)
        updated.revision += 1
        items[index] = updated
        persist()
        NotificationCenter.default.post(name: HistoryStore.itemDidChange, object: updated.id)
        return updated
    }

    /// Stores changed metadata (for example where it was saved).
    func update(_ item: CaptureItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
        persist()
    }

    func remove(_ item: CaptureItem) {
        items.removeAll { $0.id == item.id }
        deleteFiles(of: item)
        persist()
    }

    func removeAll() {
        items.forEach(deleteFiles(of:))
        items.removeAll()
        persist()
    }

    /// Deletes paste-once captures that were never kept (at launch and quit).
    func removeTemporary() {
        let leftovers = items.filter { $0.temporary == true }
        guard !leftovers.isEmpty else { return }
        leftovers.forEach(deleteFiles(of:))
        let ids = Set(leftovers.map(\.id))
        items.removeAll { ids.contains($0.id) }
        persist()
    }

    /// Drops captures older than the retention setting.
    func cleanUp() {
        guard let maxAge = Prefs.historyRetention.maxAge else { return }
        let cutoff = Date().addingTimeInterval(-maxAge)
        let expired = items.filter { $0.createdAt < cutoff }
        guard !expired.isEmpty else { return }
        expired.forEach(deleteFiles(of:))
        let ids = Set(expired.map(\.id))
        items.removeAll { ids.contains($0.id) }
        persist()
    }

    private func deleteFiles(of item: CaptureItem) {
        try? FileManager.default.removeItem(at: item.fileURL)
        try? FileManager.default.removeItem(at: RecordingEventLog.url(forVideo: item.fileURL))
        thumbnails.removeObject(forKey: cacheKey(item, 0) as NSString)
    }

    private func persist() {
        let snapshot = items
        ioQueue.async { [indexURL] in
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: indexURL, options: .atomic)
            }
        }
    }

    // MARK: Thumbnails

    private func cacheKey(_ item: CaptureItem, _ maxPixels: Int) -> String { "\(item.id)-\(item.revision)-\(maxPixels)" }

    /// A thumbnail, from the cache or made in the background. `completion` runs on the main queue.
    func thumbnail(for item: CaptureItem, maxPixels: Int = 480, completion: @escaping (NSImage?) -> Void) {
        let key = cacheKey(item, maxPixels) as NSString
        if let cached = thumbnails.object(forKey: key) {
            completion(cached)
            return
        }
        let url = item.fileURL
        let isVideo = item.isVideo
        DispatchQueue.global(qos: .userInitiated).async { [thumbnails] in
            var image: CGImage?
            if isVideo {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
                let semaphore = DispatchSemaphore(value: 0)
                generator.generateCGImageAsynchronously(for: CMTime(seconds: 0.1, preferredTimescale: 600)) { cgImage, _, _ in
                    image = cgImage
                    semaphore.signal()
                }
                _ = semaphore.wait(timeout: .now() + 5)
            } else {
                image = CGImage.thumbnail(of: url, maxPixels: maxPixels)
            }
            let result = image.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) }
            if let result { thumbnails.setObject(result, forKey: key) }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
