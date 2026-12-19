import AppKit

/// A small HUD message near the top of the screen with the pointer ("Copied", "Saved").
enum Toast {
    private static var panel: NSPanel?
    private static var hideWork: DispatchWorkItem?

    static func show(
        _ title: String,
        detail: String? = nil,
        symbol: String = "checkmark.circle.fill",
        duration: TimeInterval = 1.8,
        onClick: (() -> Void)? = nil
    ) {
        dispatchPrecondition(condition: .onQueue(.main))
        hideWork?.cancel()
        panel?.orderOut(nil)

        let content = ToastView(title: title, detail: detail, symbol: symbol, onClick: onClick)
        let size = content.fittingSize
        let screen = NSScreen.underMouse
        let frame = NSRect(
            x: screen.visibleFrame.midX - size.width / 2,
            y: screen.visibleFrame.maxY - size.height - 24,
            width: size.width,
            height: size.height
        )
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.ignoresMouseEvents = onClick == nil
        panel.isReleasedWhenClosed = false
        panel.contentView = content
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 1
        }
        self.panel = panel

        let work = DispatchWorkItem { hide(panel) }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    static func error(_ title: String, detail: String? = nil) {
        show(title, detail: detail, symbol: "exclamationmark.triangle.fill", duration: 3)
    }

    private static func hide(_ target: NSPanel) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            target.animator().alphaValue = 0
        }, completionHandler: {
            target.orderOut(nil)
            if panel === target { panel = nil }
        })
    }
}

private final class ToastView: NSVisualEffectView {
    private let onClick: (() -> Void)?

    init(title: String, detail: String?, symbol: String, onClick: (() -> Void)?) {
        self.onClick = onClick
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true

        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 17, weight: .semibold)
        icon.contentTintColor = symbol.contains("exclamationmark") ? .systemOrange : .controlAccentColor

        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor

        let texts = NSStackView(views: [titleLabel])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 1
        if let detail {
            let detailLabel = NSTextField(labelWithString: detail)
            detailLabel.font = .systemFont(ofSize: 11)
            detailLabel.textColor = .secondaryLabelColor
            detailLabel.lineBreakMode = .byTruncatingMiddle
            detailLabel.maximumNumberOfLines = 2
            detailLabel.preferredMaxLayoutWidth = 320
            texts.addArrangedSubview(detailLabel)
        }

        let row = NSStackView(views: [icon, texts])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 16)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(lessThanOrEqualToConstant: 380),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}
