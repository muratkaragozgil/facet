import AppKit

/// Area and window captures that last only until they are pasted (Settings → General → After a
/// screenshot). The image goes straight to the clipboard and its Quick Access card shows; the
/// first paste closes the card and deletes the capture. Closing the card unused deletes it too.
/// Save, Save As, Annotate and Pin on the card keep it as a normal capture.
///
/// The clipboard serves the image from memory, only when an app asks for it: that request is how
/// Facet knows it was pasted. It is marked transient, so clipboard managers that follow the
/// nspasteboard.org conventions leave it out of their history, and it stays on this Mac
/// (no Universal Clipboard).
enum PasteOnce {
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

    /// The provider behind what is on the clipboard now, while it is ours.
    private static var provider: Provider?

    /// Starts a paste-once capture: clipboard first, then its card.
    static func begin(_ item: CaptureItem) {
        guard copy(item) else {
            Toast.error("Couldn't copy the capture")
            QuickAccessController.shared.show(item)
            return
        }
        QuickAccessController.shared.show(item)
    }

    /// Puts the capture on the clipboard so that its first paste is noticed.
    @discardableResult
    static func copy(_ item: CaptureItem) -> Bool {
        guard let pngData = try? Data(contentsOf: item.fileURL) else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        let entry = NSPasteboardItem()
        let provider = Provider(itemID: item.id, pngData: pngData)
        entry.setDataProvider(provider, forTypes: [.png, .tiff])
        entry.setData(Data(), forType: transientType)
        guard pasteboard.writeObjects([entry]) else { return false }
        self.provider = provider
        return true
    }

    /// Whether the item is a paste-once capture that nothing has kept yet.
    static func isTemporary(_ id: UUID) -> Bool {
        HistoryStore.shared.item(id: id)?.temporary == true
    }

    /// An action on the card wants the capture: it stays in history like any other.
    static func keep(_ id: UUID) {
        guard var item = HistoryStore.shared.item(id: id), item.temporary == true else { return }
        item.temporary = nil
        HistoryStore.shared.update(item)
    }

    /// Its card closed: unless something kept it, the capture goes. The clipboard still has it.
    static func cardDidClose(_ id: UUID) {
        discard(id)
    }

    fileprivate static func didPaste(_ id: UUID) {
        QuickAccessController.shared.close(itemID: id)
        discard(id)
    }

    private static func discard(_ id: UUID) {
        guard let item = HistoryStore.shared.item(id: id), item.temporary == true else { return }
        HistoryStore.shared.remove(item)
    }

    fileprivate static func providerFinished(_ finished: Provider) {
        if provider === finished { provider = nil }
    }

    /// Hands the image to whichever app pastes it, and reports the first paste.
    fileprivate final class Provider: NSObject, NSPasteboardItemDataProvider {
        let itemID: UUID
        private var pngData: Data?
        private var reported = false

        init(itemID: UUID, pngData: Data) {
            self.itemID = itemID
            self.pngData = pngData
        }

        func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
            guard let pngData else { return }
            if type == .png {
                item.setData(pngData, forType: .png)
            } else if type == .tiff, let tiff = NSImage(data: pngData)?.tiffRepresentation {
                item.setData(tiff, forType: .tiff)
            }
            guard !reported else { return }
            reported = true
            let id = itemID
            DispatchQueue.main.async { PasteOnce.didPaste(id) }
        }

        func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
            pngData = nil
            DispatchQueue.main.async { PasteOnce.providerFinished(self) }
        }
    }
}
