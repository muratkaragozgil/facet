import AppKit

/// The bar at the bottom of the editor: undo and redo, the zoom menu and the image size on the
/// left; Copy Text, Pin, the drag-out handle, Save As…, Save, Copy and Done on the right.
final class AnnotateActionBar: NSVisualEffectView {
    enum ZoomCommand {
        case zoomIn, zoomOut, actualSize, fit, percent(CGFloat)
    }

    var onUndo: (() -> Void)?
    var onRedo: (() -> Void)?
    var onZoom: ((ZoomCommand) -> Void)?
    var onCopy: (() -> Void)?
    var onSave: (() -> Void)?
    var onSaveAs: (() -> Void)?
    var onSaveProject: (() -> Void)?
    var onPin: (() -> Void)?
    var onCopyText: (() -> Void)?
    var onDone: (() -> Void)?

    let dragHandle = AnnotateDragHandle()
    private var undoButton: AnnotateBarButton!
    private var redoButton: AnnotateBarButton!
    private let zoomPopup = NSPopUpButton(frame: .zero, pullsDown: true)
    private let infoLabel = AnnotateUI.label("", size: 11, color: .secondaryLabelColor)
    private var saveAsButton: NSComboButton!

    static let height: CGFloat = 48

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: Self.height))
        material = .titlebar
        blendingMode = .withinWindow
        state = .followsWindowActiveState
        translatesAutoresizingMaskIntoConstraints = false
        build()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        let border = AnnotateHairline()
        addSubview(border)

        undoButton = AnnotateBarButton(symbols: ["arrow.uturn.backward"], help: "Undo (⌘Z)") { [weak self] in self?.onUndo?() }
        redoButton = AnnotateBarButton(symbols: ["arrow.uturn.forward"], help: "Redo (⇧⌘Z)") { [weak self] in self?.onRedo?() }

        zoomPopup.translatesAutoresizingMaskIntoConstraints = false
        zoomPopup.controlSize = .small
        zoomPopup.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        zoomPopup.bezelStyle = .push
        zoomPopup.toolTip = "Zoom — pinch, or ⌘+ ⌘− ⌘0 (actual size) ⌘9 (fit)"
        zoomPopup.addItem(withTitle: "100%")
        let entries: [(String, ZoomCommand)] = [
            ("Zoom In", .zoomIn), ("Zoom Out", .zoomOut), ("Actual Size", .actualSize), ("Zoom to Fit", .fit),
        ]
        for (title, command) in entries {
            zoomPopup.menu?.addItem(ClosureMenuItem(title: title) { [weak self] in self?.onZoom?(command) })
        }
        zoomPopup.menu?.addItem(.separator())
        for percent in [50, 100, 200, 400] {
            zoomPopup.menu?.addItem(ClosureMenuItem(title: "\(percent)%") { [weak self] in
                self?.onZoom?(.percent(CGFloat(percent) / 100))
            })
        }
        zoomPopup.widthAnchor.constraint(equalToConstant: 76).isActive = true
        infoLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let left = AnnotateUI.hStack([undoButton, redoButton, AnnotateUI.separator(), zoomPopup, infoLabel], spacing: 6)

        let copyText = AnnotateBarButton(symbols: ["text.viewfinder"], help: "Copy Text (recognize text in the image)") { [weak self] in
            self?.onCopyText?()
        }
        let pin = AnnotateBarButton(symbols: ["pin", "pin.fill"], help: "Pin to Screen") { [weak self] in self?.onPin?() }

        let saveMenu = NSMenu()
        saveMenu.addItem(ClosureMenuItem(title: "Save Image As…") { [weak self] in self?.onSaveAs?() })
        saveMenu.addItem(ClosureMenuItem(title: "Save as Facet Project…") { [weak self] in self?.onSaveProject?() })
        saveAsButton = NSComboButton(title: "Save As…", menu: saveMenu, target: self, action: #selector(saveAsClicked(_:)))
        saveAsButton.translatesAutoresizingMaskIntoConstraints = false
        saveAsButton.toolTip = "Save As… (⇧⌘S) — the arrow also saves an editable Facet project"

        let save = AnnotateButton(title: "Save", symbol: "square.and.arrow.down") { [weak self] in self?.onSave?() }
        save.toolTip = "Save (⌘S)"
        let copy = AnnotateButton(title: "Copy", symbol: "doc.on.doc") { [weak self] in self?.onCopy?() }
        copy.toolTip = "Copy the image (⌘C with nothing selected)"
        let done = AnnotateButton(title: "Done") { [weak self] in self?.onDone?() }
        done.bezelColor = AnnotateSymbols.brand
        done.toolTip = "Keep the changes and close (⌘Return)"
        done.widthAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true

        let right = AnnotateUI.hStack([copyText, pin, dragHandle, AnnotateUI.separator(), saveAsButton, save, copy, done], spacing: 6)
        right.setCustomSpacing(10, after: dragHandle)

        addSubview(left)
        addSubview(right)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            border.leadingAnchor.constraint(equalTo: leadingAnchor),
            border.trailingAnchor.constraint(equalTo: trailingAnchor),
            border.topAnchor.constraint(equalTo: topAnchor),
            border.heightAnchor.constraint(equalToConstant: 1),
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
            left.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
        ])
    }

    @objc private func saveAsClicked(_ sender: Any?) {
        onSaveAs?()
    }

    func setZoom(_ zoom: CGFloat) {
        let title = "\(Int((zoom * 100).rounded()))%"
        if zoomPopup.item(at: 0)?.title != title {
            zoomPopup.item(at: 0)?.title = title
            zoomPopup.synchronizeTitleAndSelectedItem()
        }
    }

    func setInfo(_ text: String) {
        infoLabel.stringValue = text
        infoLabel.toolTip = text
    }

    func setUndo(canUndo: Bool, canRedo: Bool, undoTitle: String, redoTitle: String) {
        undoButton.isEnabled = canUndo
        redoButton.isEnabled = canRedo
        undoButton.toolTip = "\(undoTitle) (⌘Z)"
        redoButton.toolTip = "\(redoTitle) (⇧⌘Z)"
    }
}
