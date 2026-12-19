import AppKit

/// Annotate's entry point. Register it at launch with `Features.annotate = AnnotateModule.shared`.
/// One editor window per capture or file: opening the same one again brings its window forward.
final class AnnotateModule: AnnotateFeature {
    static let shared = AnnotateModule()

    /// Open editors. Main thread only.
    private var controllers: [AnnotateWindowController] = []
    private var cleanedUp = false

    private init() {}

    /// The editors that are open (for tests and diagnostics).
    var openEditors: [AnnotateWindowController] { controllers }

    /// Whether an open editor has changes that were not saved (for a quit confirmation).
    var hasUnsavedChanges: Bool { controllers.contains { $0.editor.isDirty } }

    func open(image: CGImage, scale: CGFloat, item: CaptureItem?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { AnnotateModule.shared.open(image: image, scale: scale, item: item) }
            return
        }
        MainActor.assumeIsolated {
            openImage(image, scale: scale, item: item)
        }
    }

    func open(fileURL: URL) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { AnnotateModule.shared.open(fileURL: fileURL) }
            return
        }
        MainActor.assumeIsolated {
            openFile(fileURL)
        }
    }

    // MARK: Opening

    @MainActor
    private func openImage(_ image: CGImage, scale: CGFloat, item passed: CaptureItem?) {
        cleanUpOnce()
        if let passed, let existing = controllers.first(where: { $0.item?.id == passed.id }) {
            existing.present()
            return
        }
        var image = image
        var scale = scale
        var item = passed
        // A card or pin may hold an older revision of the capture; use the current one.
        if let passed, let current = HistoryStore.shared.item(id: passed.id), current.revision != passed.revision {
            item = current
            if let loaded = current.loadImage() {
                image = loaded.image
                scale = loaded.scale
            }
        }
        let document: AnnotateDocument
        var autoPreset = false
        if let item, let saved = AnnotateSidecarStore.load(for: item) {
            // Annotate saved this capture before: its annotations come back editable.
            document = saved
        } else {
            document = AnnotateDocument(image: image, scale: scale)
            autoPreset = true
        }
        let name = item.map(Self.title(for:)) ?? "Screenshot"
        let controller = AnnotateWindowController(document: document, item: item, sourceURL: nil, projectURL: nil, name: name)
        if autoPreset { Self.applyAutoPreset(in: controller) }
        present(controller)
    }

    @MainActor
    private func openFile(_ url: URL) {
        cleanUpOnce()
        let file = url.standardizedFileURL
        if let existing = controllers.first(where: { $0.sourceURL == file || $0.projectURL == file }) {
            existing.present()
            return
        }
        if file.pathExtension.lowercased() == AnnotateProjectFile.fileExtension {
            do {
                let document = try AnnotateProjectFile.read(from: file)
                let name = file.deletingPathExtension().lastPathComponent
                present(AnnotateWindowController(document: document, item: nil, sourceURL: nil, projectURL: file, name: name))
            } catch {
                Toast.error("Couldn't open the project", detail: error.localizedDescription)
            }
            return
        }
        // A file from history opens as that capture, so saving updates it.
        if let item = HistoryStore.shared.items.first(where: { $0.fileURL.standardizedFileURL == file }),
           let loaded = item.loadImage() {
            openImage(loaded.image, scale: loaded.scale, item: item)
            return
        }
        guard let loaded = AnnotateImageOps.loadOriented(from: file) else {
            Toast.error("Couldn't open the image", detail: file.lastPathComponent)
            return
        }
        let document = AnnotateDocument(image: loaded.image, scale: loaded.scale)
        let name = file.deletingPathExtension().lastPathComponent
        let controller = AnnotateWindowController(document: document, item: nil, sourceURL: file, projectURL: nil, name: name)
        Self.applyAutoPreset(in: controller)
        present(controller)
    }

    @MainActor
    private func present(_ controller: AnnotateWindowController) {
        controllers.append(controller)
        controller.onClose = { [weak self, weak controller] in
            self?.controllers.removeAll { $0 === controller }
        }
        controller.present()
    }

    /// The preset chosen in the background panel for every image opened in Annotate. It is an
    /// ordinary change: Done and Save keep it, ⌘Z takes it off.
    @MainActor
    private static func applyAutoPreset(in controller: AnnotateWindowController) {
        guard controller.editor.document.background == nil, let preset = AnnotateBackgroundPresets.autoApplyPreset else { return }
        controller.editor.setBackground(preset.background, name: "Apply \(preset.name)")
    }

    private static func title(for item: CaptureItem) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return "\(item.kind.fileLabel) · \(formatter.string(from: item.createdAt))"
    }

    /// Drops editable copies of captures that are gone from history (once per launch).
    private func cleanUpOnce() {
        guard !cleanedUp else { return }
        cleanedUp = true
        AnnotateSidecarStore.cleanUp(keeping: Set(HistoryStore.shared.items.map(\.id)))
    }
}
