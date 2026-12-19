import AppKit
import SwiftUI

/// Capture History: every capture kept for the retention period, filterable, restorable.
final class HistoryWindowController: NSWindowController {
    static let shared = HistoryWindowController()

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Capture History"
        window.titlebarAppearsTransparent = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 560, height: 400)
        window.contentView = NSHostingView(rootView: HistoryView())
        window.center()
        window.setFrameAutosaveName("FacetHistoryWindow")
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        guard let window else { return }
        AppActivation.track(window)
    }
}

private enum HistoryFilter: String, CaseIterable, Identifiable {
    case all, screenshots, scrolling, recordings, gifs
    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "All"
        case .screenshots: return "Screenshots"
        case .scrolling: return "Scrolling"
        case .recordings: return "Recordings"
        case .gifs: return "GIFs"
        }
    }

    func matches(_ item: CaptureItem) -> Bool {
        switch self {
        case .all: return true
        case .screenshots: return [.area, .window, .fullscreen, .imported].contains(item.kind)
        case .scrolling: return item.kind == .scrolling
        case .recordings: return item.kind == .recording
        case .gifs: return item.kind == .gif
        }
    }
}

private struct HistoryView: View {
    @ObservedObject private var store = HistoryStore.shared
    @State private var filter: HistoryFilter = .all
    @State private var confirmClear = false

    private var items: [CaptureItem] { store.items.filter(filter.matches) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("", selection: $filter) {
                    ForEach(HistoryFilter.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 460)
                Spacer()
                Text("\(items.count) capture\(items.count == 1 ? "" : "s") · kept \(Prefs.historyRetention.title.lowercased())")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button(role: .destructive) { confirmClear = true } label: {
                    Label("Clear", systemImage: "trash")
                }
                .disabled(store.items.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Divider()
            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(store.items.isEmpty ? "No captures yet" : "Nothing here for this filter")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text("Press ⇧⌘4 to capture an area.")
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 16)], spacing: 18) {
                        ForEach(items) { item in
                            HistoryCell(item: item)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 400)
        .confirmationDialog("Delete every capture in history?", isPresented: $confirmClear) {
            Button("Delete All Captures", role: .destructive) { store.removeAll() }
        } message: {
            Text("Files you saved elsewhere stay where they are.")
        }
    }
}

private struct HistoryCell: View {
    let item: CaptureItem
    @State private var thumbnail: NSImage?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color(nsColor: .underPageBackgroundColor))
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .padding(6)
                } else {
                    ProgressView().controlSize(.small)
                }
                if item.isVideo {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white.opacity(0.9))
                        .shadow(radius: 4)
                }
            }
            .frame(height: 140)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(hovering ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.08), lineWidth: hovering ? 2 : 1)
            )
            HStack(spacing: 5) {
                Image(systemName: item.kind.symbol).foregroundStyle(.secondary)
                Text(item.kind.title).fontWeight(.medium)
                Spacer()
                Text(item.sizeDescription).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.caption)
            Text(item.createdAt, format: .dateTime.day().month(.abbreviated).hour().minute())
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { open() }
        .onAppear(perform: load)
        .onChange(of: item.revision) { load() }
        .onDrag {
            if let url = Exporter.namedCopy(of: item), let provider = NSItemProvider(contentsOf: url) { return provider }
            return NSItemProvider()
        }
        .contextMenu {
            Button(item.isImage ? "Annotate" : (item.isVideo ? "Edit Video…" : "Open")) { open() }
            if item.isVideo, Features.studio?.canOpen(videoURL: item.fileURL) == true {
                Button("Open in Studio…") { Features.studio?.open(videoURL: item.fileURL, item: item) }
            }
            Divider()
            Button("Copy") { Exporter.copy(item) }
            Button("Save") { Exporter.save(item) }
            Button("Save As…") { Exporter.saveAs(item) }
            Divider()
            Button("Show Quick Access Overlay") { QuickAccessController.shared.show(item) }
            if item.isImage {
                Button("Pin to Screen") { PinController.shared.pin(item: item) }
                Button("Copy Text") { if let loaded = item.loadImage() { TextRecognizer.copyText(from: loaded.image) } }
            }
            Button("Show in Finder") {
                if let url = item.savedURL, FileManager.default.fileExists(atPath: url.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } else if let url = Exporter.namedCopy(of: item) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            Divider()
            Button("Delete", role: .destructive) { HistoryStore.shared.remove(item) }
        }
    }

    private func load() {
        HistoryStore.shared.thumbnail(for: item, maxPixels: 520) { thumbnail = $0 }
    }

    private func open() {
        if item.isImage {
            CapturePipeline.shared.openAnnotate(item: item)
        } else if item.isVideo {
            Features.recording?.openEditor(videoURL: item.fileURL, item: item)
        } else if let url = Exporter.namedCopy(of: item) {
            NSWorkspace.shared.open(url)
        }
    }
}
