import AppKit

/// The full-screen overlay for picking an area, a window or a screen: crosshair, magnifier,
/// window highlighting, and (in adjustable mode) a movable, resizable selection with a toolbar.
final class SelectionSession {
    static private(set) var isActive = false
    private static var current: SelectionSession?

    /// Shows the overlay on every screen and calls `completion` once, on the main queue.
    static func begin(_ options: SelectionOptions, completion: @escaping (SelectionOutcome) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        current?.finish(.cancelled)
        guard Permissions.ensureScreenRecording() else {
            completion(.cancelled)
            return
        }
        let session = SelectionSession(options: options, completion: completion)
        current = session
        isActive = true
        session.start()
    }

    /// Ends the current selection as if Esc was pressed.
    static func cancelCurrent() {
        current?.finish(.cancelled)
    }

    let options: SelectionOptions
    private let completion: (SelectionOutcome) -> Void
    private var windows: [SelectionWindow] = []
    private(set) var snapshots: [CGDirectDisplayID: (image: CGImage, scale: CGFloat)] = [:]
    private(set) var windowInfos: [SelectionWindowInfo] = []
    private var previousApp: NSRunningApplication?
    private var finished = false
    private var resignObserver: NSObjectProtocol?

    var windowMode: Bool {
        didSet { views.forEach { $0.windowModeChanged() } }
    }

    var views: [SelectionOverlayView] { windows.map(\.overlay) }

    private init(options: SelectionOptions, completion: @escaping (SelectionOutcome) -> Void) {
        self.options = options
        self.completion = completion
        self.windowMode = options.allowsWindowMode && options.startsInWindowMode
    }

    private func start() {
        let front = NSWorkspace.shared.frontmostApplication
        if front?.processIdentifier != ProcessInfo.processInfo.processIdentifier { previousApp = front }
        windowInfos = SelectionWindowInfo.onScreenWindows()
        if options.freeze {
            Task { [weak self] in
                let shots = await ScreenCaptureService.shared.snapshotAllDisplays(showsCursor: Prefs.captureCursor)
                await MainActor.run {
                    guard let self, !self.finished else { return }
                    self.snapshots = shots
                    self.present()
                }
            }
        } else {
            present()
            Task { [weak self] in
                let shots = await ScreenCaptureService.shared.snapshotAllDisplays()
                await MainActor.run {
                    guard let self, !self.finished else { return }
                    self.snapshots = shots
                    self.views.forEach { $0.snapshotDidLoad() }
                }
            }
        }
    }

    private func present() {
        for screen in NSScreen.screens {
            windows.append(SelectionWindow(screen: screen, session: self))
        }
        NSApp.activate(ignoringOtherApps: true)
        windows.forEach { $0.orderFrontRegardless() }
        let mouseScreen = NSScreen.underMouse.displayID
        (windows.first { $0.overlay.displayID == mouseScreen } ?? windows.first)?.makeKey()
        if options.adjustable, let initial = options.initialRegion, initial.isValid,
           let view = views.first(where: { $0.displayID == initial.displayID }) {
            view.beginAdjusting(viewRect: view.viewRect(fromDisplayRect: initial.rect))
        }
        views.forEach { $0.mouseLocationChanged() }
        // Switching apps (⌘Tab) ends the selection instead of leaving it behind.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.finish(.cancelled)
        }
    }

    /// Clears selections on the other screens when one starts.
    func selectionStarted(on view: SelectionOverlayView) {
        views.filter { $0 !== view }.forEach { $0.reset() }
    }

    // MARK: Finishing

    func finishArea(from view: SelectionOverlayView, viewRect: NSRect) {
        let region = view.region(for: viewRect)
        finish(.area(region, frozen: frozenCrop(region)))
    }

    func finishAction(_ action: SelectionAction, from view: SelectionOverlayView, viewRect: NSRect) {
        let region = view.region(for: viewRect)
        finish(.action(action, region, frozen: frozenCrop(region)))
    }

    func finishScreen(from view: SelectionOverlayView) {
        let frozen = options.freeze ? snapshots[view.displayID]?.image : nil
        finish(.screen(view.displayID, frozen: frozen))
    }

    func finishWindow(_ info: SelectionWindowInfo) {
        finish(.window(info.target))
    }

    private func frozenCrop(_ region: CaptureRegion) -> CGImage? {
        guard options.freeze, let shot = snapshots[region.displayID] else { return nil }
        return shot.image.cropped(toPoints: region.rect, scale: shot.scale)
    }

    func finish(_ outcome: SelectionOutcome) {
        guard !finished else { return }
        finished = true
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        if SelectionSession.current === self {
            SelectionSession.current = nil
            SelectionSession.isActive = false
        }
        NSCursor.arrow.set()
        if case .cancelled = outcome {
            previousApp?.activate(options: [])
            completion(outcome)
            return
        }
        // Give the app that was in front its focus back, and a moment to redraw as active, so a
        // live capture shows it the way it looked.
        previousApp?.activate(options: [])
        let completion = self.completion
        DispatchQueue.main.asyncAfter(deadline: .now() + (options.freeze ? 0 : 0.07)) {
            completion(outcome)
        }
    }
}

