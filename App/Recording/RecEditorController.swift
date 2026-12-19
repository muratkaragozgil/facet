import AppKit
import AVFoundation
import AVKit

/// The video editor: a preview with a trim bar, MP4 or GIF output with resolution, quality,
/// mute, GIF frame rate and width, and "Save as New Capture", "Export…" and "Open in Studio".
///
/// Keys: Space plays and pauses, I and O set the start and end at the playhead, ← and → step
/// one frame, Return saves.
final class RecEditorController: NSWindowController, NSWindowDelegate {
    /// Open editors by video, so opening one twice brings its window forward.
    private static var editors: [URL: RecEditorController] = [:]

    /// Opens the editor on a video (main thread).
    static func open(videoURL: URL, item: CaptureItem?) {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { open(videoURL: videoURL, item: item) }
            return
        }
        let key = videoURL.standardizedFileURL
        if let existing = editors[key] {
            if existing.source != nil, let window = existing.window { AppActivation.track(window) }
            return
        }
        guard FileManager.default.fileExists(atPath: videoURL.path) else {
            Toast.error("The recording is gone", detail: videoURL.lastPathComponent)
            return
        }
        let editor = RecEditorController(videoURL: videoURL, item: item)
        editors[key] = editor
        editor.prepare { error in
            if let error {
                editors[key] = nil
                Toast.error("Couldn't open the video", detail: error.localizedDescription)
            } else {
                editor.present()
            }
        }
    }

    let videoURL: URL
    let item: CaptureItem?
    private(set) var source: RecEditorSource?
    private(set) var settings = RecEditorSettings()
    private(set) var exportJob: RecEditorExportJob?

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var statusObservation: NSKeyValueObservation?
    private var thumbnailTask: Task<Void, Never>?
    private var isScrubbing = false
    private var wasPlayingBeforeScrub = false

    // Views
    private let playerView = RecPlayerView()
    private let playButton = NSButton()
    private let trimBar = RecTrimBar()
    private let timeLabel = NSTextField(labelWithString: "0:00.0")
    private let formatControl = NSSegmentedControl()
    private let resolutionPopup = NSPopUpButton()
    private let qualityPopup = NSPopUpButton()
    private let muteCheckbox = NSButton(checkboxWithTitle: "Mute audio", target: nil, action: nil)
    private let fpsPopup = NSPopUpButton()
    private let widthPopup = NSPopUpButton()
    private let videoOptions = NSStackView()
    private let gifOptions = NSStackView()
    private let infoLabel = NSTextField(labelWithString: "")
    private let studioButton = NSButton(title: "Open in Studio", target: nil, action: nil)
    private let exportButton = NSButton(title: "Export…", target: nil, action: nil)
    private let saveButton = NSButton(title: "Save as New Capture", target: nil, action: nil)
    private let buttonRow = NSStackView()
    private let progressRow = NSStackView()
    private let progressBar = NSProgressIndicator()
    private let progressLabel = NSTextField(labelWithString: "")

    init(videoURL: URL, item: CaptureItem?) {
        self.videoURL = videoURL
        self.item = item
        super.init(window: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: Loading

    /// Reads the video and builds the window without showing it; `completion` runs on the main
    /// queue with nil on success.
    func prepare(completion: @escaping (Error?) -> Void) {
        let url = videoURL
        let item = self.item
        Task { @MainActor in
            do {
                let source = try await RecEditorSource.load(url, item: item)
                guard source.duration > 0, source.pixelSize.width >= 1, source.pixelSize.height >= 1 else {
                    throw RecError.noVideoTrack
                }
                self.source = source
                self.build(source)
                completion(nil)
            } catch {
                completion(error)
            }
        }
    }

    /// Shows the window and brings Facet forward.
    func present() {
        guard let window else { return }
        window.center()
        AppActivation.track(window)
        loadThumbnails()
    }

    // MARK: Building

    private func build(_ source: RecEditorSource) {
        settings.end = source.duration
        settings.quality = Prefs.recordQuality
        settings.gifFPS = Prefs.gifFPS
        settings.gifMaxWidth = CGFloat(Prefs.gifMaxWidth) < source.pixelSize.width ? Prefs.gifMaxWidth : nil

        // Window size: the video at its point size, within reason.
        let points = CGSize(width: source.pixelSize.width / source.scale, height: source.pixelSize.height / source.scale)
        let aspect = source.pixelSize.width / source.pixelSize.height
        var playerSize = points.fitted(in: CGSize(width: 1040, height: 600), allowUpscale: true)
        if playerSize.width < 720 { playerSize = CGSize(width: 720, height: min(600, 720 / aspect)) }
        let contentSize = NSSize(width: playerSize.width.rounded(), height: (max(220, playerSize.height) + 196).rounded())

        let window = RecEditorWindow(
            contentRect: NSRect(origin: .zero, size: contentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false
        )
        window.title = "Edit Video"
        window.subtitle = item.map { FileNamer.baseName(kind: $0.kind, date: $0.createdAt, template: "{type} {date} at {time}") } ?? videoURL.lastPathComponent
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: 640, height: 420)
        window.delegate = self
        window.onKeyDown = { [weak self] event in self?.handleKey(event) ?? false }
        self.window = window

        let content = NSView(frame: NSRect(origin: .zero, size: contentSize))
        window.contentView = content
        buildPlayer(in: content, source: source, aspect: aspect)
        let timeline = buildTimeline(source)
        let options = buildOptions(source)
        let footer = buildFooter()
        let separator = NSBox()
        separator.boxType = .separator
        for view in [timeline, separator, options, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            timeline.topAnchor.constraint(equalTo: playerView.bottomAnchor, constant: 14),
            timeline.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            timeline.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            separator.topAnchor.constraint(equalTo: timeline.bottomAnchor, constant: 14),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            options.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 12),
            options.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            options.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -16),
            footer.topAnchor.constraint(equalTo: options.bottomAnchor, constant: 14),
            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
        window.initialFirstResponder = nil
        window.defaultButtonCell = saveButton.cell as? NSButtonCell
        // Never narrower than the option rows.
        content.layoutSubtreeIfNeeded()
        let fitting = content.fittingSize
        window.contentMinSize = NSSize(width: max(640, fitting.width), height: 420)
        if fitting.width > contentSize.width {
            window.setContentSize(NSSize(width: fitting.width, height: contentSize.height))
        }
        formatChanged(nil)
        updateInfo()
    }

    private func buildPlayer(in content: NSView, source: RecEditorSource, aspect: CGFloat) {
        let playerItem = AVPlayerItem(url: videoURL)
        let player = AVPlayer(playerItem: playerItem)
        player.actionAtItemEnd = .pause
        self.player = player
        playerView.player = player
        playerView.controlsStyle = .none
        playerView.videoGravity = .resizeAspect
        playerView.wantsLayer = true
        playerView.layer?.backgroundColor = NSColor.black.cgColor
        playerView.onClick = { [weak self] in self?.togglePlay(nil) }
        playerView.setAccessibilityLabel("Video preview")
        playerView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(playerView)
        let height = playerView.heightAnchor.constraint(equalTo: playerView.widthAnchor, multiplier: 1 / aspect)
        height.priority = .defaultLow
        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: content.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            playerView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            playerView.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
            height,
        ])

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] time in
            self?.playerMoved(to: time.seconds)
        }
        statusObservation = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.updatePlayButton() }
        }
    }

    private func buildTimeline(_ source: RecEditorSource) -> NSView {
        playButton.isBordered = false
        playButton.bezelStyle = .regularSquare
        playButton.imagePosition = .imageOnly
        playButton.target = self
        playButton.action = #selector(togglePlay(_:))
        playButton.setButtonType(.momentaryChange)
        playButton.translatesAutoresizingMaskIntoConstraints = false
        playButton.widthAnchor.constraint(equalToConstant: 30).isActive = true
        playButton.heightAnchor.constraint(equalToConstant: 30).isActive = true
        updatePlayButton()

        trimBar.setDuration(source.duration)
        trimBar.minimumLength = min(0.2, source.duration)
        trimBar.thumbnailAspect = source.pixelSize.width / source.pixelSize.height
        trimBar.onTrim = { [weak self] start, end, edge in self?.trimmed(start: start, end: end, edge: edge) }
        trimBar.onScrub = { [weak self] time in self?.seek(to: time) }
        trimBar.onDragging = { [weak self] dragging in self?.scrubbing(dragging) }
        trimBar.translatesAutoresizingMaskIntoConstraints = false
        trimBar.heightAnchor.constraint(equalToConstant: 46).isActive = true
        trimBar.widthAnchor.constraint(greaterThanOrEqualToConstant: 200).isActive = true

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        timeLabel.textColor = .secondaryLabelColor
        timeLabel.alignment = .right
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.widthAnchor.constraint(equalToConstant: 58).isActive = true
        timeLabel.toolTip = "Playhead"

        let row = NSStackView(views: [playButton, trimBar, timeLabel])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        return row
    }

    private func buildOptions(_ source: RecEditorSource) -> NSView {
        formatControl.segmentCount = 2
        formatControl.setLabel("MP4", forSegment: 0)
        formatControl.setLabel("GIF", forSegment: 1)
        formatControl.trackingMode = .selectOne
        formatControl.selectedSegment = 0
        formatControl.target = self
        formatControl.action = #selector(formatChanged(_:))
        formatControl.setWidth(54, forSegment: 0)
        formatControl.setWidth(54, forSegment: 1)

        // Resolution: only sizes smaller than the video.
        let height = Int(source.pixelSize.height)
        resolutionPopup.removeAllItems()
        resolutionPopup.addItem(withTitle: "Original (\(Int(source.pixelSize.width)) × \(height))")
        resolutionPopup.lastItem?.tag = 0
        for p in [1080, 720, 480] where p < height {
            resolutionPopup.addItem(withTitle: "\(p)p")
            resolutionPopup.lastItem?.tag = p
        }
        resolutionPopup.target = self
        resolutionPopup.action = #selector(resolutionChanged(_:))

        qualityPopup.removeAllItems()
        for quality in VideoQuality.allCases {
            qualityPopup.addItem(withTitle: quality.title)
            qualityPopup.lastItem?.representedObject = quality.rawValue
        }
        qualityPopup.selectItem(withTitle: settings.quality.title)
        qualityPopup.target = self
        qualityPopup.action = #selector(qualityChanged(_:))

        muteCheckbox.target = self
        muteCheckbox.action = #selector(muteChanged(_:))
        muteCheckbox.isEnabled = source.hasAudio
        if !source.hasAudio { muteCheckbox.toolTip = "This video has no sound." }

        fpsPopup.removeAllItems()
        var rates = [10, 12, 15, 20, 24, 30]
        if !rates.contains(settings.gifFPS) { rates.append(settings.gifFPS); rates.sort() }
        for fps in rates {
            fpsPopup.addItem(withTitle: "\(fps) fps")
            fpsPopup.lastItem?.tag = fps
        }
        fpsPopup.selectItem(withTag: settings.gifFPS)
        fpsPopup.target = self
        fpsPopup.action = #selector(fpsChanged(_:))

        let width = Int(source.pixelSize.width)
        widthPopup.removeAllItems()
        widthPopup.addItem(withTitle: "Original (\(width) px)")
        widthPopup.lastItem?.tag = 0
        var widths = [320, 480, 640, 800, 960, 1280]
        if let preferred = settings.gifMaxWidth, !widths.contains(preferred) { widths.append(preferred); widths.sort() }
        for value in widths where value < width {
            widthPopup.addItem(withTitle: "\(value) px")
            widthPopup.lastItem?.tag = value
        }
        widthPopup.selectItem(withTag: settings.gifMaxWidth ?? 0)
        widthPopup.target = self
        widthPopup.action = #selector(widthChanged(_:))

        for (stack, views) in [
            (videoOptions, [Self.labeled("Resolution", resolutionPopup), Self.labeled("Quality", qualityPopup), muteCheckbox]),
            (gifOptions, [Self.labeled("Frame rate", fpsPopup), Self.labeled("Width", widthPopup)]),
        ] {
            views.forEach(stack.addArrangedSubview)
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 18
        }
        let row = NSStackView(views: [Self.labeled("Format", formatControl), videoOptions, gifOptions])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 22
        return row
    }

    private func buildFooter() -> NSView {
        infoLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        studioButton.target = self
        studioButton.action = #selector(openInStudio(_:))
        studioButton.bezelStyle = .push
        studioButton.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)
        studioButton.imagePosition = .imageLeading
        studioButton.isHidden = !(Features.studio?.canOpen(videoURL: videoURL) ?? false)
        exportButton.target = self
        exportButton.action = #selector(exportToFile(_:))
        exportButton.bezelStyle = .push
        saveButton.target = self
        saveButton.action = #selector(saveAsCapture(_:))
        saveButton.bezelStyle = .push
        saveButton.keyEquivalent = "\r"
        for view in [studioButton, exportButton, saveButton] { buttonRow.addArrangedSubview(view) }
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 100
        progressBar.controlSize = .small
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        progressBar.widthAnchor.constraint(equalToConstant: 180).isActive = true
        progressLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        progressLabel.textColor = .secondaryLabelColor
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelExport(_:)))
        cancel.bezelStyle = .push
        cancel.keyEquivalent = "\u{1b}"
        for view in [progressLabel, progressBar, cancel] { progressRow.addArrangedSubview(view) }
        progressRow.orientation = .horizontal
        progressRow.alignment = .centerY
        progressRow.spacing = 10
        progressRow.isHidden = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [infoLabel, spacer, progressRow, buttonRow])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    private static func labeled(_ title: String, _ control: NSView) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: NSFont.systemFontSize)
        label.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [label, control])
        stack.orientation = .horizontal
        stack.alignment = .firstBaseline
        stack.spacing = 6
        return stack
    }

    /// Fills the trim bar's filmstrip.
    func loadThumbnails() {
        guard let source, thumbnailTask == nil else { return }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: videoURL))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        let tolerance = CMTime(seconds: max(0.05, source.duration / 40), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let count = 16
        let times = (0..<count).map {
            CMTime(seconds: source.duration * (Double($0) + 0.5) / Double(count), preferredTimescale: 600)
        }
        thumbnailTask = Task { @MainActor [weak self] in
            var images: [CGImage] = []
            for await result in generator.images(for: times) {
                if Task.isCancelled { return }
                if let image = try? result.image { images.append(image) }
                if images.count % 4 == 0 || images.count == count { self?.trimBar.thumbnails = images }
            }
            self?.trimBar.thumbnails = images
        }
    }

    // MARK: Playback

    @objc private func togglePlay(_ sender: Any?) {
        guard let player, exportJob == nil else { return }
        if player.timeControlStatus != .paused || player.rate != 0 {
            player.pause()
            return
        }
        let now = player.currentTime().seconds
        if !now.isFinite || now < settings.start - 0.01 || now >= settings.end - 0.05 {
            seek(to: settings.start) { [weak player] in player?.play() }
        } else {
            player.play()
        }
    }

    private func seek(to seconds: Double, then done: (() -> Void)? = nil) {
        guard let player else { return }
        let time = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            if finished, let done { DispatchQueue.main.async(execute: done) }
        }
        trimBar.playhead = seconds
        timeLabel.stringValue = RecFormat.precise(seconds)
    }

    private func playerMoved(to seconds: Double) {
        guard seconds.isFinite, !isScrubbing else { return }
        trimBar.playhead = seconds
        timeLabel.stringValue = RecFormat.precise(seconds)
    }

    private func updatePlayButton() {
        let playing = (player?.timeControlStatus ?? .paused) != .paused
        let symbol = playing ? "pause.fill" : "play.fill"
        playButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: playing ? "Pause" : "Play")?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .semibold))
        playButton.toolTip = playing ? "Pause (Space)" : "Play (Space)"
    }

    private func scrubbing(_ active: Bool) {
        if active {
            wasPlayingBeforeScrub = (player?.rate ?? 0) != 0
            player?.pause()
        }
        isScrubbing = active
    }

    private func trimmed(start: Double, end: Double, edge: RecTrimBar.Edge) {
        settings.start = start
        settings.end = end
        applyTrimToPlayer()
        seek(to: edge == .start ? start : end)
        updateInfo()
    }

    /// Playback stops at the end of the selection.
    private func applyTrimToPlayer() {
        guard let source, let item = player?.currentItem else { return }
        item.forwardPlaybackEndTime = settings.end < source.duration - 0.001
            ? CMTime(seconds: settings.end, preferredTimescale: 600) : .invalid
        item.reversePlaybackEndTime = settings.start > 0.001
            ? CMTime(seconds: settings.start, preferredTimescale: 600) : .invalid
    }

    /// Sets the start or end at the playhead.
    private func setTrim(_ edge: RecTrimBar.Edge) {
        guard let player, source != nil else { return }
        let now = player.currentTime().seconds
        guard now.isFinite else { return }
        switch edge {
        case .start: trimBar.setRange(start: now, end: trimBar.end)
        case .end: trimBar.setRange(start: trimBar.start, end: now)
        }
        settings.start = trimBar.start
        settings.end = trimBar.end
        applyTrimToPlayer()
        updateInfo()
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard exportJob == nil else { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 49: togglePlay(nil) // Space
        case 34: setTrim(.start) // I
        case 31: setTrim(.end) // O
        case 123, 124: // ← →
            player?.pause()
            player?.currentItem?.step(byCount: event.keyCode == 123 ? -1 : 1)
        default:
            return false
        }
        return true
    }

    // MARK: Options

    @objc private func formatChanged(_ sender: Any?) {
        settings.format = formatControl.selectedSegment == 1 ? .gif : .video
        videoOptions.isHidden = settings.format == .gif
        gifOptions.isHidden = settings.format == .video
        player?.isMuted = settings.muted || settings.format == .gif
        updateInfo()
    }

    @objc private func resolutionChanged(_ sender: Any?) {
        let tag = resolutionPopup.selectedTag()
        settings.maxHeight = tag > 0 ? tag : nil
        updateInfo()
    }

    @objc private func qualityChanged(_ sender: Any?) {
        if let raw = qualityPopup.selectedItem?.representedObject as? String, let quality = VideoQuality(rawValue: raw) {
            settings.quality = quality
            settings.qualityChanged = true
        }
        updateInfo()
    }

    @objc private func muteChanged(_ sender: Any?) {
        settings.muted = muteCheckbox.state == .on
        player?.isMuted = settings.muted || settings.format == .gif
        updateInfo()
    }

    @objc private func fpsChanged(_ sender: Any?) {
        settings.gifFPS = max(1, fpsPopup.selectedTag())
        updateInfo()
    }

    @objc private func widthChanged(_ sender: Any?) {
        let tag = widthPopup.selectedTag()
        settings.gifMaxWidth = tag > 0 ? tag : nil
        updateInfo()
    }

    /// "MP4 · 1920 × 1080 · 0:09.2 of 0:12.0"
    private func updateInfo() {
        guard let source else { return }
        let size = settings.outputSize(for: source)
        var parts = [settings.format == .gif ? "GIF" : "MP4", "\(Int(size.width)) × \(Int(size.height))"]
        if settings.format == .gif { parts.append("\(settings.gifFPS) fps") }
        let length = max(0, settings.end - settings.start)
        parts.append(settings.isTrimmed(duration: source.duration)
            ? "\(RecFormat.precise(length)) of \(RecFormat.precise(source.duration))"
            : RecFormat.precise(source.duration))
        if settings.format == .video, settings.muted, source.hasAudio { parts.append("no sound") }
        infoLabel.stringValue = parts.joined(separator: "  ·  ")
    }

    // MARK: Saving

    @objc private func saveAsCapture(_ sender: Any?) {
        startExport(to: nil)
    }

    @objc private func exportToFile(_ sender: Any?) {
        guard exportJob == nil, let window, let source else { return }
        player?.pause()
        let panel = NSSavePanel()
        let isGIF = settings.format == .gif
        panel.allowedContentTypes = isGIF ? [.gif] : [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.directoryURL = Prefs.saveLocationURL
        panel.nameFieldStringValue = suggestedName(source) + (isGIF ? ".gif" : ".mp4")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.startExport(to: url)
        }
    }

    @objc private func openInStudio(_ sender: Any?) {
        player?.pause()
        Features.studio?.open(videoURL: videoURL, item: item)
    }

    @objc private func cancelExport(_ sender: Any?) {
        exportJob?.cancel()
    }

    private func suggestedName(_ source: RecEditorSource) -> String {
        let kind: CaptureKind = settings.format == .gif ? .gif : .recording
        if let item {
            return FileNamer.baseName(kind: kind, date: item.createdAt, pixelSize: settings.outputSize(for: source))
        }
        return videoURL.deletingPathExtension().lastPathComponent + " (Edited)"
    }

    /// Exports with the current settings: into Facet's captures when `destination` is nil,
    /// otherwise to that file.
    func startExport(to destination: URL?) {
        guard exportJob == nil, let source, settings.end - settings.start > 0.01 else { return }
        player?.pause()
        let job = RecEditorExportJob(source: source, settings: settings, writesStudioData: destination == nil)
        exportJob = job
        setExporting(true, title: destination == nil ? "Saving" : "Exporting")
        Task { @MainActor [weak self] in
            do {
                let output = try await job.run(to: destination) { fraction in
                    self?.showProgress(fraction)
                }
                self?.exportFinished(job, output: output, toFile: destination != nil)
            } catch {
                job.removeFiles()
                self?.exportFailed(job, error: error)
            }
        }
    }

    private func exportFinished(_ job: RecEditorExportJob, output: RecEditorExportJob.Output, toFile: Bool) {
        guard exportJob === job else {
            job.removeFiles()
            return
        }
        exportJob = nil
        setExporting(false, title: nil)
        if toFile {
            let url = output.url
            Toast.show("Exported", detail: url.lastPathComponent, symbol: "square.and.arrow.down.fill") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        } else {
            CapturePipeline.shared.handle(mediaAt: output.url, kind: output.kind, scale: output.scale)
            job.removeFiles()
            close()
        }
    }

    private func exportFailed(_ job: RecEditorExportJob, error: Error) {
        guard exportJob === job else { return }
        exportJob = nil
        setExporting(false, title: nil)
        if job.cancelled { return }
        if case RecError.cancelled = error { return }
        Toast.error("Export failed", detail: error.localizedDescription)
    }

    private var progressTitle = ""

    private func setExporting(_ exporting: Bool, title: String?) {
        progressTitle = title ?? ""
        buttonRow.isHidden = exporting
        progressRow.isHidden = !exporting
        for control in [formatControl, resolutionPopup, qualityPopup, fpsPopup, widthPopup, playButton] as [NSControl] {
            control.isEnabled = !exporting
        }
        muteCheckbox.isEnabled = !exporting && (source?.hasAudio ?? false)
        trimBar.alphaValue = exporting ? 0.6 : 1
        trimBar.isHidden = false
        if exporting { showProgress(0) }
    }

    private func showProgress(_ fraction: Double) {
        progressBar.doubleValue = min(max(fraction, 0), 1) * 100
        progressLabel.stringValue = "\(progressTitle)… \(Int((fraction * 100).rounded()))%"
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        exportJob?.cancel()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        statusObservation?.invalidate()
        statusObservation = nil
        playerView.player = nil
        player = nil
        // Let the window finish closing before its controller goes away.
        let key = videoURL.standardizedFileURL
        DispatchQueue.main.async {
            if Self.editors[key] === self { Self.editors[key] = nil }
        }
    }

    // MARK: Tests

    /// The window's content, for rendering in tests.
    var contentViewForTesting: NSView? { window?.contentView }

    /// Sets options as the controls would.
    func applyForTesting(format: RecordingFormat? = nil, muted: Bool? = nil, start: Double? = nil, end: Double? = nil, maxHeight: Int?? = nil) {
        if let format {
            formatControl.selectedSegment = format == .gif ? 1 : 0
            formatChanged(nil)
        }
        if let muted {
            muteCheckbox.state = muted ? .on : .off
            muteChanged(nil)
        }
        if let maxHeight {
            resolutionPopup.selectItem(withTag: maxHeight ?? 0)
            resolutionChanged(nil)
        }
        if start != nil || end != nil {
            trimBar.setRange(start: start ?? trimBar.start, end: end ?? trimBar.end)
            settings.start = trimBar.start
            settings.end = trimBar.end
            applyTrimToPlayer()
            updateInfo()
        }
    }
}

/// The editor's window: keys the controls don't take go to the editor.
final class RecEditorWindow: NSWindow {
    var onKeyDown: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if onKeyDown?(event) != true { super.keyDown(with: event) }
    }
}

/// The preview: a click plays or pauses; it never takes the keyboard (Space stays the editor's).
final class RecPlayerView: AVPlayerView {
    var onClick: (() -> Void)?

    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}
