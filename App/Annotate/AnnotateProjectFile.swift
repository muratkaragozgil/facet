import AppKit
import UniformTypeIdentifiers

enum AnnotateProjectError: LocalizedError {
    case unsupportedVersion(Int)
    case unreadableImage

    var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            return "This project was made by a newer version of Facet (format \(version))."
        case .unreadableImage:
            return "The project's image data is damaged."
        }
    }
}

/// A bitmap stored as base64 PNG (lossless, so projects round-trip exactly).
struct AnnotateImageRecord: Codable {
    var id: UUID
    var scale: CGFloat
    var png: String

    init?(_ asset: AnnotateImageAsset) {
        guard let data = asset.image.pngData(scale: asset.scale) else { return nil }
        id = asset.id
        scale = asset.scale
        png = data.base64EncodedString()
    }

    func asset() throws -> AnnotateImageAsset {
        guard let data = Data(base64Encoded: png), let loaded = CGImage.load(data: data) else {
            throw AnnotateProjectError.unreadableImage
        }
        return AnnotateImageAsset(image: loaded.image, scale: scale, id: id)
    }
}

/// The `.facet` project format: JSON with the screenshot as PNG, every object, the crop (canvas),
/// the background and the images added with Combine. Opening and saving round-trips exactly.
enum AnnotateProjectFile {
    static let fileExtension = "facet"
    static let contentType = UTType(exportedAs: "io.target1m.facet.project", conformingTo: .data)
    static let currentVersion = 1

    struct Payload: Codable {
        var version: Int
        var app: String?
        var scale: CGFloat
        var baseImage: AnnotateImageRecord
        /// The canvas: the exported part of document space (smaller than the image after a crop,
        /// larger after growing it).
        var crop: CGRect
        var canvasFill: RGBA
        var objects: [AnnotateObject]
        var images: [AnnotateImageRecord]
        var background: AnnotateBackground?
        /// For the copies Annotate keeps of history captures: the capture revision they match.
        var historyRevision: Int?
    }

    static func payload(for document: AnnotateDocument, historyRevision: Int? = nil) throws -> Payload {
        guard let base = AnnotateImageRecord(document.base) else { throw AnnotateProjectError.unreadableImage }
        var images: [AnnotateImageRecord] = []
        for asset in document.images.values.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            guard let record = AnnotateImageRecord(asset) else { throw AnnotateProjectError.unreadableImage }
            images.append(record)
        }
        return Payload(
            version: currentVersion, app: "Facet", scale: document.scale, baseImage: base, crop: document.canvasRect,
            canvasFill: document.canvasFill, objects: document.objects, images: images,
            background: document.background, historyRevision: historyRevision
        )
    }

    static func document(from payload: Payload) throws -> AnnotateDocument {
        guard payload.version <= currentVersion else { throw AnnotateProjectError.unsupportedVersion(payload.version) }
        let base = try payload.baseImage.asset()
        var images: [UUID: AnnotateImageAsset] = [:]
        for record in payload.images {
            images[record.id] = try record.asset()
        }
        return AnnotateDocument(
            base: base, scale: payload.scale > 0 ? payload.scale : base.scale, canvasRect: payload.crop,
            canvasFill: payload.canvasFill, objects: payload.objects, images: images, background: payload.background
        )
    }

    static func encode(_ document: AnnotateDocument, historyRevision: Int? = nil) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(payload(for: document, historyRevision: historyRevision))
    }

    static func decodePayload(_ data: Data) throws -> Payload {
        try JSONDecoder().decode(Payload.self, from: data)
    }

    static func decode(_ data: Data) throws -> AnnotateDocument {
        try document(from: decodePayload(data))
    }

    static func write(_ document: AnnotateDocument, to url: URL) throws {
        try encode(document).write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> AnnotateDocument {
        try decode(Data(contentsOf: url))
    }
}

/// Objects copied with ⌘C, with the bitmaps image objects need.
struct AnnotateClipboard: Codable {
    static let pasteboardType = NSPasteboard.PasteboardType("io.target1m.facet.annotate-objects")

    var objects: [AnnotateObject]
    var images: [AnnotateImageRecord]

    init(objects: [AnnotateObject], document: AnnotateDocument) {
        self.objects = objects
        images = objects.compactMap(\.imageID).compactMap { document.images[$0] }.compactMap(AnnotateImageRecord.init)
    }