// MARK: - Window list

/// A window that can be picked in window mode.
struct SelectionWindowInfo {
    let id: CGWindowID
    /// CG global coordinates.
    let frame: CGRect
    let title: String
    let appName: String
    let pid: pid_t

    var target: WindowTarget {
        WindowTarget(windowID: id, frame: frame, title: title, appName: appName, ownerPID: pid)
    }

    /// On-screen windows of other apps, front to back.
    static func onScreenWindows() -> [SelectionWindowInfo] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        return list.compactMap { entry in
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let layer = entry[kCGWindowLayer as String] as? Int,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else { return nil }
            let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            let owner = entry[kCGWindowOwnerName as String] as? String ?? ""
            let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            guard pid != ownPID, layer >= 0, layer < dockLevel, alpha > 0.05,
                  bounds.width >= 40, bounds.height >= 24, owner != "Window Server" else { return nil }
            return SelectionWindowInfo(
                id: id, frame: bounds,
                title: entry[kCGWindowName as String] as? String ?? "",
                appName: owner, pid: pid
            )
        }
    }
}

// MARK: - Window

final class SelectionWindow: NSPanel {
    let overlay: SelectionOverlayView

    init(screen: NSScreen, session: SelectionSession) {
        let size = screen.frame.size
        overlay = SelectionOverlayView(frame: NSRect(origin: .zero, size: size), screen: screen, session: session)
        super.init(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        animationBehavior = .none
        hidesOnDeactivate = false
        // Set explicitly: otherwise clicks fall through the transparent parts to the app below.
        ignoresMouseEvents = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let container = NSView(frame: NSRect(origin: .zero, size: size))
        container.wantsLayer = true
        if session.options.freeze, let shot = session.snapshots[screen.displayID] {
            let still = NSView(frame: container.bounds)
            still.wantsLayer = true
            still.layer?.contents = shot.image
            still.layer?.contentsGravity = .resize
            still.autoresizingMask = [.width, .height]
            container.addSubview(still)
        }
        overlay.autoresizingMask = [.width, .height]
        container.addSubview(overlay)
        contentView = container
        initialFirstResponder = overlay
        makeFirstResponder(overlay)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - Overlay view

final class SelectionOverlayView: NSView {
    unowned let session: SelectionSession
    let screen: NSScreen
    let displayID: CGDirectDisplayID
    private let scale: CGFloat

    private enum State { case idle, dragging, adjusting }
    private enum Handle: CaseIterable { case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left }
    private enum AdjustDrag {
        case move(start: NSPoint, original: NSRect)
        case resize(Handle, original: NSRect)
    }

    private var state: State = .idle
    private var selection: NSRect = .zero
    private var dragStart: NSPoint = .zero
    private var dragCurrent: NSPoint = .zero
    private var lastDragPoint: NSPoint = .zero
    private var spaceMoving = false
    private var adjustDrag: AdjustDrag?
    private var mouse: NSPoint?
    private var highlighted: SelectionWindowInfo?
    private var hintAlpha: CGFloat = 1
    private var hintTimer: Timer?
    private var toolbar: SelectionToolbarView?

    private let magnifierCells = 15
    private let magnifierSize: CGFloat = 120
    private let accent = NSColor(hex: "#7C3AED") ?? .systemPurple

    init(frame: NSRect, screen: NSScreen, session: SelectionSession) {
        self.session = session
        self.screen = screen
        self.displayID = screen.displayID
        self.scale = screen.backingScaleFactor
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        let hasMouse = NSMouseInRect(NSEvent.mouseLocation, screen.frame, false)
        if hasMouse {
            hintTimer = Timer.scheduledTimer(withTimeInterval: 2.8, repeats: false) { [weak self] _ in self?.fadeHint() }
        } else {
            hintAlpha = 0
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { hintTimer?.invalidate() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
            owner: self, userInfo: nil
        ))
    }

    // MARK: Coordinates

    /// Display-local rect (top-left origin) for a rect in this view.
    func region(for viewRect: NSRect) -> CaptureRegion {
        CaptureRegion(
            displayID: displayID,
            rect: CGRect(x: viewRect.minX, y: bounds.height - viewRect.maxY, width: viewRect.width, height: viewRect.height)
        ).pixelAligned()
    }

    func viewRect(fromDisplayRect rect: CGRect) -> NSRect {
        NSRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    private func snapped(_ point: NSPoint) -> NSPoint {
        NSPoint(x: (point.x * scale).rounded() / scale, y: (point.y * scale).rounded() / scale)
    }

    private func clamped(_ point: NSPoint) -> NSPoint {
        NSPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
    }

    private func viewRect(forWindow info: SelectionWindowInfo) -> NSRect {
        let global = Coordinates.appKitRect(fromCG: info.frame)
        return global.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
    }

    private func hitWindow(at point: NSPoint) -> SelectionWindowInfo? {
        let global = NSPoint(x: point.x + screen.frame.minX, y: point.y + screen.frame.minY)
        let cg = Coordinates.cgPoint(fromAppKit: global)
        return session.windowInfos.first { $0.frame.contains(cg) }
    }

    // MARK: State changes from the session

    func reset() {
        guard state != .idle else { return }
        state = .idle
        selection = .zero
        adjustDrag = nil
        removeToolbar()
        needsDisplay = true
    }

    func windowModeChanged() {
        if session.windowMode { reset() }
        highlighted = nil
        mouseLocationChanged()
        needsDisplay = true
    }

    func snapshotDidLoad() {
        if let mouse { setNeedsDisplay(magnifierFrame(for: mouse).insetBy(dx: -4, dy: -4)) }
    }

    func mouseLocationChanged() {
        guard let window else { return }
        let location = window.mouseLocationOutsideOfEventStream
        updateMouse(NSMouse(inside: bounds.contains(location) ? location : nil))
    }

    // MARK: Mouse

    private struct NSMouse { var inside: NSPoint? }

    private func updateMouse(_ mouseState: NSMouse) {
        let old = mouse
        mouse = mouseState.inside.map(snapped)
        invalidateDynamic(around: old)
        invalidateDynamic(around: mouse)
        if session.windowMode, state != .adjusting {
            let hit = mouse.flatMap(hitWindow(at:))
            if hit?.id != highlighted?.id {
                if let old = highlighted { setNeedsDisplay(viewRect(forWindow: old).insetBy(dx: -40, dy: -40)) }
                highlighted = hit
                if let hit { setNeedsDisplay(viewRect(forWindow: hit).insetBy(dx: -40, dy: -40)) }
            }
        }
        updateCursor()
    }

    override func mouseMoved(with event: NSEvent) {
        updateMouse(NSMouse(inside: convert(event.locationInWindow, from: nil)))
    }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        updateMouse(NSMouse(inside: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) {
        updateMouse(NSMouse(inside: nil))
    }

    override func cursorUpdate(with event: NSEvent) {
        updateCursor()
    }

    private func updateCursor() {
        guard let mouse else { return }
        if session.windowMode && state != .adjusting {
            NSCursor.pointingHand.set()
            return
        }
        if state == .adjusting {
            if let handle = handle(at: mouse) {
                switch handle {
                case .left, .right: NSCursor.resizeLeftRight.set()
                case .top, .bottom: NSCursor.resizeUpDown.set()
                default: NSCursor.crosshair.set()
                }
                return
            }
            if selection.contains(mouse) {
                if case .move = adjustDrag { NSCursor.closedHand.set() } else { NSCursor.openHand.set() }
                return
            }
        }
        NSCursor.crosshair.set()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        let point = clamped(snapped(convert(event.locationInWindow, from: nil)))
        if session.windowMode && state != .adjusting {
            if let info = highlighted ?? hitWindow(at: point) { session.finishWindow(info) }
            return
        }
        switch state {
        case .idle, .dragging:
            beginDrag(at: point)
        case .adjusting:
            if event.clickCount == 2, selection.contains(point) {
                performPrimaryAction()
                return
            }
            if let handle = handle(at: point) {
                adjustDrag = .resize(handle, original: selection)
            } else if selection.contains(point) {
                adjustDrag = .move(start: point, original: selection)
                NSCursor.closedHand.set()
            } else {
                beginDrag(at: point)
            }
        }
    }

    private func beginDrag(at point: NSPoint) {
        session.selectionStarted(on: self)
        removeToolbar()
        adjustDrag = nil
        state = .dragging
        dragStart = point
        dragCurrent = point
        lastDragPoint = point
        selection = NSRect(origin: point, size: .zero)
        hideHint()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let point = clamped(snapped(convert(event.locationInWindow, from: nil)))
        let old = mouse
        mouse = point
        invalidateDynamic(around: old)
        switch state {
        case .dragging:
            dragTo(point, modifiers: event.modifierFlags)
        case .adjusting:
            guard let adjustDrag else { break }
            switch adjustDrag {
            case .move(let start, let original):
                var moved = original.offsetBy(dx: point.x - start.x, dy: point.y - start.y)
                moved.origin.x = min(max(moved.minX, 0), bounds.width - moved.width)
                moved.origin.y = min(max(moved.minY, 0), bounds.height - moved.height)
                setSelection(moved)
            case .resize(let handle, let original):
                setSelection(resized(original, handle: handle, to: point, keepAspect: event.modifierFlags.contains(.shift)))
            }
        case .idle:
            break
        }
        invalidateDynamic(around: mouse)
    }

    private func dragTo(_ point: NSPoint, modifiers: NSEvent.ModifierFlags) {
        if spaceMoving {
            let dx = point.x - lastDragPoint.x
            let dy = point.y - lastDragPoint.y
            dragStart = NSPoint(x: dragStart.x + dx, y: dragStart.y + dy)
            dragCurrent = NSPoint(x: dragCurrent.x + dx, y: dragCurrent.y + dy)
        } else {
            dragCurrent = point
        }
        lastDragPoint = point
        updateDragSelection(modifiers: modifiers)
    }

    private func updateDragSelection(modifiers: NSEvent.ModifierFlags) {
        let a = dragStart
        var b = dragCurrent
        if modifiers.contains(.shift) {
            let side = max(abs(b.x - a.x), abs(b.y - a.y))
            b = NSPoint(x: a.x + side * (b.x >= a.x ? 1 : -1), y: a.y + side * (b.y >= a.y ? 1 : -1))
        }
        let rect: NSRect
        if modifiers.contains(.option) {
            let dx = abs(b.x - a.x), dy = abs(b.y - a.y)
            rect = NSRect(x: a.x - dx, y: a.y - dy, width: dx * 2, height: dy * 2)
        } else {
            rect = NSRect(corner: a, b)
        }
        setSelection(rect.intersection(bounds))
    }

    /// Right-click always cancels, whatever has focus.
    override func rightMouseDown(with event: NSEvent) {
        session.finish(.cancelled)
    }

    override func mouseUp(with event: NSEvent) {
        switch state {
        case .dragging:
            spaceMoving = false
            if selection.width < 3 || selection.height < 3 {
                state = .idle
                selection = .zero
                needsDisplay = true
                if session.options.clickSelectsScreen { session.finishScreen(from: self) }
                return
            }
            if session.options.adjustable {
                beginAdjusting(viewRect: selection)
            } else if event.modifierFlags.contains(.control), session.options.purpose == .screenshot {
                // Like macOS: holding Control copies the capture instead of the usual actions.
                session.finishAction(.copy, from: self, viewRect: selection)
            } else {
                session.finishArea(from: self, viewRect: selection)
            }
        case .adjusting:
            adjustDrag = nil
            updateCursor()
        case .idle:
            break
        }
    }

    // MARK: Adjusting

    func beginAdjusting(viewRect: NSRect) {
        session.selectionStarted(on: self)
        state = .adjusting
        hideHint()
        setSelection(viewRect.intersection(bounds))
        installToolbar()
        needsDisplay = true
    }

    private func setSelection(_ rect: NSRect) {
        let old = selection
        selection = rect
        let dirty = old.union(rect).insetBy(dx: -60, dy: -60)
        setNeedsDisplay(dirty)
        if let mouse { setNeedsDisplay(sizeLabelFrame(near: mouse).insetBy(dx: -4, dy: -4)) }
        layoutToolbar()
    }

    private func handleRects() -> [(Handle, NSRect)] {
        let r = selection
        let size: CGFloat = 12
        func box(_ x: CGFloat, _ y: CGFloat) -> NSRect { NSRect(x: x - size / 2, y: y - size / 2, width: size, height: size) }
        return [
            (.topLeft, box(r.minX, r.maxY)), (.top, box(r.midX, r.maxY)), (.topRight, box(r.maxX, r.maxY)),
            (.right, box(r.maxX, r.midY)), (.bottomRight, box(r.maxX, r.minY)), (.bottom, box(r.midX, r.minY)),
            (.bottomLeft, box(r.minX, r.minY)), (.left, box(r.minX, r.midY)),
        ]
    }

    private func handle(at point: NSPoint) -> Handle? {
        guard state == .adjusting else { return nil }
        return handleRects().first { $0.1.insetBy(dx: -4, dy: -4).contains(point) }?.0
    }

    private func resized(_ original: NSRect, handle: Handle, to point: NSPoint, keepAspect: Bool) -> NSRect {
        var minX = original.minX, maxX = original.maxX, minY = original.minY, maxY = original.maxY
        switch handle {
        case .topLeft: minX = point.x; maxY = point.y
        case .top: maxY = point.y
        case .topRight: maxX = point.x; maxY = point.y
        case .right: maxX = point.x
        case .bottomRight: maxX = point.x; minY = point.y
        case .bottom: minY = point.y
        case .bottomLeft: minX = point.x; minY = point.y
        case .left: minX = point.x
        }
        var rect = NSRect(corner: NSPoint(x: minX, y: minY), NSPoint(x: maxX, y: maxY))
        if keepAspect, original.height > 0 {
            let aspect = original.width / original.height
            if rect.width / max(rect.height, 1) > aspect {
                rect.size.width = rect.height * aspect
            } else {
                rect.size.height = rect.width / aspect
            }
            if [.topLeft, .left, .bottomLeft].contains(handle) { rect.origin.x = original.maxX - rect.width }
            if [.bottomLeft, .bottom, .bottomRight].contains(handle) { rect.origin.y = original.maxY - rect.height }
        }
        return rect.intersection(bounds)
    }

    private func installToolbar() {
        removeToolbar()
        guard !session.options.actions.isEmpty else { return }
        let bar = SelectionToolbarView(actions: session.options.actions, purpose: session.options.purpose)
        bar.onAction = { [weak self] action in
            guard let self else { return }
            self.session.finishAction(action, from: self, viewRect: self.selection)
        }
        bar.onCancel = { [weak self] in self?.session.finish(.cancelled) }
        addSubview(bar)
        toolbar = bar
        layoutToolbar()
    }

    private func removeToolbar() {
        toolbar?.removeFromSuperview()
        toolbar = nil
    }

    private func layoutToolbar() {
        guard let toolbar, state == .adjusting else { return }
        let region = region(for: selection)
        toolbar.setSize(width: Int(region.rect.width.rounded()), height: Int(region.rect.height.rounded()))
        let size = toolbar.fittingSize
        var origin = NSPoint(x: selection.midX - size.width / 2, y: selection.minY - size.height - 10)
        if origin.y < 6 {
            origin.y = selection.maxY + 10
            if origin.y + size.height > bounds.height - 6 { origin.y = selection.minY + 10 }
        }
        origin.x = min(max(origin.x, 6), bounds.width - size.width - 6)
        toolbar.frame = NSRect(origin: origin, size: size)
    }

    private func performPrimaryAction() {
        guard state == .adjusting, selection.width >= 1, selection.height >= 1 else { return }
        if let first = session.options.actions.first {
            session.finishAction(first, from: self, viewRect: selection)
        } else {
            session.finishArea(from: self, viewRect: selection)
        }
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 53: // Esc
            session.finish(.cancelled)
        case 49: // Space
            if state == .dragging {
                spaceMoving = true
                lastDragPoint = dragCurrent
            } else if session.options.allowsWindowMode, !event.isARepeat {
                if state == .adjusting { reset() }
                session.windowMode.toggle()
            }
        case 36, 76: // Return, Enter
            if state == .adjusting {
                performPrimaryAction()
            } else if state == .idle, session.options.clickSelectsScreen {
                session.finishScreen(from: self)
            }
        case 123, 124, 125, 126:
            let dx: CGFloat = event.keyCode == 123 ? -step : (event.keyCode == 124 ? step : 0)
            let dy: CGFloat = event.keyCode == 125 ? -step : (event.keyCode == 126 ? step : 0)
            if state == .adjusting {
                if event.modifierFlags.contains(.option) {
                    var rect = selection
                    rect.size.width = max(4, rect.width + dx)
                    rect.size.height = max(4, rect.height - dy)
                    rect.origin.y = selection.maxY - rect.height
                    setSelection(rect.intersection(bounds))
                } else {
                    var rect = selection.offsetBy(dx: dx, dy: dy)
                    rect.origin.x = min(max(rect.minX, 0), bounds.width - rect.width)
                    rect.origin.y = min(max(rect.minY, 0), bounds.height - rect.height)
                    setSelection(rect)
                }
            } else {
                moveMouse(dx: dx, dy: dy)
            }
        default:
            if event.modifierFlags.contains(.command), event.charactersIgnoringModifiers == "c",
               state == .adjusting, session.options.actions.contains(.copy) {
                session.finishAction(.copy, from: self, viewRect: selection)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceMoving = false }
    }

    override func flagsChanged(with event: NSEvent) {
        if state == .dragging { updateDragSelection(modifiers: event.modifierFlags) }
    }

    /// Arrow keys move the pointer one point (ten with Shift) for pixel-exact edges.
    private func moveMouse(dx: CGFloat, dy: CGFloat) {
        let global = NSEvent.mouseLocation
        let target = NSPoint(x: global.x + dx, y: global.y + dy)
        CGWarpMouseCursorPosition(Coordinates.cgPoint(fromAppKit: target))
        CGAssociateMouseAndMouseCursorPosition(1)
        let local = NSPoint(x: target.x - screen.frame.minX, y: target.y - screen.frame.minY)
        if state == .dragging {
            let old = mouse
            mouse = clamped(snapped(local))
            invalidateDynamic(around: old)
            dragTo(clamped(snapped(local)), modifiers: NSEvent.modifierFlags)
            invalidateDynamic(around: mouse)
        } else {
            updateMouse(NSMouse(inside: bounds.contains(local) ? local : nil))
        }
    }

    // MARK: Hint

    private var hintText: String {
        if let hint = session.options.hint { return hint }
        switch session.options.purpose {
        case .screenshot: return "Drag to capture  ·  Space: window  ·  Esc: cancel"
        case .allInOne: return "Drag to select  ·  Space: window  ·  Return: capture  ·  Esc: cancel"
        case .record: return "Drag to record an area  ·  Click: whole screen  ·  Space: window  ·  Esc: cancel"
        case .scrolling: return "Select the part that scrolls  ·  Esc: cancel"
        case .text: return "Drag over the text to copy  ·  Space: window  ·  Esc: cancel"
        case .selfTimer: return "Drag an area or click for the whole screen  ·  Esc: cancel"
        }
    }

    private func hintFrame() -> NSRect {
        let size = (hintText as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)])
        let width = size.width + 28, height: CGFloat = 30
        return NSRect(x: bounds.midX - width / 2, y: bounds.maxY - height - 56, width: width, height: height)
    }

    private func fadeHint() {
        guard hintAlpha > 0 else { return }
        hintAlpha = max(0, hintAlpha - 0.1)
        setNeedsDisplay(hintFrame().insetBy(dx: -4, dy: -4))
        if hintAlpha > 0 {
            hintTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: false) { [weak self] _ in self?.fadeHint() }
        }
    }

    private func hideHint() {
        guard hintAlpha > 0 else { return }
        hintTimer?.invalidate()
        hintAlpha = 0
        setNeedsDisplay(hintFrame().insetBy(dx: -4, dy: -4))
    }

    // MARK: Drawing

    private var showsMagnifierNow: Bool {
        session.options.showsMagnifier && !session.windowMode && state != .adjusting && session.snapshots[displayID] != nil
    }

    private func magnifierFrame(for point: NSPoint) -> NSRect {
        let width = magnifierSize, height = magnifierSize + 40
        var x = point.x + 26
        var y = point.y - 26 - height
        if x + width > bounds.maxX - 4 { x = point.x - 26 - width }
        if y < bounds.minY + 4 { y = point.y + 26 }
        return NSRect(x: x, y: y, width: width, height: height)
    }

    private func sizeLabelFrame(near point: NSPoint) -> NSRect {
        NSRect(x: point.x + 14, y: point.y - 44, width: 150, height: 26)
    }

    /// Everything that follows the pointer.
    private func invalidateDynamic(around point: NSPoint?) {
        guard let point else { return }
        if session.options.showsCrosshair {
            setNeedsDisplay(NSRect(x: point.x - 2, y: 0, width: 4, height: bounds.height))
            setNeedsDisplay(NSRect(x: 0, y: point.y - 2, width: bounds.width, height: 4))
        }
        setNeedsDisplay(magnifierFrame(for: point).insetBy(dx: -12, dy: -12))
        setNeedsDisplay(sizeLabelFrame(near: point).insetBy(dx: -4, dy: -4))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        if !session.options.freeze {
            // An all but invisible wash so every pixel of the overlay takes the mouse.
            context.setFillColor(NSColor.black.withAlphaComponent(0.004).cgColor)
            context.fill(dirtyRect)
        }

        if session.windowMode && state != .adjusting {
            if let highlighted { drawWindowHighlight(highlighted, in: context) }
        } else if state != .idle, selection.width > 0 || selection.height > 0 {
            drawSelection(in: context)
        }

        if let mouse, state != .adjusting, !session.windowMode {
            if session.options.showsCrosshair { drawCrosshair(at: mouse, in: context) }
            if state == .dragging { drawSizeLabel(near: mouse) }
            if showsMagnifierNow { drawMagnifier(at: mouse, in: context) }
        }

        if hintAlpha > 0 { drawHint() }
    }

    private func drawSelection(in context: CGContext) {
        context.saveGState()
        context.setFillColor(NSColor.black.withAlphaComponent(session.options.freeze ? 0.45 : 0.32).cgColor)
        context.addRect(bounds)
        context.addRect(selection)
        context.fillPath(using: .evenOdd)
        context.restoreGState()

        let border = selection.insetBy(dx: -0.5, dy: -0.5)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
        context.setLineWidth(1)
        context.stroke(border)

        if state == .adjusting {
            for (_, rect) in handleRects() {
                let dot = rect.insetBy(dx: 2, dy: 2)
                context.saveGState()
                context.setShadow(offset: .zero, blur: 3, color: NSColor.black.withAlphaComponent(0.5).cgColor)
                context.setFillColor(NSColor.white.cgColor)
                context.fillEllipse(in: dot)
                context.restoreGState()
                context.setStrokeColor(accent.cgColor)
                context.setLineWidth(1.5)
                context.strokeEllipse(in: dot)
            }
        }
    }

    private func drawWindowHighlight(_ info: SelectionWindowInfo, in context: CGContext) {
        let rect = viewRect(forWindow: info)
        context.saveGState()
        context.setFillColor(accent.withAlphaComponent(0.22).cgColor)
        context.fill(rect)
        context.setStrokeColor(accent.withAlphaComponent(0.9).cgColor)
        context.setLineWidth(2)
        context.stroke(rect.insetBy(dx: 1, dy: 1))
        context.restoreGState()
        let title = info.appName + (info.title.isEmpty ? "" : " — \(info.title)")
        let size = "\(Int(info.frame.width)) × \(Int(info.frame.height))"
        drawPill("\(title)   \(size)", center: NSPoint(x: rect.midX, y: rect.midY), maxWidth: max(160, rect.width - 20))
    }

    private func drawCrosshair(at point: NSPoint, in context: CGContext) {
        context.saveGState()
        context.setLineWidth(1)
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        context.strokeLineSegments(between: [
            NSPoint(x: point.x + 0.5, y: 0), NSPoint(x: point.x + 0.5, y: bounds.height),
            NSPoint(x: 0, y: point.y - 0.5), NSPoint(x: bounds.width, y: point.y - 0.5),
        ])
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
        context.strokeLineSegments(between: [
            NSPoint(x: point.x - 0.5, y: 0), NSPoint(x: point.x - 0.5, y: bounds.height),
            NSPoint(x: 0, y: point.y + 0.5), NSPoint(x: bounds.width, y: point.y + 0.5),
        ])
        context.restoreGState()
    }

    private func drawSizeLabel(near point: NSPoint) {
        let region = region(for: selection)
        let text = "\(Int(region.rect.width.rounded())) × \(Int(region.rect.height.rounded()))"
        let frame = sizeLabelFrame(near: point)
        drawPill(text, origin: NSPoint(x: frame.minX, y: frame.minY), maxWidth: frame.width)
    }

    private func drawMagnifier(at point: NSPoint, in context: CGContext) {
        guard let shot = session.snapshots[displayID] else { return }
        let frame = magnifierFrame(for: point)
        let box = NSRect(x: frame.minX, y: frame.maxY - magnifierSize, width: magnifierSize, height: magnifierSize)
        let n = magnifierCells
        let cell = box.width / CGFloat(n)
        let s = shot.scale
        let px = Int((point.x * s).rounded(.down))
        let py = Int(((bounds.height - point.y) * s).rounded(.down))
        let wanted = CGRect(x: px - n / 2, y: py - n / 2, width: n, height: n)
        let available = wanted.intersection(CGRect(x: 0, y: 0, width: shot.image.width, height: shot.image.height))

        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -3), blur: 10, color: NSColor.black.withAlphaComponent(0.5).cgColor)
        let outline = CGPath(roundedRect: box, cornerWidth: 12, cornerHeight: 12, transform: nil)
        context.addPath(outline)
        context.setFillColor(NSColor.black.cgColor)
        context.fillPath()
        context.restoreGState()

        context.saveGState()
        context.addPath(outline)
        context.clip()
        if !available.isNull, available.width > 0, let crop = shot.image.cropping(to: available) {
            let dx = (available.minX - wanted.minX) * cell
            let dyTop = (available.minY - wanted.minY) * cell
            let dest = CGRect(
                x: box.minX + dx, y: box.maxY - dyTop - available.height * cell,
                width: available.width * cell, height: available.height * cell
            )
            context.interpolationQuality = .none
            context.draw(crop, in: dest)
        }
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.09).cgColor)
        context.setLineWidth(1)
        var lines: [CGPoint] = []
        for i in 1..<n {
            let offset = CGFloat(i) * cell
            lines += [CGPoint(x: box.minX + offset, y: box.minY), CGPoint(x: box.minX + offset, y: box.maxY)]
            lines += [CGPoint(x: box.minX, y: box.minY + offset), CGPoint(x: box.maxX, y: box.minY + offset)]
        }
        context.strokeLineSegments(between: lines)
        let center = CGRect(x: box.minX + CGFloat(n / 2) * cell, y: box.minY + CGFloat(n / 2) * cell, width: cell, height: cell)
        context.setStrokeColor(NSColor.black.withAlphaComponent(0.8).cgColor)
        context.stroke(center.insetBy(dx: -1, dy: -1))
        context.setStrokeColor(NSColor.white.cgColor)
        context.stroke(center)
        context.restoreGState()

        context.addPath(outline)
        context.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
        context.setLineWidth(1.5)
        context.strokePath()

        // Position and color under the pointer.
        let local = NSPoint(x: point.x, y: bounds.height - point.y)
        let color = shot.image.color(atPixel: CGPoint(x: px, y: py))
        let hex = color?.hexString ?? ""
        let label = NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: 34)
        let labelPath = CGPath(roundedRect: label, cornerWidth: 8, cornerHeight: 8, transform: nil)
        context.addPath(labelPath)
        context.setFillColor(NSColor.black.withAlphaComponent(0.78).cgColor)
        context.fillPath()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        ("\(Int(local.x)), \(Int(local.y))" as NSString).draw(at: NSPoint(x: label.minX + 8, y: label.minY + 18), withAttributes: attrs)
        if let color {
            let swatch = NSRect(x: label.minX + 8, y: label.minY + 5, width: 10, height: 10)
            context.setFillColor(color.cgColor)
            context.fill(swatch)
            context.setStrokeColor(NSColor.white.withAlphaComponent(0.6).cgColor)
            context.stroke(swatch)
            (hex as NSString).draw(at: NSPoint(x: label.minX + 23, y: label.minY + 3), withAttributes: attrs)
        }
    }

    private func drawHint() {
        let frame = hintFrame()
        let path = NSBezierPath(roundedRect: frame, xRadius: frame.height / 2, yRadius: frame.height / 2)
        NSColor.black.withAlphaComponent(0.72 * hintAlpha).setFill()
        path.fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(hintAlpha),
        ]
        let size = (hintText as NSString).size(withAttributes: attrs)
        (hintText as NSString).draw(at: NSPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2), withAttributes: attrs)
    }

    private func drawPill(_ text: String, origin: NSPoint? = nil, center: NSPoint? = nil, maxWidth: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        var size = (text as NSString).size(withAttributes: attrs)
        size.width = min(size.width, maxWidth - 16)
        let frameSize = NSSize(width: size.width + 16, height: size.height + 8)
        let frameOrigin: NSPoint
        if let center {
            frameOrigin = NSPoint(x: center.x - frameSize.width / 2, y: center.y - frameSize.height / 2)
        } else {
            frameOrigin = origin ?? .zero
        }
        let frame = NSRect(origin: frameOrigin, size: frameSize)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6).fill()
        (text as NSString).draw(
            with: NSRect(x: frame.minX + 8, y: frame.minY + 4, width: size.width, height: size.height),
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs
        )
    }
}

