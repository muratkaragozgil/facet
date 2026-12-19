import AppKit
import AVFoundation
import Combine

/// Playhead state, kept apart from the editor so the 30 Hz time updates only redraw the timeline.
@MainActor
final class StudioPlaybackModel: ObservableObject {
    @Published var currentTime: Double = 0
    @Published var isPlaying = false
    @Published var isMuted = false
}

/// Facts about a recording that Studio loads once.
struct StudioVideoInfo {
    let duration: Double
    /// Pixels, with the track's transform applied.
    let size: CGSize
    let hasAudio: Bool

    static func load(_ asset: AVAsset) async throws -> StudioVideoInfo {
        let (duration, tracks) = try await asset.load(.duration, .tracks)
        guard let video = tracks.first(where: { $0.mediaType == .video }) else { throw StudioEditorModel.Failure.noVideo }
        let (natural, transform) = try await video.load(.naturalSize, .preferredTransform)
        let rect = CGRect(origin: .zero, size: natural).applying(transform)
        let size = CGSize(width: abs(rect.width).rounded(), height: abs(rect.height).rounded())
        let seconds = duration.seconds
        guard size.width >= 2, size.height >= 2, seconds.isFinite, seconds > 0 else { throw StudioEditorModel.Failure.unreadable }
        return StudioVideoInfo(duration: seconds, size: size, hasAudio: tracks.contains { $0.mediaType == .audio })
    }
}

/// One Studio window's state: the recording, the style settings, the per-recording edits (trim,
/// zooms), the live preview and exports.
@MainActor
final class StudioEditorModel: ObservableObject {
    enum Failure: LocalizedError {
        case noVideo, unreadable

        var errorDescription: String? {
            switch self {
            case .noVideo: return "The file has no video."
            case .unreadable: return "The video couldn't be read."
            }
        }
    }

    enum LoadState: Equatable {
        case loading, ready
        case failed(String)
    }

    enum ExportState: Equatable {
        case idle
        case exporting(progress: Double, toFile: Bool)
    }

    let videoURL: URL
    let item: CaptureItem?
    let log: RecordingEventLog
    let playback = StudioPlaybackModel()
    let player = AVPlayer()
    /// The editor window, for sheets.
    weak var window: NSWindow?

    @Published private(set) var loadState: LoadState = .loading
    @Published private(set) var duration: Double = 0
    @Published private(set) var sourceSize: CGSize = .zero
    @Published private(set) var hasAudio = false
    @Published var settings: StudioSettings {
        didSet { settingsChanged(from: oldValue) }
    }
    @Published private(set) var segments: [StudioZoomSegment] = [] {
        didSet { if segments != oldValue { scheduleRebuild() } }
    }
    @Published private(set) var trimStart: Double = 0
    @Published private(set) var trimEnd: Double = 0
    @Published var selectedSegmentID: UUID?
    @Published private(set) var wallpaperThumbnail: NSImage?
    @Published private(set) var exportState: ExportState = .idle

    /// Click times, for the timeline.
    let clickTimes: [Double]

    private let asset: AVURLAsset
    private var playerItem: AVPlayerItem?
    private let previewBox = StudioRenderBox()
    private var composition: AVMutableVideoComposition?
    private var compositionKey: CompositionKey?
    private var compositionTask: Task<Void, Never>?
    private var tracks: StudioCursorData?
    private var backdropCache: (key: BackdropKey, backdrop: StudioRenderPlan.Backdrop)?
    private var wallpaper: CGImage?
    private var wallpaperFailed = false
    private var rebuildScheduled = false
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var wallpaperTask: Task<Void, Never>?
    private var seekInFlight = false
    private var pendingSeek: CMTime?
    private var saveWork: DispatchWorkItem?

    private struct CompositionKey: Equatable {
        var size: CGSize
        var frameRate: Int
    }

    private struct BackdropKey: Equatable {
        var canvas: CGSize
        var source: CGSize
        var style: BackgroundStyle
        var wallpaper: ObjectIdentifier?
    }

    init(videoURL: URL, item: CaptureItem?, log: RecordingEventLog) {
        self.videoURL = videoURL
        self.item = item
        self.log = log
        asset = AVURLAsset(url: videoURL)
        settings = StudioSettings.loadLast()
        clickTimes = log.clicks.map(\.t).filter(\.isFinite).sorted()
        player.preventsDisplaySleepDuringVideoPlayback = true
    }

