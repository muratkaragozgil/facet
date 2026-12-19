import AppKit
import QuartzCore

/// The countdown before a recording: a big number in a HUD centered on the area, one tick a
/// second. Esc cancels. It is a Facet window, so it is never in the video.
final class RecCountdown {
    private let panel: RecPanel
    private let number = NSTextField(labelWithString: "")
    private let showsWindow: Bool
    private var remaining: Int
    private var timer: Timer?
    private var monitors: [Any] = []
    private var completion: ((Bool) -> Void)?

    /// `area` in AppKit global coordinates; the HUD stays on `screen`'s visible part.
    init(seconds: Int, area: NSRect, screen: NSScreen?, showsWindow: Bool) {
        remaining = max(1, seconds)
        self.showsWindow = showsWindow
        let size = NSSize(width: 168, height: 168)
        var frame = NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height)
        if let visible = screen?.visibleFrame {
            frame.origin.x = min(max(frame.minX, visible.minX + 8), visible.maxX - size.width - 8)
            frame.origin.y = min(max(frame.minY, visible.minY + 8), visible.maxY - size.height - 8)
        }
        panel = RecPanel(contentRect: frame.integral, level: .recCountdown, passesMouse: true)
        panel.acceptsKeyFocus = true
        panel.contentView = makeContent(size: frame.integral.size)
        panel.onKeyDown = { [weak self] event in
            guard event.keyCode == 53 else { return false }
            self?.finish(completed: false)
            return true
        }
    }

    /// The number shown now (tests).
    var shownNumber: String { number.stringValue }

    /// Shows the countdown; `completion(true)` when it reaches zero, `false` when Esc cancels it.
    func start(completion: @escaping (Bool) -> Void) {
        guard self.completion == nil, timer == nil else { return }
        self.completion = completion
        number.stringValue = "\(remaining)"
        if showsWindow {
            panel.orderFrontRegardless()
            // Takes the keyboard without activating Facet, so Esc arrives.
            panel.makeKey()
            Sounds.tick()
        }
        let isEscape: (NSEvent) -> Bool = { $0.keyCode == 53 }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            guard isEscape(event), let self else { return event }
            self.finish(completed: false)
            return nil
        }) {
            monitors.append(local)
        }
        // Works when another app has the keyboard (needs Accessibility; harmless without).
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: { [weak self] event in
            if isEscape(event) { self?.finish(completed: false) }
        }) {
            monitors.append(global)
        }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Takes the countdown away without calling back.
    func dismiss() {
        completion = nil
        tearDown()
    }

    private func tick() {
        remaining -= 1
        guard remaining > 0 else {
            finish(completed: true)
            return
        }
        number.stringValue = "\(remaining)"
        if showsWindow {
            Sounds.tick()
            pop()
        }
    }

    private func finish(completed: Bool) {
        let completion = self.completion
        self.completion = nil
        tearDown()
        completion?(completed)
    }

    private func tearDown() {
        timer?.invalidate()
        timer = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        panel.orderOut(nil)
    }

    /// The new number fades in quickly.
    private func pop() {
        guard let layer = number.layer else { return }
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0.25
        animation.toValue = 1
        animation.duration = 0.3
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "pop")
    }

    private func makeContent(size: NSSize) -> NSView {
        let background = NSVisualEffectView(frame: NSRect(origin: .zero, size: size))
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.appearance = NSAppearance(named: .darkAqua)
        background.wantsLayer = true
        background.layer?.cornerRadius = 34
        background.layer?.masksToBounds = true

        let base = NSFont.monospacedDigitSystemFont(ofSize: 88, weight: .bold)
        number.font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 88) } ?? base
        number.textColor = .white
        number.alignment = .center
        number.wantsLayer = true
        number.frame = NSRect(x: 0, y: 44, width: size.width, height: 104)
        background.addSubview(number)

        let hint = NSTextField(labelWithString: "Esc to cancel")
        hint.font = .systemFont(ofSize: 11, weight: .medium)
        hint.textColor = NSColor.white.withAlphaComponent(0.6)
        hint.alignment = .center
        hint.frame = NSRect(x: 0, y: 20, width: size.width, height: 16)
        background.addSubview(hint)
        background.setAccessibilityElement(true)
        background.setAccessibilityLabel("Recording countdown")
        return background
    }

    /// For tests: the HUD's content.
    var contentView: NSView? { panel.contentView }
}
