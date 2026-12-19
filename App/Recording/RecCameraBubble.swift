import AppKit
import AVFoundation

/// The camera bubble: a live, mirrored camera preview in a floating window that can be dragged
/// anywhere. Double-click toggles a bigger size. It is part of the video.
final class RecCameraBubble {
    let window: RecPanel
    private let session: AVCaptureSession
    private let view: RecCameraView
    private let shape: CameraShape
    private let baseHeight: CGFloat
    private var isLarge = false
    private static let queue = DispatchQueue(label: "io.target1m.facet.recording.camera", qos: .userInitiated)

    /// The camera chosen in Settings, or the system's default one.
    static var device: AVCaptureDevice? {
        let id = Prefs.cameraID
        if !id.isEmpty, let device = AVCaptureDevice(uniqueID: id) { return device }
        return AVCaptureDevice.default(for: .video)
    }

    /// Nil when there's no camera or it can't be opened. Starts at the bottom-left inside `area`
    /// (AppKit global coordinates).
    init?(area: NSRect, screen: NSScreen) {
        guard let device = Self.device, let input = try? AVCaptureDeviceInput(device: device) else { return nil }
        let session = AVCaptureSession()
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            return nil
        }
        session.addInput(input)
        session.commitConfiguration()
        self.session = session

        shape = Prefs.cameraShape
        baseHeight = Prefs.cameraSize.points
        let size = Self.size(shape: shape, height: min(baseHeight, max(80, screen.visibleFrame.height * 0.8)))
        let inset: CGFloat = 24
        var frame = NSRect(x: area.minX + inset, y: area.minY + inset, width: size.width, height: size.height)
        frame = Self.clamped(frame, to: screen.frame)

        window = RecPanel(contentRect: frame, level: .recCamera, passesMouse: false)
        window.hasShadow = true
        window.isMovable = true
        view = RecCameraView(session: session, shape: shape)
        view.frame = NSRect(origin: .zero, size: frame.size)
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        view.onDoubleClick = { [weak self] in self?.toggleSize() }
    }

    func show() {
        window.orderFrontRegardless()
        let session = self.session
        Self.queue.async { session.startRunning() }
    }

    func close() {
        window.orderOut(nil)
        let session = self.session
        Self.queue.async { session.stopRunning() }
    }

    private func toggleSize() {
        isLarge.toggle()
        let screen = window.screen ?? NSScreen.main
        var height = isLarge ? baseHeight * 1.7 : baseHeight
        if let screen { height = min(height, screen.visibleFrame.height * 0.8) }
        let size = Self.size(shape: shape, height: height)
        var frame = NSRect(
            x: window.frame.midX - size.width / 2, y: window.frame.midY - size.height / 2,
            width: size.width, height: size.height
        )
        if let screen { frame = Self.clamped(frame, to: screen.frame) }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.2
            window.animator().setFrame(frame, display: true)
        }, completionHandler: { [weak self] in
            self?.window.invalidateShadow()
        })
    }

    private static func size(shape: CameraShape, height: CGFloat) -> NSSize {
        switch shape {
        case .circle, .square: return NSSize(width: height.rounded(), height: height.rounded())
        case .roundedRect: return NSSize(width: (height * 4 / 3).rounded(), height: height.rounded())
        }
    }

    private static func clamped(_ frame: NSRect, to bounds: NSRect) -> NSRect {
        var result = frame
        result.origin.x = min(max(frame.minX, bounds.minX), bounds.maxX - frame.width)
        result.origin.y = min(max(frame.minY, bounds.minY), bounds.maxY - frame.height)
        return result
    }
}

/// The camera preview clipped to the bubble's shape. Drag to move, double-click to resize.
private final class RecCameraView: NSView {
    var onDoubleClick: (() -> Void)?
    private let preview: AVCaptureVideoPreviewLayer
    private let shape: CameraShape

    init(session: AVCaptureSession, shape: CameraShape) {
        self.shape = shape
        preview = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: .zero)
        wantsLayer = true
        guard let layer else { return }
        layer.masksToBounds = true
        layer.backgroundColor = NSColor.black.cgColor
        layer.borderColor = NSColor.white.withAlphaComponent(0.55).cgColor
        layer.borderWidth = 1.5
        preview.videoGravity = .resizeAspectFill
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        layer.insertSublayer(preview, at: 0)
        setAccessibilityLabel("Camera")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.frame = bounds
        layer?.cornerRadius = cornerRadius
        CATransaction.commit()
    }

    private var cornerRadius: CGFloat {
        switch shape {
        case .circle: return bounds.height / 2
        case .roundedRect: return min(18, bounds.height * 0.12)
        case .square: return min(10, bounds.height * 0.06)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick?()
        } else {
            window?.performDrag(with: event)
        }
    }
}