    func write(to pasteboard: NSPasteboard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        pasteboard.clearContents()
        pasteboard.setData(data, forType: AnnotateClipboard.pasteboardType)
    }

    static func read(from pasteboard: NSPasteboard) -> AnnotateClipboard? {
        guard let data = pasteboard.data(forType: pasteboardType) else { return nil }
        return try? JSONDecoder().decode(AnnotateClipboard.self, from: data)
    }
}

/// Annotate keeps an editable copy of each history capture it saved, so opening the capture again
/// brings the annotations back as objects instead of flattened pixels. A copy is used only while
/// the capture's revision is the one it was saved with.
enum AnnotateSidecarStore {
    static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("Facet/Annotate Projects", isDirectory: true)
    }()

    static func url(for id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString).appendingPathExtension(AnnotateProjectFile.fileExtension)
    }

    static func save(_ document: AnnotateDocument, for item: CaptureItem) {
        let url = url(for: item.id)
        let revision = item.revision
        // PNG-encoding a large capture takes a moment; keep it off the main thread.
        queue.async {
            guard let data = try? AnnotateProjectFile.encode(document, historyRevision: revision) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// One serial queue, so an older copy never lands after a newer one.
    private static let queue = DispatchQueue(label: "io.target1m.facet.annotate-sidecars", qos: .utility)

    static func load(for item: CaptureItem) -> AnnotateDocument? {
        let url = url(for: item.id)
        guard let data = try? Data(contentsOf: url),
              let payload = try? AnnotateProjectFile.decodePayload(data) else { return nil }
        guard payload.historyRevision == item.revision,
              let document = try? AnnotateProjectFile.document(from: payload) else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return document
    }

    /// Removes copies whose capture is gone from history.
    static func cleanUp(keeping ids: Set<UUID>) {
        DispatchQueue.global(qos: .utility).async {
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
            for file in files where file.pathExtension == AnnotateProjectFile.fileExtension {
                if let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !ids.contains(id) {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }
}

/// A named background style saved from the background panel.
struct AnnotateBackgroundPreset: Codable, Equatable {
    var name: String
    var background: AnnotateBackground
}

/// Saved background presets (`annotate.backgroundPresets`), the preset applied to every image
/// opened in Annotate (`annotate.autoApplyPreset`) and the last background used.
enum AnnotateBackgroundPresets {
    static let presetsKey = "annotate.backgroundPresets"
    static let autoApplyKey = "annotate.autoApplyPreset"
    static let lastKey = "annotate.lastBackground"

    static var all: [AnnotateBackgroundPreset] {
        get {
            guard let data = UserDefaults.standard.data(forKey: presetsKey) else { return [] }
            return (try? JSONDecoder().decode([AnnotateBackgroundPreset].self, from: data)) ?? []
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: presetsKey) }
        }
    }

    /// Name of the preset applied to every image opened in Annotate, nil for none.
    static var autoApplyName: String? {
        get {
            let name = UserDefaults.standard.string(forKey: autoApplyKey) ?? ""
            return name.isEmpty ? nil : name
        }
        set {
            if let newValue, !newValue.isEmpty {
                UserDefaults.standard.set(newValue, forKey: autoApplyKey)
            } else {
                UserDefaults.standard.removeObject(forKey: autoApplyKey)
            }
        }
    }

    static var autoApplyPreset: AnnotateBackgroundPreset? {
        guard let name = autoApplyName else { return nil }
        return all.first { $0.name == name }
    }

    static func save(_ preset: AnnotateBackgroundPreset) {
        var presets = all
        if let index = presets.firstIndex(where: { $0.name == preset.name }) {
            presets[index] = preset
        } else {
            presets.append(preset)
        }
        all = presets
    }

    static func remove(named name: String) {
        all = all.filter { $0.name != name }
        if autoApplyName == name { autoApplyName = nil }
    }

    /// The background the tool starts with when it is turned on.
    static var last: AnnotateBackground {
        get {
            guard let data = UserDefaults.standard.data(forKey: lastKey),
                  let background = try? JSONDecoder().decode(AnnotateBackground.self, from: data) else {
                var background = AnnotateBackground()
                background.style.padding = 48
                background.style.cornerRadius = 12
                background.style.shadow = 0.5
                return background
            }
            return background
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: lastKey) }
        }
    }
}