// MARK: - Toolbar

/// Buttons under an adjustable selection: the actions, recording options, size and cancel.
final class SelectionToolbarView: NSVisualEffectView {
    var onAction: ((SelectionAction) -> Void)?
    var onCancel: (() -> Void)?

    private let actions: [SelectionAction]
    private let sizeLabel = NSTextField(labelWithString: "")
    private let stack = NSStackView()

    init(actions: [SelectionAction], purpose: SelectionPurpose) {
        self.actions = actions
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.masksToBounds = true

        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        for (index, action) in actions.enumerated() {
            stack.addArrangedSubview(index == 0 ? primaryButton(action, tag: index) : iconButton(action.symbol, tip: action.title, tag: index))
        }
        if purpose == .record {
            let options = iconButton("gearshape", tip: "Recording options", tag: -2)
            options.action = #selector(showRecordingOptions(_:))
            stack.addArrangedSubview(options)
        }
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        sizeLabel.textColor = .secondaryLabelColor
        stack.addArrangedSubview(divider())
        stack.addArrangedSubview(sizeLabel)
        let cancel = iconButton("xmark", tip: "Cancel (Esc)", tag: -1)
        cancel.action = #selector(cancelTapped)
        stack.addArrangedSubview(cancel)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func setSize(width: Int, height: Int) {
        sizeLabel.stringValue = "\(width) × \(height)"
    }

    private func primaryButton(_ action: SelectionAction, tag: Int) -> NSButton {
        let button = NSButton(title: " " + action.title, image: NSImage(systemSymbolName: action.symbol, accessibilityDescription: nil) ?? NSImage(), target: self, action: #selector(tapped(_:)))
        button.tag = tag
        button.isBordered = false
        button.imagePosition = .imageLeading
        button.wantsLayer = true
        button.layer?.backgroundColor = (NSColor(hex: "#7C3AED") ?? .systemPurple).cgColor
        button.layer?.cornerRadius = 7
        button.contentTintColor = .white
        button.attributedTitle = NSAttributedString(string: " " + action.title + "  ", attributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
        ])
        button.refusesFirstResponder = true
        button.toolTip = action.title + " (Return)"
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }

    private func iconButton(_ symbol: String, tip: String, tag: Int) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage()
        let button = NSButton(image: image, target: self, action: #selector(tapped(_:)))
        button.tag = tag
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: 13.5, weight: .medium)
        button.contentTintColor = .white
        button.toolTip = tip
        button.refusesFirstResponder = true
        button.widthAnchor.constraint(equalToConstant: 30).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }

