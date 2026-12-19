import AppKit
import QuartzCore

/// The small HUD bar shown while recording: elapsed time, the microphone level, and pause,
/// restart, stop and cancel. It can be dragged anywhere and is never part of the video.
final class RecControlPanel: NSObject {
    enum Mode {
        case starting
        case recording
        case paused
    }

    var onPauseResume: (() -> Void)?
    var onRestart: (() -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?

    private let panel: RecPanel
    private let background = NSVisualEffectView()
    private let dot = RecStatusDot()
    private let timeLabel = NSTextField(labelWithString: "0:00")
    private let meter: RecLevelMeter?
    private let pauseButton = RecHUDButton(symbol: "pause.fill", tip: "Pause")
    private let restartButton = RecHUDButton(symbol: "arrow.counterclockwise", tip: "Restart")
    private let stopButton = RecHUDButton(symbol: "stop.fill", tip: "Stop and Save", tint: .systemRed)
    private let cancelButton = RecHUDButton(symbol: "xmark", tip: "Cancel and Discard")

    init(isGIF: Bool, showsMicrophone: Bool) {
        meter = showsMicrophone ? RecLevelMeter() : nil
        panel = RecPanel(contentRect: NSRect(x: 0, y: 0, width: 280, height: 38), level: .recControls, passesMouse: false)
        super.init()
        panel.isMovable = true
        panel.isMovableByWindowBackground = true
        panel.hasShadow = true
        build(isGIF: isGIF)
        setMode(.starting)
    }

    // MARK: State

    func setMode(_ mode: Mode) {
        switch mode {
        case .starting:
            dot.set(color: NSColor.white.withAlphaComponent(0.5), blinking: false)
            pauseButton.isEnabled = false
            pauseButton.setSymbol("pause.fill", tip: "Pause")
        case .recording:
            dot.set(color: .systemRed, blinking: true)
            pauseButton.isEnabled = true
            pauseButton.setSymbol("pause.fill", tip: "Pause")
        case .paused:
            dot.set(color: .systemOrange, blinking: false)
            pauseButton.isEnabled = true
            pauseButton.setSymbol("play.fill", tip: "Resume")
        }
    }

    func setElapsed(_ seconds: Double) {
        let text = RecFormat.clock(seconds)
        guard timeLabel.stringValue != text else { return }
        let grows = text.count != timeLabel.stringValue.count
        timeLabel.stringValue = text
        if grows {
            // "9:59" → "10:00" → "1:00:00": keep the bar centered where it is.
            let old = panel.frame
            let size = background.fittingSize
            panel.setFrame(NSRect(x: (old.midX - size.width / 2).rounded(), y: old.minY, width: size.width, height: size.height), display: true)
        }
    }

    func setMicrophoneLevel(_ level: Float) {
        meter?.set(level)
    }

    // MARK: Window

    /// Puts the bar under the area, or inside it at the bottom when there's no room below.
    func place(near area: NSRect, on screen: NSScreen) {
        let size = panel.frame.size
        let visible = screen.visibleFrame
        let gap: CGFloat = 12
        var origin = NSPoint(x: area.midX - size.width / 2, y: area.minY - gap - size.height)
        if origin.y < visible.minY + 4 {
            origin.y = max(area.minY, visible.minY) + gap
        }
        origin.x = min(max(origin.x, visible.minX + 4), visible.maxX - size.width - 4)
        origin.y = min(max(origin.y, visible.minY + 4), visible.maxY - size.height - 4)
        panel.setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
    }

    /// The bar's window (where it is now, for placing the saving HUD; and for tests).
    var window: NSWindow { panel }

    func show() { panel.orderFrontRegardless() }

    func hide() { panel.orderOut(nil) }

    func close() {
        dot.set(color: .clear, blinking: false)
        panel.orderOut(nil)
    }

    // MARK: Actions

    @objc private func pauseResume(_ sender: Any?) { onPauseResume?() }
    @objc private func restart(_ sender: Any?) { onRestart?() }
    @objc private func stop(_ sender: Any?) { onStop?() }
    @objc private func cancel(_ sender: Any?) { onCancel?() }

    // MARK: Layout

    private func build(isGIF: Bool) {
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.appearance = NSAppearance(named: .darkAqua)
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        timeLabel.textColor = .white
        timeLabel.translatesAutoresizingMaskIntoConstraints = false
        timeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
        timeLabel.setAccessibilityLabel("Elapsed time")

        pauseButton.target = self
        pauseButton.action = #selector(pauseResume(_:))
        restartButton.target = self
        restartButton.action = #selector(restart(_:))
        stopButton.target = self
        stopButton.action = #selector(stop(_:))
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))

