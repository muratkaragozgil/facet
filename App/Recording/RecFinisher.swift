import AppKit
import AVFoundation

/// After the stop: mixes the system audio and microphone tracks into one, writes the Studio log
/// next to the video, converts to GIF when the recording is a GIF, hands the result to the app and
/// deletes the temporary folder. A failure ends in a message; nothing is left behind.
final class RecFinisher {
    struct Job {
        var format: RecordingFormat
        /// The recording's temporary folder; removed at the end.
        var directory: URL
        var audioChannels: Int
        /// Written next to the video for Studio.
        var eventLog: RecordingEventLog?
        /// Width of the recorded area in points (for a GIF's pixels per point).
        var areaWidth: CGFloat
        /// Video pixels per point.
        var videoScale: CGFloat
        /// Where the saving HUD goes: the control bar's last frame (AppKit global).
        var hudAnchor: NSRect?
    }

    /// Runs once at the end, on the main queue.
    var onDone: (() -> Void)?

    private let job: Job
    private let hooks: RecHooks
    private let cancelled = RecFlag()
    private var converter: RecGIFConverter?
    private var hud: RecBusyHUD?
    private var hudWork: DispatchWorkItem?

    init(job: Job, hooks: RecHooks) {
        self.job = job
        self.hooks = hooks
    }

    /// Stops a GIF conversion in progress; the recording is discarded.
    func cancel() {
        cancelled.set()
        converter?.cancel()
    }

    /// Takes the writer's result. Call on the main queue.
    func run(_ result: Result<RecWriter.Summary, Error>) {
        switch result {
        case .failure(let error):
            done(error: error)
        case .success(let summary):
            Task { @MainActor in
                do {
                    let (url, kind, scale) = try await self.process(summary)
                    if self.cancelled.isSet { throw RecError.cancelled }
                    self.hooks.deliver(url, kind, scale)
                    self.done(error: nil)
                } catch {
                    self.done(error: error)
                }
            }
        }
    }

    @MainActor
    private func process(_ summary: RecWriter.Summary) async throws -> (URL, CaptureKind, CGFloat) {
        if summary.audioTrackCount >= 2 {
            showHUD("Saving…", determinate: false, after: 0.8)
            do {
                try await RecAudioMixer.mixAudioTracks(at: summary.url, channels: job.audioChannels)
            } catch {
                // Both tracks are still in the file; most players then play the first.
                NSLog("Facet: couldn't mix the recording's audio tracks: \(error)")
            }
        }
        guard job.format == .gif else {
            if let log = job.eventLog {
                do { try log.write(forVideo: summary.url) } catch { NSLog("Facet: couldn't write the Studio data: \(error)") }
            }
            return (summary.url, .recording, job.videoScale)
        }

        showHUD("Saving GIF…", determinate: true, after: 0.3)
        let converter = RecGIFConverter(
            sourceURL: summary.url,
            destinationURL: job.directory.appendingPathComponent("Recording.gif"),
            options: .fromPrefs
        )
        self.converter = converter
        if cancelled.isSet { converter.cancel() }
        let output = try await converter.convert { [weak self] fraction in
            self?.hud?.progress = fraction
        }
        try? FileManager.default.removeItem(at: summary.url)
        let scale = job.areaWidth > 0 ? CGFloat(output.pixelWidth) / job.areaWidth : 1
        return (output.url, .gif, scale)
    }

    private func done(error: Error?) {
        hudWork?.cancel()
        hudWork = nil
        hud?.close()
        hud = nil
        converter = nil
        try? FileManager.default.removeItem(at: job.directory)
        if let error, !cancelled.isSet, !(error is CancellationError) {
            if case RecError.cancelled = error {} else {
                hooks.notify("Couldn't save the recording", error.localizedDescription, true)
            }
        }
        let onDone = self.onDone
        self.onDone = nil
        onDone?()
    }

    /// Shows the HUD only when the work takes a moment.
    private func showHUD(_ title: String, determinate: Bool, after delay: TimeInterval) {
        guard hooks.showsWindows else { return }
        hudWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            if let hud = self.hud {
                hud.setTitle(title, determinate: determinate)
                return
            }
            let hud = RecBusyHUD(title: title, determinate: determinate, near: self.job.hudAnchor)
            hud.onCancel = { [weak self] in self?.cancel() }
            hud.show()
            self.hud = hud
        }
        hudWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

/// A small HUD while a finished recording is saved: a title, a progress bar and a cancel button.
/// Never part of any video.
final class RecBusyHUD: NSObject {
    var onCancel: (() -> Void)?
    /// 0...1 for a determinate bar.
    var progress: Double = 0 {
        didSet { bar.doubleValue = min(max(progress, 0), 1) * 100 }
    }

    private let panel: RecPanel
    private let titleLabel = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()

    /// `anchor`: the frame to center on (AppKit global); the screen under the pointer otherwise.
    init(title: String, determinate: Bool, near anchor: NSRect?) {
        let size = NSSize(width: 250, height: 40)
        let screen = anchor.flatMap { rect in NSScreen.screens.first { $0.frame.intersects(rect) } } ?? NSScreen.underMouse
        let center = anchor.map { NSPoint(x: $0.midX, y: $0.midY) }
            ?? NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.minY + 80)
        var frame = NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        let visible = screen.visibleFrame
        frame.origin.x = min(max(frame.minX, visible.minX + 4), visible.maxX - size.width - 4)
        frame.origin.y = min(max(frame.minY, visible.minY + 4), visible.maxY - size.height - 4)
        panel = RecPanel(contentRect: frame.integral, level: .recControls, passesMouse: false)
        panel.hasShadow = true
        super.init()
        build(size: frame.integral.size)
        setTitle(title, determinate: determinate)
    }

    func setTitle(_ title: String, determinate: Bool) {
        titleLabel.stringValue = title
        bar.isIndeterminate = !determinate
        if determinate {
            bar.stopAnimation(nil)
            bar.doubleValue = progress * 100
        } else {
            bar.startAnimation(nil)
        }
    }

    func show() { panel.orderFrontRegardless() }

    func close() {
        bar.stopAnimation(nil)
        panel.orderOut(nil)
    }

    /// For tests: the HUD's content.
    var contentView: NSView? { panel.contentView }

    @objc private func cancelTapped(_ sender: Any?) { onCancel?() }

    private func build(size: NSSize) {
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.appearance = NSAppearance(named: .darkAqua)
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true

        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.textColor = .white
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        bar.style = .bar
        bar.controlSize = .small
        bar.minValue = 0
        bar.maxValue = 100
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.widthAnchor.constraint(greaterThanOrEqualToConstant: 90).isActive = true
        let cancel = RecHUDButton(symbol: "xmark", tip: "Cancel and Discard")
        cancel.target = self
        cancel.action = #selector(cancelTapped(_:))

        let stack = NSStackView(views: [titleLabel, bar, cancel])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: background.centerYAnchor),
        ])
        panel.contentView = background
    }
}