    private func divider() -> NSView {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.2).cgColor
        view.widthAnchor.constraint(equalToConstant: 1).isActive = true
        view.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return view
    }

    @objc private func tapped(_ sender: NSButton) {
        guard sender.tag >= 0, sender.tag < actions.count else { return }
        onAction?(actions[sender.tag])
    }

    @objc private func cancelTapped() {
        onCancel?()
    }

    // MARK: Recording options

    private struct Toggle {
        let title: String
        let key: String
    }

    private let recordingToggles: [Toggle] = [
        Toggle(title: "Microphone", key: PrefKey.recordMicrophone),
        Toggle(title: "Computer Audio", key: PrefKey.recordSystemAudio),
        Toggle(title: "Camera", key: PrefKey.recordCamera),
        Toggle(title: "Show Cursor", key: PrefKey.recordShowCursor),
        Toggle(title: "Highlight Clicks", key: PrefKey.recordHighlightClicks),
        Toggle(title: "Show Keystrokes", key: PrefKey.recordShowKeystrokes),
        Toggle(title: "Countdown", key: PrefKey.recordCountdown),
        Toggle(title: "Dim Outside Area", key: PrefKey.recordDimOutside),
        Toggle(title: "Hide Desktop Icons", key: PrefKey.recordHideDesktopIcons),
    ]

    @objc private func showRecordingOptions(_ sender: NSButton) {
        let menu = NSMenu()
        for (index, toggle) in recordingToggles.enumerated() {
            let item = NSMenuItem(title: toggle.title, action: #selector(toggleOption(_:)), keyEquivalent: "")
            item.target = self
            item.tag = index
            item.state = Prefs.store.bool(forKey: toggle.key) ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc private func toggleOption(_ item: NSMenuItem) {
        let toggle = recordingToggles[item.tag]
        let newValue = !Prefs.store.bool(forKey: toggle.key)
        Prefs.store.set(newValue, forKey: toggle.key)
        if newValue, toggle.key == PrefKey.recordShowKeystrokes, !Permissions.hasAccessibility {
            Toast.show("Keystrokes need Accessibility permission", detail: "Facet will ask when the recording starts.", symbol: "keyboard")
        }
    }
}
