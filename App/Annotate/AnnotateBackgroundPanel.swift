import AppKit
import UniformTypeIdentifiers

/// The Background tool's inspector, at the right of the canvas: fill (none, 20 gradients, a solid
/// color, the desktop picture or an image file), padding, corner radius, shadow, aspect ratio,
/// alignment, Auto-balance, and named presets (one of which can be applied to every image opened
/// in Annotate). It uses Facet's shared `BackgroundStyle`, so results match window captures.
final class AnnotateBackgroundPanel: NSVisualEffectView {
    private let editor: AnnotateEditor
    private var syncers: [() -> Void] = []
    private let content = AnnotateFlippedView()
    private var controls: [NSControl] = []
    private var presetPopup: AnnotatePopUp?

    static let width: CGFloat = 264

    init(editor: AnnotateEditor) {
        self.editor = editor
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 600))
        material = .sidebar
        blendingMode = .withinWindow
        state = .followsWindowActiveState
        translatesAutoresizingMaskIntoConstraints = false
        build()
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update() {
        syncers.forEach { $0() }
    }

    // MARK: Model

    /// The background being edited (the last one used while the tool is off).
    private var background: AnnotateBackground {
        editor.document.background ?? AnnotateBackgroundPresets.last
    }

    private func change(_ name: String, key: String? = nil, _ body: (inout AnnotateBackground) -> Void) {
        var updated = background
        body(&updated)
        editor.setBackground(updated, name: name, coalesceKey: key)
    }

    // MARK: Building

    private func build() {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.hasHorizontalScroller = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = content
        addSubview(scroll)

        let border = AnnotateHairline()
        addSubview(border)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 18, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: Self.width),
            border.leadingAnchor.constraint(equalTo: leadingAnchor),
            border.topAnchor.constraint(equalTo: topAnchor),
            border.bottomAnchor.constraint(equalTo: bottomAnchor),
            border.widthAnchor.constraint(equalToConstant: 1),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        let inner = Self.width - 1 - 28

        // Header with the on/off switch.
        let title = AnnotateUI.label("Background", size: 13, color: .labelColor, weight: .semibold)
        let toggle = NSSwitch()
        toggle.controlSize = .small
        toggle.translatesAutoresizingMaskIntoConstraints = false
        toggle.target = self
        toggle.action = #selector(toggleBackground(_:))
        toggle.toolTip = "Show the background"
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        let header = AnnotateUI.hStack([title, spacer, toggle])
        header.widthAnchor.constraint(equalToConstant: inner).isActive = true
        stack.addArrangedSubview(header)
        syncers.append { [weak self] in toggle.state = self?.editor.document.background == nil ? .off : .on }

        // Fill.
        stack.addArrangedSubview(sectionLabel("Fill"))
        stack.addArrangedSubview(gradientGrid())
        stack.addArrangedSubview(otherFills())

        // Sliders.
        stack.setCustomSpacing(14, after: stack.arrangedSubviews.last ?? header)
        stack.addArrangedSubview(sliderRow("Padding", range: 0...200, width: inner, format: { "\(Int($0.rounded()))" },
                                           get: { $0.style.padding }, set: { $0.style.padding = $1 }, name: "Change Padding", key: "bg.padding"))
        stack.addArrangedSubview(sliderRow("Corner radius", range: 0...60, width: inner, format: { "\(Int($0.rounded()))" },
                                           get: { $0.style.cornerRadius }, set: { $0.style.cornerRadius = $1 }, name: "Change Corner Radius", key: "bg.radius"))
        stack.addArrangedSubview(sliderRow("Shadow", range: 0...1, width: inner, format: { "\(Int(($0 * 100).rounded()))%" },
                                           get: { $0.style.shadow }, set: { $0.style.shadow = $1 }, name: "Change Shadow", key: "bg.shadow"))

        // Aspect and alignment.
        let aspects = CanvasAspect.allCases
        let aspectPopup = AnnotatePopUp(items: aspects.map(\.title)) { [weak self] index in
            guard index >= 0, index < aspects.count else { return }
            self?.change("Change Aspect Ratio") { $0.style.aspect = aspects[index] }
        }
        controls.append(aspectPopup)
        syncers.append { [weak self] in
            guard let self else { return }
            aspectPopup.selectItem(at: aspects.firstIndex(of: self.background.style.aspect) ?? 0)
        }
        let alignment = AnnotateAlignmentGrid()
        alignment.onSelect = { [weak self] value in
            self?.change("Change Alignment") { $0.style.alignment = value }
        }
        syncers.append { [weak self] in
            guard let self else { return }
            alignment.selected = self.background.style.alignment
            alignment.isEnabled = self.background.style.aspect != .auto
        }
        let aspectColumn = NSStackView(views: [sectionLabel("Aspect ratio"), aspectPopup])
        aspectColumn.orientation = .vertical
        aspectColumn.alignment = .leading
        aspectColumn.spacing = 6
        let alignColumn = NSStackView(views: [sectionLabel("Alignment"), alignment])
        alignColumn.orientation = .vertical
        alignColumn.alignment = .leading
        alignColumn.spacing = 6
        let layoutRow = AnnotateUI.hStack([aspectColumn, alignColumn], spacing: 24)
        layoutRow.alignment = .top
        stack.addArrangedSubview(layoutRow)

        // Auto-balance.
        let balance = NSButton(checkboxWithTitle: "Auto-balance", target: self, action: #selector(toggleAutoBalance(_:)))
        balance.controlSize = .small
        balance.toolTip = "Trims an even-colored margin around the screenshot so the padding alone sets the spacing"
        controls.append(balance)
        syncers.append { [weak self] in balance.state = self?.background.autoBalance == true ? .on : .off }
        let balanceHelp = AnnotateUI.label("Trims a one-color margin so spacing looks even.", size: 10, color: .tertiaryLabelColor)
        balanceHelp.lineBreakMode = .byWordWrapping
        balanceHelp.maximumNumberOfLines = 2
        balanceHelp.preferredMaxLayoutWidth = inner
        stack.addArrangedSubview(balance)
        stack.setCustomSpacing(2, after: balance)
        stack.addArrangedSubview(balanceHelp)

        // Presets.
        stack.setCustomSpacing(16, after: balanceHelp)
        stack.addArrangedSubview(sectionLabel("Presets"))
        let popup = AnnotatePopUp(items: []) { [weak self] index in
            self?.applyPreset(at: index)
        }
        popup.widthAnchor.constraint(equalToConstant: inner).isActive = true
        presetPopup = popup
        stack.addArrangedSubview(popup)
        let save = AnnotateButton(title: "Save Preset…") { [weak self] in self?.savePreset() }
        save.controlSize = .small
        let delete = AnnotateButton(title: "Delete") { [weak self] in self?.deletePreset() }
        delete.controlSize = .small
        stack.addArrangedSubview(AnnotateUI.hStack([save, delete]))
        let autoApply = NSButton(checkboxWithTitle: "Apply to every image opened in Annotate", target: self, action: #selector(toggleAutoApply(_:)))
        autoApply.controlSize = .small
        stack.addArrangedSubview(autoApply)
        syncers.append { [weak self] in
            guard let self else { return }
            let presets = AnnotateBackgroundPresets.all
            let matching = self.matchingPreset()
            var titles = [matching == nil ? "Custom" : "Choose a Preset"]
            titles.append(contentsOf: presets.map(\.name))
            if popup.itemTitles != titles {
                popup.removeAllItems()
                popup.addItems(withTitles: titles)
            }
            if let matching, let index = presets.firstIndex(where: { $0.name == matching.name }) {
                popup.selectItem(at: index + 1)
            } else {
                popup.selectItem(at: 0)
            }
            popup.isEnabled = !presets.isEmpty
            delete.isEnabled = matching != nil
            autoApply.isEnabled = matching != nil
            autoApply.state = matching != nil && AnnotateBackgroundPresets.autoApplyName == matching?.name ? .on : .off
            let auto = AnnotateBackgroundPresets.autoApplyName
            autoApply.toolTip = auto.map { "Currently applied to new images: \($0)" } ?? "Choose or save a preset first"
        }
    }

    private func sectionLabel(_ text: String) -> NSTextField {
        AnnotateUI.label(text, size: 11, color: .secondaryLabelColor, weight: .medium)
    }

    private func sliderRow(_ title: String, range: ClosedRange<Double>, width: CGFloat, format: @escaping (Double) -> String,
                           get: @escaping (AnnotateBackground) -> Double, set: @escaping (inout AnnotateBackground, Double) -> Void,
                           name: String, key: String) -> NSView {
        let label = sectionLabel(title)
        let value = AnnotateUI.valueLabel(width: 44)
        let slider = AnnotateSlider(min: range.lowerBound, max: range.upperBound, value: get(background), width: width) { [weak self] v in
            value.stringValue = format(v)
            let stepped = range.upperBound > 2 ? v.rounded() : (v * 100).rounded() / 100
            self?.change(name, key: key) { set(&$0, stepped) }
        }
        controls.append(slider)
        syncers.append { [weak self] in
            guard let self else { return }
            let v = get(self.background)
            if abs(slider.doubleValue - v) > 0.001 { slider.doubleValue = v }
            value.stringValue = format(v)
        }
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        let top = AnnotateUI.hStack([label, spacer, value])
        top.widthAnchor.constraint(equalToConstant: width).isActive = true
        let column = NSStackView(views: [top, slider])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 2
        return column
    }

    private func gradientGrid() -> NSView {
        let grid = NSGridView()
        grid.rowSpacing = 6
        grid.columnSpacing = 6
        grid.translatesAutoresizingMaskIntoConstraints = false
        var tiles: [(Int, AnnotateFillTile)] = []
        let columns = 5
        var row: [NSView] = []
        for preset in GradientPresets.all {
            let tile = AnnotateFillTile(kind: .gradient(preset.id), help: preset.name)
            tile.onClick = { [weak self] in
                self?.change("Change Background") { $0.style.fill = .gradient(preset.id) }
            }
            tiles.append((preset.id, tile))
            row.append(tile)
            if row.count == columns {
                grid.addRow(with: row)
                row = []
            }
        }
        if !row.isEmpty { grid.addRow(with: row) }
        syncers.append { [weak self] in
            guard let self else { return }
            let fill = self.editor.document.background?.style.fill
            for (id, tile) in tiles { tile.isSelected = fill == .gradient(id) }
        }
        return grid
    }

    private func otherFills() -> NSView {
        let none = AnnotateFillTile(kind: .none, help: "No fill (transparent)")
        none.onClick = { [weak self] in self?.change("Change Background") { $0.style.fill = .none } }
        let wallpaper = AnnotateFillTile(kind: .wallpaper, help: "Desktop picture")
        wallpaper.onClick = { [weak self] in self?.change("Change Background") { $0.style.fill = .wallpaper } }
        let image = AnnotateFillTile(kind: .image, help: "Choose an image…")
        image.onClick = { [weak self] in self?.chooseImage() }
        let well = NSColorWell(style: .minimal)
        well.translatesAutoresizingMaskIntoConstraints = false
        well.toolTip = "Solid color"
        well.target = self
        well.action = #selector(colorWellChanged(_:))
        NSLayoutConstraint.activate([
            well.widthAnchor.constraint(equalToConstant: 40),
            well.heightAnchor.constraint(equalToConstant: 28),
        ])
        syncers.append { [weak self] in
            guard let self else { return }
            let fill = self.editor.document.background?.style.fill
            none.isSelected = fill == BackgroundFill.none
            wallpaper.isSelected = fill == .wallpaper
            wallpaper.wallpaper = self.editor.wallpaper
            if case .image(let path)? = fill {
                image.isSelected = true
                image.toolTip = (path as NSString).lastPathComponent
            } else {
                image.isSelected = false
                image.toolTip = "Choose an image…"
            }
            if case .solid(let color)? = fill {
                if RGBA(well.color) != color { well.color = color.nsColor }
            }
        }
        return AnnotateUI.hStack([none, wallpaper, image, well], spacing: 6)
    }

    // MARK: Actions

    @objc private func toggleBackground(_ sender: NSSwitch) {
        if sender.state == .on {
            editor.setBackground(AnnotateBackgroundPresets.last, name: "Add Background")
        } else {
            editor.setBackground(nil, name: "Remove Background")
        }
    }

    @objc private func toggleAutoBalance(_ sender: NSButton) {
        let on = sender.state == .on
        change(on ? "Auto-balance" : "Turn Off Auto-balance") { $0.autoBalance = on }
    }

    @objc private func colorWellChanged(_ sender: NSColorWell) {
        let color = RGBA(sender.color)
        change("Change Background", key: "bg.color") { $0.style.fill = .solid(color) }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a background image"
        let apply: (URL) -> Void = { [weak self] url in
            self?.change("Change Background") { $0.style.fill = .image(url.path) }
        }
        if let window {
            panel.beginSheetModal(for: window) { response in
                if response == .OK, let url = panel.url { apply(url) }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            apply(url)
        }
    }

    // MARK: Presets

    private func matchingPreset() -> AnnotateBackgroundPreset? {
        guard let current = editor.document.background else { return nil }
        return AnnotateBackgroundPresets.all.first { $0.background == current }
    }

    private func applyPreset(at index: Int) {
        let presets = AnnotateBackgroundPresets.all
        guard index >= 1, index - 1 < presets.count else {
            update()
            return
        }
        let preset = presets[index - 1]
        editor.setBackground(preset.background, name: "Apply Preset")
        if preset.background.style.fill == .wallpaper { editor.requestWallpaper() }
    }

    private func savePreset() {
        let alert = NSAlert()
        alert.messageText = "Save Background Preset"
        alert.informativeText = "Saved presets can be applied to any screenshot, or to every image opened in Annotate."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: "Preset \(AnnotateBackgroundPresets.all.count + 1)")
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            var current = self.background
            if self.editor.document.background == nil {
                self.editor.setBackground(current, name: "Add Background")
                current = self.background
            }
            AnnotateBackgroundPresets.save(AnnotateBackgroundPreset(name: name, background: current))
            self.update()
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }

    private func deletePreset() {
        guard let preset = matchingPreset() else { return }
        AnnotateBackgroundPresets.remove(named: preset.name)
        update()
    }

    @objc private func toggleAutoApply(_ sender: NSButton) {
        guard let preset = matchingPreset() else {
            sender.state = .off
            return
        }
        AnnotateBackgroundPresets.autoApplyName = sender.state == .on ? preset.name : nil
        update()
    }
}

