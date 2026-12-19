import AppKit

/// What to do with one capture instead of the after-capture settings (URL scheme `action=`,
/// All-In-One buttons).
enum AfterCaptureAction: String {
    case overlay, copy, save, annotate, pin
}

/// Everything that happens after pixels are captured: history, the shutter sound and the
/// after-capture actions from Settings → General.
final class CapturePipeline {
    static let shared = CapturePipeline()

    /// A finished screenshot.
    func handle(image: CGImage, scale: CGFloat, kind: CaptureKind, action: AfterCaptureAction? = nil, playSound: Bool = true) {
        var image = image
        var scale = scale
        if Prefs.scaleRetinaTo1x, scale > 1, let scaled = image.scaled(by: 1 / scale) {
            image = scaled
            scale = 1
        }
        if Prefs.convertToSRGB, let converted = image.convertedToSRGB() {
            image = converted
        }
        if playSound { Sounds.shutter() }
        let pasteOnce = action == nil && Prefs.afterCapturePasteOnce && (kind == .area || kind == .window)
        guard let item = HistoryStore.shared.add(image: image, scale: scale, kind: kind, temporary: pasteOnce) else {
            Toast.error("Couldn't keep the screenshot", detail: "Facet could not write to its history folder.")
            return
        }
        if pasteOnce {
            PasteOnce.begin(item)
            return
        }
        perform(item: item, image: image, scale: scale, action: action)
    }

    /// A finished recording or GIF (the file is moved into history).
    func handle(mediaAt url: URL, kind: CaptureKind, scale: CGFloat = 2) {
        guard let item = HistoryStore.shared.add(mediaAt: url, kind: kind, scale: scale) else {
            Toast.error("Couldn't keep the recording", detail: url.lastPathComponent)
            return
        }
        var showedSomething = false
        if Prefs.afterRecordingCopy { Exporter.copy(item, silent: true); showedSomething = true }
        if Prefs.afterRecordingSave { Exporter.save(item, silent: !Prefs.afterRecordingCopy); showedSomething = true }
        if Prefs.afterRecordingOverlay || !showedSomething { QuickAccessController.shared.show(item) }
    }

    private func perform(item: CaptureItem, image: CGImage, scale: CGFloat, action: AfterCaptureAction?) {
        if let action {
            switch action {
            case .overlay: QuickAccessController.shared.show(item)
            case .copy: Exporter.copy(item)
            case .save: Exporter.save(item)
            case .annotate: openAnnotate(item: item, image: image, scale: scale)
            case .pin: PinController.shared.pin(image: image, scale: scale, item: item)
            }
            return
        }
        var didSomething = false
        if Prefs.afterCaptureCopy { Exporter.copy(item, silent: Prefs.afterCaptureOverlay); didSomething = true }
        if Prefs.afterCaptureSave { Exporter.save(item, silent: Prefs.afterCaptureOverlay); didSomething = true }
        if Prefs.afterCapturePin { PinController.shared.pin(image: image, scale: scale, item: item); didSomething = true }
        if Prefs.afterCaptureAnnotate { openAnnotate(item: item, image: image, scale: scale); didSomething = true }
        if Prefs.afterCaptureOverlay || !didSomething { QuickAccessController.shared.show(item) }
    }

    func openAnnotate(item: CaptureItem, image: CGImage? = nil, scale: CGFloat? = nil) {
        guard let annotate = Features.annotate else {
            Toast.error("Annotate isn't available")
            return
        }
        if let image, let scale {
            annotate.open(image: image, scale: scale, item: item)
        } else if let loaded = item.loadImage() {
            annotate.open(image: loaded.image, scale: loaded.scale, item: item)
        }
    }
}
