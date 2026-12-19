import AppKit
import UniformTypeIdentifiers

/// File names from the template in Settings → General.
enum FileNamer {
    /// Tokens: {type} {date} {time} {yyyy} {MM} {dd} {HH} {mm} {ss} {counter} {width} {height}.
    static func baseName(kind: CaptureKind, date: Date = Date(), pixelSize: CGSize? = nil, scale: CGFloat = 1, template: String = Prefs.fileNameTemplate) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        func part(_ format: String) -> String { f.dateFormat = format; return f.string(from: date) }
        var name = template.isEmpty ? "{type} {date} at {time}" : template
        let replacements: [String: String] = [
            "{type}": kind.fileLabel,
            "{date}": part("yyyy-MM-dd"),
            "{time}": part("HH.mm.ss"),
            "{yyyy}": part("yyyy"),
            "{MM}": part("MM"),
            "{dd}": part("dd"),
            "{HH}": part("HH"),
            "{mm}": part("mm"),
            "{ss}": part("ss"),
            "{width}": pixelSize.map { String(Int($0.width)) } ?? "",
            "{height}": pixelSize.map { String(Int($0.height)) } ?? "",
        ]
        for (token, value) in replacements { name = name.replacingOccurrences(of: token, with: value) }
        if name.contains("{counter}") {
            let counter = Prefs.fileCounter
            Prefs.fileCounter = counter + 1
            name = name.replacingOccurrences(of: "{counter}", with: String(counter))
        }
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = kind.fileLabel }
        if Prefs.addRetinaSuffix, scale >= 2, kind != .recording, kind != .gif { name += "@\(Int(scale))x" }
        return name
    }

    static func baseName(for item: CaptureItem) -> String {
        baseName(kind: item.kind, date: item.createdAt, pixelSize: CGSize(width: item.pixelWidth, height: item.pixelHeight), scale: CGFloat(item.scale))
    }

    /// `directory/base.ext`, or `base 2.ext`, `base 3.ext` … if taken.
    static func uniqueURL(in directory: URL, base: String, ext: String) -> URL {
        let fm = FileManager.default
        var url = directory.appendingPathComponent(base).appendingPathExtension(ext)
        var n = 2
        while fm.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return url
    }
}

/// Copy, Save, Save As and drag files for captures and for images that are not in history yet.
enum Exporter {
    // MARK: Copy

    static func copy(_ item: CaptureItem, silent: Bool = false) {
        if item.isImage, let data = try? Data(contentsOf: item.fileURL) {
            writeImageToPasteboard(pngData: data)
        } else {
            let url = namedCopy(of: item) ?? item.fileURL
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.writeObjects([url as NSURL])
        }
        if !silent { Toast.show("Copied to clipboard", symbol: "doc.on.doc.fill") }
    }

    static func copy(image: CGImage, scale: CGFloat, silent: Bool = false) {
        guard let data = image.pngData(scale: scale) else { return }
        writeImageToPasteboard(pngData: data)
        if !silent { Toast.show("Copied to clipboard", symbol: "doc.on.doc.fill") }
    }

    static func copy(text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private static func writeImageToPasteboard(pngData: Data) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let entry = NSPasteboardItem()
        entry.setData(pngData, forType: .png)
        entry.setDataProvider(TIFFProvider(pngData: pngData), forTypes: [.tiff])
        pasteboard.writeObjects([entry])
    }