    // MARK: State for the UI

    var isReady: Bool { loadState == .ready }

    var isExporting: Bool {
        if case .exporting = exportState { return true }
        return false
    }

    var exportProgress: Double {
        if case .exporting(let progress, _) = exportState { return progress }
        return 0
    }

    /// The log has pointer positions (needed for drawing the pointer).
    var hasCursorData: Bool { !log.cursor.isEmpty }
    /// The recording already shows the pointer, so Studio must not draw a second one.
    var cursorIsInVideo: Bool { !log.cursorHiddenInVideo }
    var hasClicks: Bool { !clickTimes.isEmpty }

    /// The recorded area in points (the log's space).
    var areaSize: CGSize {
        if log.areaSize.width > 0, log.areaSize.height > 0 { return log.areaSize }
        let scale = log.scale > 0 ? CGFloat(log.scale) : 1
        return CGSize(width: sourceSize.width / scale, height: sourceSize.height / scale)
    }

    /// Segments shown in the list and on the timeline (auto zooms only while Auto zoom is on).
    var visibleSegments: [StudioZoomSegment] {
        segments.filter { !$0.isAuto || settings.autoZoom }.sorted { $0.start < $1.start }
    }

    var autoSegmentCount: Int { segments.filter(\.isAuto).count }

    var isTrimmed: Bool { trimStart > 0.001 || trimEnd < duration - 0.001 }

    /// The export size with the current settings (or another resolution or codec).
    func outputSize(resolution: StudioResolution? = nil, codec: StudioCodec? = nil) -> CGSize {
        StudioGeometry.outputSize(
            sourceSize: sourceSize, aspect: settings.background.aspect,
            resolution: resolution ?? settings.resolution, codec: codec ?? settings.codec
        )
    }

    /// H.264 can't take the chosen size, so the export is scaled down to fit.
    var isLimitedByCodec: Bool {
        settings.codec == .h264 && outputSize() != outputSize(codec: .hevc)
    }

    // MARK: Loading

    func load() {
        guard loadTask == nil else { return }
        loadTask = Task { [weak self] in
            guard let asset = self?.asset else { return }
            do {
                let info = try await StudioVideoInfo.load(asset)
                await self?.start(with: info)
            } catch {
                self?.loadState = .failed(error.localizedDescription)
            }
        }
    }