        var views: [NSView] = [dot, timeLabel]
        if isGIF { views.append(Self.badge("GIF")) }
        if let meter {
            let mic = NSImageView()
            mic.image = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Microphone")?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
            mic.contentTintColor = NSColor.white.withAlphaComponent(0.8)
            views.append(mic)
            views.append(meter)
        }
        views.append(Self.separator())
        views.append(contentsOf: [pauseButton, restartButton, stopButton, cancelButton])

        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.setCustomSpacing(8, after: dot)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        // Margins as constraints: a stack's own edge insets are weak and get squeezed out when
        // the bar is sized to fit.
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -6),
            stack.topAnchor.constraint(equalTo: background.topAnchor, constant: 5),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -5),
        ])
        panel.contentView = background
        panel.setContentSize(background.fittingSize)
    }

    private static func badge(_ text: String) -> NSView {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 9, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 4
        box.layer?.backgroundColor = RecStyle.accent.cgColor
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -5),
            label.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            box.heightAnchor.constraint(equalToConstant: 15),
        ])
        return box
    }

    private static func separator() -> NSView {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.2).cgColor
        line.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            line.widthAnchor.constraint(equalToConstant: 1),
            line.heightAnchor.constraint(equalToConstant: 18),
        ])
        return line
    }
}

/// The recording light: red and blinking while recording, orange while paused.
private final class RecStatusDot: NSView {
    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 8, height: 8))
        wantsLayer = true
        layer?.cornerRadius = 4
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 8),
            heightAnchor.constraint(equalToConstant: 8),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func set(color: NSColor, blinking: Bool) {
        guard let layer else { return }
        layer.backgroundColor = color.cgColor
        layer.removeAnimation(forKey: "blink")
        guard blinking else { return }
        let blink = CABasicAnimation(keyPath: "opacity")
        blink.fromValue = 1
        blink.toValue = 0.3
        blink.duration = 0.8
        blink.autoreverses = true
        blink.repeatCount = .infinity
        blink.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(blink, forKey: "blink")
    }
}

/// A small segmented level meter for the microphone.
private final class RecLevelMeter: NSView {
    private var shown: Float = 0

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 34, height: 10))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 34),
            heightAnchor.constraint(equalToConstant: 10),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.levelIndicator)
        setAccessibilityLabel("Microphone level")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Rises at once and falls back slowly, like a hardware meter.
    func set(_ level: Float) {
        shown = level >= shown ? level : max(level, shown * 0.82)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let segments = 6
        let gap: CGFloat = 2
        let width = (bounds.width - gap * CGFloat(segments - 1)) / CGFloat(segments)
        let lit = Int((shown * Float(segments)).rounded())
        for index in 0..<segments {
            let rect = NSRect(x: CGFloat(index) * (width + gap), y: (bounds.height - 6) / 2, width: width, height: 6)
            let color: NSColor
            if index < lit {
                color = index == segments - 1 ? .systemRed : (index == segments - 2 ? .systemYellow : .systemGreen)
            } else {
                color = NSColor.white.withAlphaComponent(0.18)
            }
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5).fill()
        }
    }
}

/// A borderless symbol button for HUDs, with a hover highlight. Works on the first click even
/// though Facet isn't active.
final class RecHUDButton: NSButton {
    private var tracking: NSTrackingArea?

    init(symbol: String, tip: String, tint: NSColor = .white) {
        super.init(frame: NSRect(x: 0, y: 0, width: 28, height: 26))
        // A square bezel has no push-button padding, so the button keeps its 28 × 26 size.
        bezelStyle = .smallSquare
        isBordered = false
        title = ""
        imagePosition = .imageOnly
        contentTintColor = tint
        wantsLayer = true
        layer?.cornerRadius = 6
        setSymbol(symbol, tip: tip)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 28),
            heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setSymbol(_ symbol: String, tip: String) {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        toolTip = tip
        setAccessibilityLabel(tip)
    }

    override var isEnabled: Bool {
        didSet { alphaValue = isEnabled ? 1 : 0.4 }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isEnabled else { return }
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = nil
    }
}