    /// Makes TIFF only when an app asks for it (big for Retina screenshots).
    private final class TIFFProvider: NSObject, NSPasteboardItemDataProvider {
        let pngData: Data
        init(pngData: Data) { self.pngData = pngData }
        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            if let tiff = NSImage(data: pngData)?.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        }
    }

    // MARK: Save

    /// Saves to the save location under the template name, in the chosen image format.
    @discardableResult
    static func save(_ item: CaptureItem, silent: Bool = false) -> URL? {
        var base = FileNamer.baseName(for: item)
        if Prefs.askForName {
            guard let name = askForName(base) else { return nil }
            base = name
        }
        let directory = Prefs.saveLocationURL
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let ext = item.isImage ? Prefs.imageFormat.fileExtension : item.fileURL.pathExtension
        let url = FileNamer.uniqueURL(in: directory, base: base, ext: ext)
        guard write(item, to: url, format: item.isImage ? Prefs.imageFormat : nil) else {
            Toast.error("Couldn't save", detail: url.deletingLastPathComponent().path)
            return nil
        }
        var updated = HistoryStore.shared.item(id: item.id) ?? item
        updated.savedPath = url.path
        HistoryStore.shared.update(updated)
        if !silent { showSaved(url) }
        return url
    }

    /// Lets the user choose the place, name and (for images) format.
    @discardableResult
    static func saveAs(_ item: CaptureItem) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = FileNamer.baseName(for: item)
        panel.directoryURL = Prefs.saveLocationURL
        panel.canCreateDirectories = true
        var formatPopup: NSPopUpButton?
        if item.isImage {
            let popup = NSPopUpButton()
            ImageFormat.allCases.forEach { popup.addItem(withTitle: $0.title) }
            popup.selectItem(at: ImageFormat.allCases.firstIndex(of: Prefs.imageFormat) ?? 0)
            panel.allowedContentTypes = [Prefs.imageFormat.utType]
            let target = PopupTarget { index in panel.allowedContentTypes = [ImageFormat.allCases[index].utType] }
            popup.target = target
            popup.action = #selector(PopupTarget.changed(_:))
            objc_setAssociatedObject(popup, &PopupTarget.key, target, .OBJC_ASSOCIATION_RETAIN)
            panel.accessoryView = labeled(popup, "Format:")
            formatPopup = popup
        } else {
            panel.allowedContentTypes = [UTType(filenameExtension: item.fileURL.pathExtension) ?? .movie]
        }
        AppActivation.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let format = formatPopup.map { ImageFormat.allCases[max(0, $0.indexOfSelectedItem)] }
        guard write(item, to: url, format: format) else {
            Toast.error("Couldn't save", detail: url.path)
            return nil
        }
        var updated = HistoryStore.shared.item(id: item.id) ?? item
        updated.savedPath = url.path
        HistoryStore.shared.update(updated)
        showSaved(url)
        return url
    }

    /// Saves an image that is not in history (for example from Annotate) to the save location.
    @discardableResult
    static func save(image: CGImage, scale: CGFloat, kind: CaptureKind = .area, baseName: String? = nil, silent: Bool = false) -> URL? {
        var base = baseName ?? FileNamer.baseName(kind: kind, pixelSize: CGSize(width: image.width, height: image.height), scale: scale)
        if Prefs.askForName {
            guard let name = askForName(base) else { return nil }
            base = name
        }
        let directory = Prefs.saveLocationURL
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let format = Prefs.imageFormat
        let url = FileNamer.uniqueURL(in: directory, base: base, ext: format.fileExtension)
        guard let data = image.encoded(as: format, quality: Prefs.jpegQuality, scale: scale),
              (try? data.write(to: url, options: .atomic)) != nil else {
            Toast.error("Couldn't save", detail: directory.path)
            return nil
        }
        if !silent { showSaved(url) }
        return url
    }

    /// Save panel for an image that is not in history.
    @discardableResult
    static func saveAs(image: CGImage, scale: CGFloat, suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.directoryURL = Prefs.saveLocationURL
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [Prefs.imageFormat.utType]
        let popup = NSPopUpButton()
        ImageFormat.allCases.forEach { popup.addItem(withTitle: $0.title) }
        popup.selectItem(at: ImageFormat.allCases.firstIndex(of: Prefs.imageFormat) ?? 0)
        let target = PopupTarget { index in panel.allowedContentTypes = [ImageFormat.allCases[index].utType] }
        popup.target = target
        popup.action = #selector(PopupTarget.changed(_:))
        objc_setAssociatedObject(popup, &PopupTarget.key, target, .OBJC_ASSOCIATION_RETAIN)
        panel.accessoryView = labeled(popup, "Format:")
        AppActivation.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let format = ImageFormat.allCases[max(0, popup.indexOfSelectedItem)]
        guard let data = image.encoded(as: format, quality: Prefs.jpegQuality, scale: scale),
              (try? data.write(to: url, options: .atomic)) != nil else {
            Toast.error("Couldn't save", detail: url.path)
            return nil
        }
        showSaved(url)
        return url
    }

    private static func write(_ item: CaptureItem, to url: URL, format: ImageFormat?) -> Bool {
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        if let format, item.isImage, format != .png {
            guard let loaded = CGImage.load(from: item.fileURL),
                  let data = loaded.image.encoded(as: format, quality: Prefs.jpegQuality, scale: CGFloat(item.scale)) else { return false }
            return (try? data.write(to: url, options: .atomic)) != nil
        }
        return (try? fm.copyItem(at: item.fileURL, to: url)) != nil
    }

    private static func showSaved(_ url: URL) {
        Toast.show("Saved", detail: url.lastPathComponent, symbol: "square.and.arrow.down.fill") {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    /// Asks for a file name. Nil when cancelled.
    static func askForName(_ suggested: String) -> String? {
        let alert = NSAlert()
        alert.messageText = "Save as"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: suggested)
        field.frame = NSRect(x: 0, y: 0, width: 320, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        AppActivation.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? suggested : name
    }

    // MARK: Files for drag and drop

    private static let shareFolder: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let url = base.appendingPathComponent("io.target1m.facet/Share", isDirectory: true)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    /// A copy of the capture with its readable name (for dragging into other apps, and for pasting
    /// videos), in the chosen image format.
    static func namedCopy(of item: CaptureItem) -> URL? {
        let folder = shareFolder.appendingPathComponent("\(item.id.uuidString)-\(item.revision)", isDirectory: true)
        let ext = item.isImage ? Prefs.imageFormat.fileExtension : item.fileURL.pathExtension
        let url = folder.appendingPathComponent(FileNamer.baseName(for: item)).appendingPathExtension(ext)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if item.isImage && Prefs.imageFormat != .png {
            guard let loaded = CGImage.load(from: item.fileURL),
                  let data = loaded.image.encoded(as: Prefs.imageFormat, quality: Prefs.jpegQuality, scale: CGFloat(item.scale)),
                  (try? data.write(to: url)) != nil else { return nil }
            return url
        }
        do {
            try FileManager.default.linkItem(at: item.fileURL, to: url)
        } catch {
            guard (try? FileManager.default.copyItem(at: item.fileURL, to: url)) != nil else { return nil }
        }
        return url
    }

    /// A file for dragging an image that is not in history (for example from Annotate).
    static func temporaryFile(image: CGImage, scale: CGFloat, baseName: String) -> URL? {
        let folder = shareFolder.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let format = Prefs.imageFormat
        let url = folder.appendingPathComponent(baseName).appendingPathExtension(format.fileExtension)
        guard let data = image.encoded(as: format, quality: Prefs.jpegQuality, scale: scale),
              (try? data.write(to: url)) != nil else { return nil }
        return url
    }

    // MARK: Helpers

    private static func labeled(_ control: NSView, _ title: String) -> NSView {
        let label = NSTextField(labelWithString: title)
        let stack = NSStackView(views: [label, control])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        return stack
    }
}

/// Target for a popup button in a save panel.
final class PopupTarget: NSObject {
    static var key = 0
    let handler: (Int) -> Void
    init(_ handler: @escaping (Int) -> Void) { self.handler = handler }
    @objc func changed(_ sender: NSPopUpButton) { handler(sender.indexOfSelectedItem) }
}