// MARK: - Fill tiles

/// One fill choice: a gradient preset, none (checkerboard), the desktop picture, or an image file.
final class AnnotateFillTile: NSView {
    enum Kind {
        case gradient(Int), none, wallpaper, image
    }

    let kind: Kind
    var onClick: (() -> Void)?
    var isSelected = false {
        didSet { if isSelected != oldValue { needsDisplay = true } }
    }

    var wallpaper: CGImage? {
        didSet { if wallpaper !== oldValue { needsDisplay = true } }
    }

    init(kind: Kind, help: String) {
        self.kind = kind
        super.init(frame: NSRect(x: 0, y: 0, width: 40, height: 28))
        toolTip = help
        setAccessibilityRole(.button)
        setAccessibilityLabel(help)
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 40),
            heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let tile = bounds.insetBy(dx: 2.5, dy: 2.5)
        let path = CGPath(roundedRect: tile, cornerWidth: 5, cornerHeight: 5, transform: nil)
        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        switch kind {
        case .gradient(let id):
            BackgroundRenderer.drawGradient(GradientPresets.preset(id), in: tile, context: ctx)
        case .none:
            let cell: CGFloat = 5
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(tile)
            ctx.setFillColor(CGColor(gray: 0.8, alpha: 1))
            var y = tile.minY
            var row = 0
            while y < tile.maxY {
                var x = tile.minX + (row % 2 == 0 ? 0 : cell)
                while x < tile.maxX {
                    ctx.fill(CGRect(x: x, y: y, width: cell, height: cell))
                    x += cell * 2
                }
                y += cell
                row += 1
            }
        case .wallpaper:
            if let wallpaper {
                BackgroundRenderer.drawAspectFill(wallpaper, in: tile, context: ctx)
            } else {
                ctx.setFillColor(NSColor.quaternaryLabelColor.cgColor)
                ctx.fill(tile)
                drawSymbol(["menubar.dock.rectangle", "desktopcomputer"], in: tile)
            }
        case .image:
            ctx.setFillColor(NSColor.quaternaryLabelColor.cgColor)
            ctx.fill(tile)
            drawSymbol(["photo", "photo.fill"], in: tile)
        }
        ctx.restoreGState()
        if isSelected {
            ctx.setStrokeColor(AnnotateSymbols.brand.cgColor)
            ctx.setLineWidth(2)
            ctx.addPath(CGPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), cornerWidth: 6.5, cornerHeight: 6.5, transform: nil))
            ctx.strokePath()
        } else {
            ctx.setStrokeColor(NSColor.labelColor.withAlphaComponent(0.15).cgColor)
            ctx.setLineWidth(1)
            ctx.addPath(CGPath(roundedRect: tile.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 5, cornerHeight: 5, transform: nil))
            ctx.strokePath()
        }
    }

    private func drawSymbol(_ names: [String], in rect: CGRect) {
        guard let image = AnnotateSymbols.image(names, description: "", pointSize: 12) else { return }
        let tinted = NSImage(size: image.size, flipped: false) { r in
            image.draw(in: r)
            NSColor.secondaryLabelColor.set()
            r.fill(using: .sourceAtop)
            return true
        }
        let size = image.size
        tinted.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                    from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Alignment grid

/// A 3×3 grid of dots choosing where the screenshot sits when the background has spare room.
final class AnnotateAlignmentGrid: NSView {
    var selected: CanvasAlignment = .center {
        didSet { if selected != oldValue { needsDisplay = true } }
    }

    var isEnabled = true {
        didSet { needsDisplay = true }
    }

    var onSelect: ((CanvasAlignment) -> Void)?

    private static let order: [CanvasAlignment] = [.topLeft, .top, .topRight, .left, .center, .right, .bottomLeft, .bottom, .bottomRight]

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 66, height: 50))
        translatesAutoresizingMaskIntoConstraints = false
        toolTip = "Where the screenshot sits when the aspect ratio leaves room"
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 66),
            heightAnchor.constraint(equalToConstant: 50),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    private func cell(_ index: Int) -> CGRect {
        let w = bounds.width / 3, h = bounds.height / 3
        return CGRect(x: CGFloat(index % 3) * w, y: CGFloat(index / 3) * h, width: w, height: h)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let frame = bounds.insetBy(dx: 0.5, dy: 0.5)
        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.05).cgColor)
        ctx.addPath(CGPath(roundedRect: frame, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(NSColor.separatorColor.cgColor)
        ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: frame, cornerWidth: 6, cornerHeight: 6, transform: nil))
        ctx.strokePath()
        for (index, alignment) in Self.order.enumerated() {
            let c = cell(index)
            let on = alignment == selected
            let d: CGFloat = on ? 9 : 5
            let dot = CGRect(x: c.midX - d / 2, y: c.midY - d / 2, width: d, height: d)
            let color: NSColor = on ? AnnotateSymbols.brand : NSColor.tertiaryLabelColor
            ctx.setFillColor(color.withAlphaComponent(isEnabled ? 1 : 0.4).cgColor)
            ctx.fillEllipse(in: dot)
        }
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        guard isEnabled else { return }
        let p = convert(event.locationInWindow, from: nil)
        for (index, alignment) in Self.order.enumerated() where cell(index).contains(p) {
            selected = alignment
            onSelect?(alignment)
            return
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
