import AppKit

/// The row of tools at the top of the editor window (it sits in the title bar, right of the
/// window buttons): every drawing tool with its shortcut in the tooltip, the image menu (rotate,
/// flip, resize) and the background toggle.
final class AnnotateToolBar: NSView {
    enum ImageAction {
        case rotateLeft, rotateRight, flipHorizontal, flipVertical, resize, resetCrop
    }

    private let editor: AnnotateEditor
    var onTool: ((AnnotateTool) -> Void)?
    var onImageAction: ((ImageAction) -> Void)?
    var onBackground: (() -> Void)?

    private var toolButtons: [AnnotateTool: AnnotateBarButton] = [:]
    private(set) var backgroundButton: AnnotateBarButton!
    private(set) var imageButton: AnnotateBarButton!

    /// Tools in groups; a wider gap separates groups.
    static let groups: [[AnnotateTool]] = [
        [.select],
        [.arrow, .line, .rectangle, .filledRectangle, .ellipse],
        [.text, .counter],
        [.pencil, .highlighter],
        [.blur, .pixelate, .spotlight],
        [.crop],
    ]

    init(editor: AnnotateEditor) {
        self.editor = editor
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        var groupViews: [NSView] = []
        for group in Self.groups {
            let buttons = group.map { tool -> AnnotateBarButton in
                let button = AnnotateBarButton(symbols: tool.symbolNames, help: "\(tool.help)  (\(tool.shortcut.uppercased()))") { [weak self] in
                    self?.onTool?(tool)
                }
                toolButtons[tool] = button
                return button
            }
            groupViews.append(AnnotateUI.hStack(buttons, spacing: 1))
        }
        let tools = AnnotateUI.hStack(groupViews, spacing: 10)

        imageButton = AnnotateBarButton(symbols: ["rotate.right", "crop.rotate"], help: "Rotate, flip or resize the image") { [weak self] in
            self?.showImageMenu()
        }
        backgroundButton = AnnotateBarButton(symbols: ["rectangle.center.inset.filled", "rectangle.inset.filled", "photo.on.rectangle"],
                                             help: "Background") { [weak self] in
            self?.onBackground?()
        }
        let extras = AnnotateUI.hStack([imageButton, backgroundButton], spacing: 1)

        let row = AnnotateUI.hStack([tools, AnnotateUI.separator(), extras], spacing: 10)
        addSubview(row)
        NSLayoutConstraint.activate([
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.centerXAnchor.constraint(equalTo: centerXAnchor).annotatePriority(.defaultLow),
            row.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update() {
        for (tool, button) in toolButtons {
            button.isOn = tool == editor.tool
        }
    }

    func setBackgroundPanelVisible(_ visible: Bool) {
        backgroundButton.isOn = visible
    }

    private func showImageMenu() {
        let menu = NSMenu()
        func add(_ title: String, _ symbol: String, _ action: ImageAction) {
            let item = ClosureMenuItem(title: title) { [weak self] in self?.onImageAction?(action) }
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        add("Rotate Left", "rotate.left", .rotateLeft)
        add("Rotate Right", "rotate.right", .rotateRight)
        menu.addItem(.separator())
        add("Flip Horizontal", "arrow.left.and.right.righttriangle.left.righttriangle.right", .flipHorizontal)
        add("Flip Vertical", "arrow.up.and.down.righttriangle.up.righttriangle.down", .flipVertical)
        menu.addItem(.separator())
        add("Resize Image…", "arrow.up.left.and.arrow.down.right", .resize)
        if editor.document.canvasRect != editor.document.baseRect {
            add("Reset Crop", "crop", .resetCrop)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: imageButton.bounds.height + 4), in: imageButton)
    }
}

extension NSLayoutConstraint {
    /// The constraint with a priority, for building constraint lists inline.
    func annotatePriority(_ priority: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        self.priority = priority
        return self
    }
}