    private func start(with info: StudioVideoInfo) async {
        duration = info.duration
        sourceSize = info.size
        hasAudio = info.hasAudio
        trimStart = 0
        trimEnd = info.duration
        segments = StudioZoomPlanner.autoSegments(clicks: log.clicks, areaSize: areaSize, duration: info.duration)
        if settings.background.fill == .wallpaper { fetchWallpaper() }

        guard let plan = makePlan(canvasSize: StudioGeometry.previewSize(for: outputSize())) else {
            loadState = .failed(Failure.unreadable.localizedDescription)
            return
        }
        previewBox.plan = plan
        let key = CompositionKey(size: plan.geometry.canvasSize, frameRate: settings.frameRate.rawValue)
        do {
            let composition = try await StudioComposition.make(asset: asset, box: previewBox, renderSize: key.size, frameRate: key.frameRate)
            let item = AVPlayerItem(asset: asset)
            item.videoComposition = composition
            item.seekingWaitsForVideoCompositionRendering = true
            self.composition = composition
            compositionKey = key
            playerItem = item
            player.replaceCurrentItem(with: item)
            applyTrimToPlayer()
            observePlayer()
            loadState = .ready
        } catch {
            loadState = .failed(error.localizedDescription)
        }
    }

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.seekInFlight else { return }
                let seconds = time.seconds
                if seconds.isFinite { self.playback.currentTime = seconds }
            }
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.playback.isPlaying = self.player.timeControlStatus != .paused
                }
            }
        }
    }

    /// Stops everything; the window is closing.
    func close() {
        exportTask?.cancel()
        compositionTask?.cancel()
        wallpaperTask?.cancel()
        loadTask?.cancel()
        saveWork?.cancel()
        settings.save()
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObservation = nil
        player.replaceCurrentItem(with: nil)
        previewBox.plan = nil
    }

    // MARK: Settings and the preview

    private func settingsChanged(from old: StudioSettings) {
        guard settings != old else { return }
        if settings.background.fill == .wallpaper, wallpaper == nil { fetchWallpaper() }
        scheduleSave()
        scheduleRebuild()
    }

    /// Puts the defaults back (keeps the export format).
    func resetStyle() {
        var fresh = StudioSettings()
        fresh.codec = settings.codec
        fresh.frameRate = settings.frameRate
        fresh.resolution = settings.resolution
        settings = fresh
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.settings.save() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Coalesces changes into one rebuild per run loop pass (slider drags send many).
    private func scheduleRebuild() {
        guard isReady, !rebuildScheduled else { return }
        rebuildScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.rebuildScheduled = false
                self.rebuildPreview()
            }
        }
    }

    private func rebuildPreview() {
        guard isReady, let plan = makePlan(canvasSize: StudioGeometry.previewSize(for: outputSize())) else { return }
        previewBox.plan = plan
        let key = CompositionKey(size: plan.geometry.canvasSize, frameRate: settings.frameRate.rawValue)
        if key != compositionKey {
            compositionKey = key
            rebuildComposition(key)
        } else {
            refreshPausedFrame()
        }
    }

    /// A new render size or frame rate needs a new composition.
    private func rebuildComposition(_ key: CompositionKey) {
        compositionTask?.cancel()
        compositionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let composition = try await StudioComposition.make(asset: self.asset, box: self.previewBox, renderSize: key.size, frameRate: key.frameRate)
                guard !Task.isCancelled, self.compositionKey == key else { return }
                self.composition = composition
                self.playerItem?.videoComposition = composition
            } catch {
                NSLog("Facet Studio: could not rebuild the preview: \(error)")
            }
        }
    }

    /// While playing, the next frame picks up the new plan by itself. A paused player keeps its
    /// last frame; handing it a copy of the composition makes it render that frame again (seeking
    /// to the same time does not).
    private func refreshPausedFrame() {
        guard !playback.isPlaying, let composition, let item = playerItem else { return }
        item.videoComposition = composition.mutableCopy() as? AVVideoComposition
    }

    private func makePlan(canvasSize: CGSize, cachingBackdrop: Bool = true) -> StudioRenderPlan? {
        guard sourceSize.width > 0, duration > 0 else { return nil }
        let style = settings.background
        let geometry = StudioGeometry(sourceSize: sourceSize, areaSize: areaSize, canvasSize: canvasSize, style: style)
        let fillWallpaper = style.fill == .wallpaper ? wallpaper : nil
        let key = BackdropKey(canvas: canvasSize, source: sourceSize, style: style, wallpaper: fillWallpaper.map { ObjectIdentifier($0) })
        let backdrop: StudioRenderPlan.Backdrop
        if cachingBackdrop, let cached = backdropCache, cached.key == key {
            backdrop = cached.backdrop
        } else {
            backdrop = StudioRenderPlan.Backdrop(geometry: geometry, style: style, wallpaper: fillWallpaper)
            if cachingBackdrop { backdropCache = (key, backdrop) }
        }
        return StudioRenderPlan.make(
            settings: settings, geometry: geometry, tracks: currentTracks(),
            segments: segments, drawsCursor: log.cursorHiddenInVideo, backdrop: backdrop
        )
    }

    /// Cursor tracks only change with the smoothing setting.
    private func currentTracks() -> StudioCursorData {
        if let tracks, tracks.smoothing == settings.cursorSmoothing { return tracks }
        let fresh = StudioCursorData(log: log, areaSize: areaSize, duration: duration, smoothing: settings.cursorSmoothing)
        tracks = fresh
        return fresh
    }

    // MARK: Background choices

    private func fetchWallpaper() {
        guard wallpaperTask == nil, !wallpaperFailed else { return }
        let displayID = (window?.screen ?? NSScreen.underMouse).displayID
        wallpaperTask = Task { [weak self] in
            let image = await ScreenCaptureService.shared.wallpaper(displayID: displayID)
            guard let self, !Task.isCancelled else { return }
            self.wallpaperTask = nil
            guard let image else {
                self.wallpaperFailed = true
                Toast.error("Couldn't get the desktop picture", detail: "Studio uses a gradient instead.")
                return
            }
            self.wallpaper = image
            let side = 96.0
            let factor = side / Double(max(image.width, image.height, 1))
            if let small = image.resized(to: CGSize(width: Double(image.width) * factor, height: Double(image.height) * factor)) {
                self.wallpaperThumbnail = NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
            }
            self.scheduleRebuild()
        }
    }

    /// Uses the last picked background image, or asks for one.
    func chooseImageFill(forceNew: Bool = false) {
        if !forceNew, let path = settings.imagePath, FileManager.default.fileExists(atPath: path) {
            settings.background.fill = .image(path)
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.message = "Choose a background image"
        let apply: (URL) -> Void = { [weak self] url in
            self?.settings.imagePath = url.path
            self?.settings.background.fill = .image(url.path)
        }
        if let window {
            panel.beginSheetModal(for: window) { response in
                if response == .OK, let url = panel.url { apply(url) }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            apply(url)
        }
    }

    // MARK: Playback

    func togglePlay() {
        playback.isPlaying ? pause() : play()
    }

    func play() {
        guard isReady else { return }
        let now = player.currentTime().seconds
        if !now.isFinite || now >= trimEnd - 0.04 || now < trimStart - 0.001 {
            seek(to: trimStart)
        }
        player.play()
    }

    func pause() {
        player.pause()
    }

    /// Seeks exactly, dropping intermediate targets while a seek is in flight (smooth scrubbing).
    func seek(to seconds: Double) {
        guard duration > 0, seconds.isFinite else { return }
        let clamped = min(max(seconds, 0), duration)
        playback.currentTime = clamped
        pendingSeek = CMTime(seconds: clamped, preferredTimescale: 600)
        if !seekInFlight { performPendingSeek() }
    }

    private func performPendingSeek() {
        guard let target = pendingSeek else {
            seekInFlight = false
            return
        }
        pendingSeek = nil
        seekInFlight = true
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.performPendingSeek() }
            }
        }
    }

    /// Moves by whole output frames.
    func step(frames: Int) {
        pause()
        let fps = Double(settings.frameRate.rawValue)
        seek(to: (pendingSeek?.seconds ?? playback.currentTime) + Double(frames) / fps)
    }

    func toggleMute() {
        player.isMuted.toggle()
        playback.isMuted = player.isMuted
    }

    // MARK: Trim

    /// Moves one or both trim points, keeping at least 0.2 s between them.
    func setTrim(start: Double? = nil, end: Double? = nil) {
        guard duration > 0 else { return }
        let gap = min(0.2, duration)
        var s = min(max(start ?? trimStart, 0), duration)
        var e = min(max(end ?? trimEnd, 0), duration)
        if start != nil, end == nil {
            s = max(0, min(s, e - gap))
        } else if end != nil, start == nil {
            e = min(duration, max(e, s + gap))
        } else if e - s < gap {
            e = min(duration, s + gap)
            s = max(0, e - gap)
        }
        guard s != trimStart || e != trimEnd else { return }
        trimStart = s
        trimEnd = e
        applyTrimToPlayer()
    }

    func resetTrim() {
        setTrim(start: 0, end: duration)
    }

    private func applyTrimToPlayer() {
        guard let item = playerItem else { return }
        item.reversePlaybackEndTime = CMTime(seconds: trimStart, preferredTimescale: 600)
        item.forwardPlaybackEndTime = trimEnd >= duration - 0.001 ? .invalid : CMTime(seconds: trimEnd, preferredTimescale: 600)
    }

    // MARK: Zoom segments

    func setAutoZoom(_ on: Bool) {
        if on, autoSegmentCount == 0 {
            segments += StudioZoomPlanner.autoSegments(clicks: log.clicks, areaSize: areaSize, duration: duration)
        }
        settings.autoZoom = on
    }

    /// Replaces the auto zooms with fresh ones from the clicks; zooms added by hand stay.
    func regenerateAutoZooms() {
        let fresh = StudioZoomPlanner.autoSegments(clicks: log.clicks, areaSize: areaSize, duration: duration)
        segments = segments.filter { !$0.isAuto } + fresh
        if let selected = selectedSegmentID, !segments.contains(where: { $0.id == selected }) { selectedSegmentID = nil }
        settings.autoZoom = true
    }

    /// A 3-second zoom starting at the playhead.
    func addZoomAtPlayhead() {
        guard duration > 0 else { return }
        let length = min(3, duration)
        var start = min(max(playback.currentTime, 0), duration)
        var end = start + length
        if end > duration {
            end = duration
            start = max(0, end - length)
        }
        let segment = StudioZoomSegment(start: start, end: end, scale: StudioZoomPlanner.defaultScale, isAuto: false)
        segments.append(segment)
        selectedSegmentID = segment.id
    }

    func removeSegment(_ id: UUID) {
        segments.removeAll { $0.id == id }
        if selectedSegmentID == id { selectedSegmentID = nil }
    }

    func segment(_ id: UUID) -> StudioZoomSegment? {
        segments.first { $0.id == id }
    }

    func setSegmentEnabled(_ id: UUID, _ enabled: Bool) {
        update(id) { $0.isEnabled = enabled }
    }

    func setSegmentScale(_ id: UUID, _ scale: Double) {
        update(id) { $0.scale = min(max(scale, StudioZoomSegment.scaleRange.lowerBound), StudioZoomSegment.scaleRange.upperBound) }
    }

    func setSegmentStart(_ id: UUID, _ start: Double) {
        update(id) { $0.start = min(max(start, 0), $0.end - StudioZoomSegment.minimumDuration) }
    }

    func setSegmentEnd(_ id: UUID, _ end: Double) {
        let duration = self.duration
        update(id) { $0.end = max(min(end, duration), $0.start + StudioZoomSegment.minimumDuration) }
    }

    /// Moves a segment keeping its length.
    func moveSegment(_ id: UUID, toStart start: Double) {
        let duration = self.duration
        update(id) { segment in
            let length = segment.duration
            let clamped = min(max(start, 0), max(0, duration - length))
            segment.start = clamped
            segment.end = clamped + length
        }
    }

    private func update(_ id: UUID, _ change: (inout StudioZoomSegment) -> Void) {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        var segment = segments[index]
        change(&segment)
        guard segment.end > segment.start else { return }
        segments[index] = segment
    }

    // MARK: Export

    /// Renders and adds the result to Facet's captures (its Quick Access card appears).
    func export() {
        startExport(to: nil)
    }

    /// Renders to a file the user picks.
    func exportAs() {
        guard isReady, !isExporting else { return }
        pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.directoryURL = Prefs.saveLocationURL
        panel.nameFieldStringValue = suggestedName()
        let begin: (URL) -> Void = { [weak self] url in self?.startExport(to: url) }
        if let window {
            panel.beginSheetModal(for: window) { response in
                if response == .OK, let url = panel.url { begin(url) }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            begin(url)
        }
    }

    func cancelExport() {
        exportTask?.cancel()
    }

    private func suggestedName() -> String {
        if let item { return FileNamer.baseName(for: item) + " (Studio)" }
        return "Studio Recording"
    }

    private func startExport(to destination: URL?) {
        guard isReady, !isExporting, trimEnd > trimStart,
              let plan = makePlan(canvasSize: outputSize(), cachingBackdrop: false) else { return }
        pause()
        let job = StudioExportJob(
            asset: asset, plan: plan, start: trimStart, end: trimEnd,
            codec: settings.codec, frameRate: settings.frameRate.rawValue
        )
        let target = destination ?? StudioExportJob.temporaryURL()
        let scale = CGFloat(max(1, item?.scale ?? log.scale))
        exportState = .exporting(progress: 0, toFile: destination != nil)
        exportTask = Task { [weak self] in
            do {
                try await job.run(to: target) { fraction in
                    guard let self, case .exporting(_, let toFile) = self.exportState else { return }
                    self.exportState = .exporting(progress: fraction, toFile: toFile)
                }
                self?.exportState = .idle
                if destination == nil {
                    CapturePipeline.shared.handle(mediaAt: target, kind: .recording, scale: scale)
                } else {
                    Toast.show("Exported", detail: target.lastPathComponent, symbol: "square.and.arrow.down.fill") {
                        NSWorkspace.shared.activateFileViewerSelecting([target])
                    }
                }
            } catch {
                self?.exportState = .idle
                try? FileManager.default.removeItem(at: target)
                if !(error is CancellationError) {
                    Toast.error("Export failed", detail: error.localizedDescription)
                }
            }
            self?.exportTask = nil
        }
    }
}
