import AppKit

/// The bar under the tools with the style of the current tool, or of the selection when there is
/// one: color swatches (presets, saved custom colors, pick from screen, the color panel), stroke
/// width and the tool's own options. Changes restyle the selection and become the tool's defaults.
/// With the crop tool it shows the aspect presets, the crop size, Cancel and Apply.
final class AnnotateStyleBar: NSView {
    private let editor: AnnotateEditor
    private weak var canvas: AnnotateCanvasView?
    private let stack = NSStackView()

    /// Updates the controls from the editor (built with the controls).
    private var syncers: [() -> Void] = []
    private var contextKey = ""

    static let presetColors: [(name: String, hex: String)] = [
        ("Red", "#FF3B30"), ("Orange", "#FF9500"), ("Yellow", "#FFCC00"), ("Green", "#34C759"), ("Blue", "#007AFF"),
        ("Purple", "#7C3AED"), ("Pink", "#FF2D55"), ("White", "#FFFFFF"), ("Black", "#000000"),
    ]

    static let fontSizes: [CGFloat] = [12, 14, 16, 18, 20, 24, 28, 32, 40, 48, 56, 64, 80, 96, 128]

    init(editor: AnnotateEditor, canvas: AnnotateCanvasView) {
        self.editor = editor
        self.canvas = canvas
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setHuggingPriority(.defaultLow, for: .horizontal)
        // In a narrow window the bar clips its last controls instead of holding the window wide.
        stack.setClippingResistancePriority(.defaultLow, for: .horizontal)
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // MARK: State

    /// The kinds being styled: the selection's, or what the current tool draws.
    private var styledKinds: [AnnotateObject.Kind] {
        let selected = editor.selectedObjects
        if !selected.isEmpty {
            var kinds: [AnnotateObject.Kind] = []
            for object in selected where !kinds.contains(object.kind) { kinds.append(object.kind) }
            return kinds
        }
        return editor.tool.objectKind.map { [$0] } ?? []
    }

    /// Rebuilds the controls when the tool or the kind of selection changed, otherwise refreshes their values.
    func update() {
        let kinds = styledKinds
        let key = "\(editor.tool.rawValue)|\(kinds.map(\.rawValue).joined(separator: ","))|\(editor.selection.isEmpty)|\(Prefs.annotateCustomColors.joined())"
        if key != contextKey {
            contextKey = key
            rebuild(kinds: kinds)
        }
        syncers.forEach { $0() }
    }

    private func rebuild(kinds: [AnnotateObject.Kind]) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        syncers = []
        if editor.tool == .crop {
            buildCrop()
            return
        }
        guard !kinds.isEmpty else {
            let hint = AnnotateUI.label("Click an annotation to edit it · Drag to select several · Shift-click adds to the selection")
            stack.addArrangedSubview(hint)
            return
        }
        var sections: [[NSView]] = []
        if kinds.contains(where: { $0.usesColor }) { sections.append(colorSection(kinds)) }
        if kinds.contains(where: { $0.usesLineWidth }) { sections.append(widthSection(kinds)) }
        if kinds.count == 1, let options = optionSection(kinds[0]) { sections.append(options) }
        if !editor.selection.isEmpty { sections.append(arrangeSection()) }
        for (index, section) in sections.enumerated() {
            if index > 0 { stack.addArrangedSubview(AnnotateUI.separator()) }
            let group = AnnotateUI.hStack(section, spacing: 6)
            stack.addArrangedSubview(group)
        }
    }

    /// Puts keyboard focus back where typing or tool shortcuts expect it.
    private func restoreFocus() {
        guard let canvas, let window = canvas.window else { return }
        if let textEditor = canvas.textEditor {
            window.makeFirstResponder(textEditor)
        } else {
            window.makeFirstResponder(canvas)
        }
    }

    /// The first selected value, or the tool default.
    private func current<T>(_ fromObject: (AnnotateObject) -> T?, _ fromSettings: (AnnotateToolSettings) -> T) -> T {
        for object in editor.selectedObjects {
            if let value = fromObject(object) { return value }
        }
        return fromSettings(editor.settings)
    }

    /// Restyles the selection (one undo step per gesture) and remembers the style for new objects.
    private func apply(_ name: String, key: String, settings: (inout AnnotateToolSettings) -> Void,
                       object: @escaping (inout AnnotateObject) -> Void) {
        editor.updateSettings(settings)
        guard !editor.selection.isEmpty else { return }
        if let canvas, canvas.editingTextID != nil {
            // Part of the typing session: no separate undo step.
            let ids = Set(editor.selection)
            editor.updateLive { doc in
                for i in doc.objects.indices where ids.contains(doc.objects[i].id) {
                    object(&doc.objects[i])
                    doc.objects[i].normalize()
                }
            }
        } else {
            editor.updateSelected(name, coalesceKey: key, object)
        }
    }

    // MARK: Color

    private var currentColor: RGBA {
        let highlighterOnly = styledKinds == [.highlighter]
        return current({ $0.kind.usesColor ? $0.color : nil }, { highlighterOnly ? $0.highlighterColor : $0.color })
    }

    func applyColor(_ color: RGBA, key: String = "color") {
        let kinds = styledKinds
        apply("Change Color", key: key, settings: { settings in
            if kinds.contains(.highlighter) { settings.highlighterColor = color }
            if kinds.contains(where: { $0 != .highlighter && $0.usesColor }) || kinds.isEmpty { settings.color = color }
        }, object: { object in
            if object.kind.usesColor { object.color = color }
        })
    }

    private func colorSection(_ kinds: [AnnotateObject.Kind]) -> [NSView] {
        var views: [NSView] = []
        var swatches: [(hex: String, swatch: AnnotateColorSwatch)] = []
        for preset in Self.presetColors {
            let color = RGBA(hex: preset.hex)
            let swatch = AnnotateColorSwatch(color: color.nsColor, help: preset.name)
            swatch.onClick = { [weak self] in
                self?.applyColor(color)
                self?.restoreFocus()
            }
            swatches.append((color.hex, swatch))
            views.append(swatch)
        }
        let custom = Prefs.annotateCustomColors
        if !custom.isEmpty {
            views.append(AnnotateUI.separator(height: 14))
            for hex in custom {
                let color = RGBA(hex: hex)
                let swatch = AnnotateColorSwatch(color: color.nsColor, help: "Custom color \(color.hex) — right-click to remove")
                swatch.onClick = { [weak self] in
                    self?.applyColor(color)
                    self?.restoreFocus()
                }
                swatch.contextMenu = { [weak self] in
                    let menu = NSMenu()
                    menu.addItem(ClosureMenuItem(title: "Remove Color") { self?.removeCustomColor(hex) })
                    return menu
                }
                swatches.append((color.hex, swatch))
                views.append(swatch)
            }
        }
        let add = AnnotateBarButton(symbols: ["plus"], help: "Save the current color", size: NSSize(width: 22, height: 22), pointSize: 11) { [weak self] in
            self?.addCustomColor()
        }
        let picker = AnnotateBarButton(symbols: ["eyedropper", "eyedropper.halffull"], help: "Pick a color from the screen",
                                       size: NSSize(width: 24, height: 22), pointSize: 12) { [weak self] in
            self?.sampleColor()
        }
        let more = AnnotateColorSwatch(color: currentColor.nsColor, help: "More colors…")
        more.isRainbow = true
        more.onClick = { [weak self] in self?.showColorPanel() }
        views.append(contentsOf: [add, picker, more])

        syncers.append { [weak self] in
            guard let self else { return }
            let hex = self.currentColor.hex
            var matched = false
            for entry in swatches {
                let on = !matched && entry.hex == hex
                entry.swatch.isSelected = on
                if on { matched = true }
            }
            more.color = self.currentColor.nsColor
            more.isSelected = !matched
        }
        return views
    }

    private func addCustomColor() {
        let hex = currentColor.hex
        var colors = Prefs.annotateCustomColors
        let presets = Set(Self.presetColors.map { RGBA(hex: $0.hex).hex })
        guard !presets.contains(hex), !colors.contains(hex) else {
            restoreFocus()
            return
        }
        colors.append(hex)
        if colors.count > 8 { colors.removeFirst(colors.count - 8) }
        Prefs.annotateCustomColors = colors
        update()
        restoreFocus()
    }

    private func removeCustomColor(_ hex: String) {
        Prefs.annotateCustomColors = Prefs.annotateCustomColors.filter { $0 != hex }
        update()
    }

    private func sampleColor() {
        NSColorSampler().show { [weak self] color in
            guard let self, let color else { return }
            self.applyColor(RGBA(color))
            self.restoreFocus()
        }
    }

    private func showColorPanel() {
        let panel = NSColorPanel.shared
        panel.showsAlpha = true
        panel.setTarget(nil)
        panel.color = currentColor.nsColor
        Self.colorPanelOwner = self
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        panel.orderFront(nil)
    }

    @objc private func colorPanelChanged(_ sender: NSColorPanel) {
        applyColor(RGBA(sender.color), key: "colorPanel")
    }

    /// Stops the shared color panel from sending colors here (the window is closing).
    func detachColorPanel() {
        guard Self.colorPanelOwner === self else { return }
        Self.colorPanelOwner = nil
        NSColorPanel.shared.setTarget(nil)
        NSColorPanel.shared.setAction(nil)
    }

    /// The style bar the shared color panel currently sends its colors to.
    private static weak var colorPanelOwner: AnnotateStyleBar?

    // MARK: Width

    private func widthSection(_ kinds: [AnnotateObject.Kind]) -> [NSView] {
        let highlighterOnly = kinds.allSatisfy { $0 == .highlighter || !$0.usesLineWidth }
        let range: ClosedRange<Double> = highlighterOnly ? 4...80 : 1...40
        let icon = AnnotateUI.icon(["lineweight", "scribble.variable"], help: "Stroke width")
        let value = AnnotateUI.valueLabel(width: 24)
        let initial = currentWidth(highlighterOnly: highlighterOnly)
        let slider = AnnotateSlider(min: range.lowerBound, max: range.upperBound, value: Double(initial), width: 110) { [weak self] v in
            let w = CGFloat(v.rounded())
            value.stringValue = "\(Int(w))"
            self?.apply("Change Width", key: "width", settings: { settings in
                if kinds.contains(.highlighter) { settings.highlighterWidth = w }
                if kinds.contains(where: { $0 != .highlighter && $0.usesLineWidth }) { settings.lineWidth = w }
            }, object: { object in
                if object.kind.usesLineWidth { object.lineWidth = w }
            })
        }
        slider.toolTip = "Stroke width"
        syncers.append { [weak self] in
            guard let self else { return }
            let w = self.currentWidth(highlighterOnly: highlighterOnly)
            if abs(slider.doubleValue - Double(w)) > 0.5 { slider.doubleValue = Double(w) }
            value.stringValue = "\(Int(w.rounded()))"
        }
        return [icon, slider, value]
    }

    private func currentWidth(highlighterOnly: Bool) -> CGFloat {
        current({ $0.kind.usesLineWidth ? $0.lineWidth : nil }, { highlighterOnly ? $0.highlighterWidth : $0.lineWidth })
    }

    // MARK: Tool options

    private func optionSection(_ kind: AnnotateObject.Kind) -> [NSView]? {
        switch kind {
        case .arrow:
            let styles = AnnotateArrowStyle.allCases
            let control = AnnotateSegmented(symbols: styles.map(\.symbolNames), tips: styles.map(\.title)) { [weak self] index in
                guard index >= 0, index < styles.count else { return }
                self?.applyArrowStyle(styles[index])
                self?.restoreFocus()
            }
            syncers.append { [weak self] in
                guard let self else { return }
                let style = self.current({ $0.kind == .arrow ? AnnotateArrowStyle.of($0) : nil }, { $0.arrowStyle })
                control.selectedSegment = styles.firstIndex(of: style) ?? 0
            }
            return [AnnotateUI.label("Style"), control]

        case .rectangle, .filledRectangle:
            return sliderOption(icon: ["square.dashed", "app"], help: "Corner radius", range: 0...40, width: 90,
                                get: { $0.cornerRadius }, settingsGet: { $0.cornerRadius }, name: "Change Corner Radius", key: "radius",
                                set: { settings, v in settings.cornerRadius = v }, setObject: { object, v in object.cornerRadius = v })

        case .text:
            let styles = AnnotateObject.TextStyle.allCases
            let stylePopup = AnnotatePopUp(items: styles.map(\.title)) { [weak self] index in
                guard index >= 0, index < styles.count else { return }
                let style = styles[index]
                self?.apply("Change Text Style", key: "textStyle", settings: { $0.textStyle = style }, object: { object in
                    if object.kind == .text { object.textStyle = style }
                })
                self?.restoreFocus()
            }
            stylePopup.toolTip = "Text style"
            let sizePopup = AnnotatePopUp(items: [])
            sizePopup.toolTip = "Font size"
            sizePopup.onSelect = { [weak self] _ in
                guard let title = sizePopup.titleOfSelectedItem, let size = Double(title) else { return }
                let s = CGFloat(size)
                self?.apply("Change Font Size", key: "fontSize", settings: { $0.fontSize = s }, object: { object in
                    if object.kind == .text { object.fontSize = s }
                })
                self?.restoreFocus()
            }
            syncers.append { [weak self] in
                guard let self else { return }
                let style = self.current({ $0.kind == .text ? $0.textStyle : nil }, { $0.textStyle })
                stylePopup.selectItem(at: styles.firstIndex(of: style) ?? 0)
                let size = self.current({ $0.kind == .text ? $0.fontSize : nil }, { $0.fontSize }).rounded()
                let sizes = Array(Set(Self.fontSizes + [size])).sorted()
                let titles = sizes.map { "\(Int($0))" }
                if sizePopup.itemTitles != titles {
                    sizePopup.removeAllItems()
                    sizePopup.addItems(withTitles: titles)
                }
                sizePopup.selectItem(withTitle: "\(Int(size))")
            }
            return [AnnotateUI.icon(["textformat"], help: "Text style"), stylePopup, AnnotateUI.icon(["textformat.size"], help: "Font size"), sizePopup]

        case .counter:
            var views = sliderOption(icon: ["circle.circle", "smallcircle.filled.circle"], help: "Counter size", range: 14...120, width: 90,
                                     get: { $0.fontSize }, settingsGet: { $0.counterSize }, name: "Change Counter Size", key: "counterSize",
                                     set: { settings, v in settings.counterSize = v }, setObject: { object, v in object.fontSize = v })
            let next = AnnotateUI.label("")
            syncers.append { [weak self] in
                guard let self else { return }
                let count = self.editor.document.objects.filter { $0.kind == .counter }.count
                next.stringValue = self.editor.selection.isEmpty ? "Next: \(count + 1)" : ""
            }
            views.append(next)
            return views

        case .blur:
            return sliderOption(icon: ["drop.halffull", "drop"], help: "Blur strength", range: 2...60, width: 110,
                                get: { $0.amount }, settingsGet: { $0.blurAmount }, name: "Change Blur", key: "blur",
                                set: { settings, v in settings.blurAmount = v }, setObject: { object, v in object.amount = v })

        case .pixelate:
            return sliderOption(icon: ["square.grid.3x3", "checkerboard.rectangle"], help: "Block size", range: 4...60, width: 110,
                                get: { $0.amount }, settingsGet: { $0.pixelSize }, name: "Change Pixel Size", key: "pixel",
                                set: { settings, v in settings.pixelSize = v }, setObject: { object, v in object.amount = v })

        case .spotlight:
            let shapes = AnnotateObject.SpotlightShape.allCases
            let shape = AnnotateSegmented(symbols: [["rectangle"], ["circle"]], tips: ["Rectangle", "Ellipse"]) { [weak self] index in
                guard index >= 0, index < shapes.count else { return }
                let value = shapes[index]
                self?.apply("Change Spotlight Shape", key: "spotShape", settings: { $0.spotlightShape = value }, object: { object in
                    if object.kind == .spotlight { object.spotlightShape = value }
                })
                self?.restoreFocus()
            }
            syncers.append { [weak self] in
                guard let self else { return }
                let value = self.current({ $0.kind == .spotlight ? $0.spotlightShape : nil }, { $0.spotlightShape })
                shape.selectedSegment = shapes.firstIndex(of: value) ?? 0
            }
            let value = AnnotateUI.valueLabel(width: 34)
            let slider = AnnotateSlider(min: 0.1, max: 0.95, value: Double(currentDim()), width: 100) { [weak self] v in
                let amount = CGFloat(v)
                value.stringValue = "\(Int((amount * 100).rounded()))%"
                guard let self else { return }
                self.editor.updateSettings { $0.spotlightDim = amount }
                // Every spotlight shares one dimming.
                if self.editor.document.objects.contains(where: { $0.kind == .spotlight }) {
                    self.editor.updateAll(of: .spotlight, name: "Change Dimming", coalesceKey: "dim") { $0.amount = amount }
                }
            }
            slider.toolTip = "Dimming"
            syncers.append { [weak self] in
                guard let self else { return }
                let d = self.currentDim()
                if abs(slider.doubleValue - Double(d)) > 0.005 { slider.doubleValue = Double(d) }
                value.stringValue = "\(Int((d * 100).rounded()))%"
            }
            return [shape, AnnotateUI.icon(["circle.lefthalf.filled"], help: "Dimming"), slider, value]

        default:
            return nil
        }
    }

    private func currentDim() -> CGFloat {
        current({ $0.kind == .spotlight ? $0.amount : nil }, { $0.spotlightDim })
    }

    private func applyArrowStyle(_ style: AnnotateArrowStyle) {
        apply("Change Arrow Style", key: "arrowStyle", settings: { $0.arrowStyle = style }, object: { object in
            guard object.kind == .arrow, object.points.count >= 2 else { return }
            object.arrowHead = style.head
            if style == .curved {
                if object.control == nil {
                    object.control = AnnotateGeometry.defaultControl(start: object.points[0], end: object.points[1])
                }
            } else {
                object.control = nil
            }
        })
    }

    private func sliderOption(icon: [String], help: String, range: ClosedRange<Double>, width: CGFloat,
                              get: @escaping (AnnotateObject) -> CGFloat, settingsGet: @escaping (AnnotateToolSettings) -> CGFloat,
                              name: String, key: String,
                              set: @escaping (inout AnnotateToolSettings, CGFloat) -> Void,
                              setObject: @escaping (inout AnnotateObject, CGFloat) -> Void) -> [NSView] {
        let kinds = styledKinds
        let initial = current({ kinds.contains($0.kind) ? get($0) : nil }, settingsGet)
        let label = AnnotateUI.valueLabel(width: 24)
        let slider = AnnotateSlider(min: range.lowerBound, max: range.upperBound, value: Double(initial), width: width) { [weak self] v in
            let rounded = CGFloat(v.rounded())
            label.stringValue = "\(Int(rounded))"
            self?.apply(name, key: key, settings: { set(&$0, rounded) }, object: { object in
                if kinds.contains(object.kind) { setObject(&object, rounded) }
            })
        }
        slider.toolTip = help
        syncers.append { [weak self] in
            guard let self else { return }
            let v = self.current({ kinds.contains($0.kind) ? get($0) : nil }, settingsGet)
            if abs(slider.doubleValue - Double(v)) > 0.5 { slider.doubleValue = Double(v) }
            label.stringValue = "\(Int(v.rounded()))"
        }
        return [AnnotateUI.icon(icon, help: help), slider, label]
    }

    // MARK: Selection

    private func arrangeSection() -> [NSView] {
        let front = AnnotateBarButton(symbols: ["square.3.layers.3d.top.filled", "square.stack.3d.up.fill"], help: "Bring to Front",
                                      size: NSSize(width: 26, height: 24), pointSize: 13) { [weak self] in
            self?.editor.bringSelectionToFront()
            self?.restoreFocus()
        }
        let back = AnnotateBarButton(symbols: ["square.3.layers.3d.bottom.filled", "square.stack.3d.down.right.fill"], help: "Send to Back",
                                     size: NSSize(width: 26, height: 24), pointSize: 13) { [weak self] in
            self?.editor.sendSelectionToBack()
            self?.restoreFocus()
        }
        let duplicate = AnnotateBarButton(symbols: ["plus.square.on.square"], help: "Duplicate (⌘D)",
                                          size: NSSize(width: 26, height: 24), pointSize: 13) { [weak self] in
            self?.canvas?.duplicateSelection()
            self?.restoreFocus()
        }
        let delete = AnnotateBarButton(symbols: ["trash"], help: "Delete (⌫)", size: NSSize(width: 26, height: 24), pointSize: 13) { [weak self] in
            self?.canvas?.finishEditing()
            self?.editor.deleteSelection()
            self?.restoreFocus()
        }
        return [front, back, duplicate, delete]
    }

    // MARK: Crop

    private func buildCrop() {
        let aspects = AnnotateCropAspect.allCases
        let popup = AnnotatePopUp(items: aspects.map(\.title), selected: aspects.firstIndex(of: editor.settings.cropAspect) ?? 0) { [weak self] index in
            guard index >= 0, index < aspects.count else { return }
            self?.canvas?.setCropAspect(aspects[index])
            self?.restoreFocus()
        }
        popup.toolTip = "Aspect ratio"
        let size = AnnotateUI.label("", color: .secondaryLabelColor)
        size.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        let reset = AnnotateButton(title: "Reset") { [weak self] in
            self?.canvas?.resetCrop()
            self?.restoreFocus()
        }
        reset.controlSize = .small
        reset.toolTip = "Crop to the whole screenshot"
        let hint = AnnotateUI.label("Drag past the edges to extend the canvas", color: .tertiaryLabelColor)
        let cancel = AnnotateButton(title: "Cancel") { [weak self] in self?.canvas?.cancelCrop() }
        cancel.controlSize = .small
        cancel.toolTip = "Cancel (Esc)"
        let apply = AnnotateButton(title: "Apply") { [weak self] in self?.canvas?.applyCrop() }
        apply.controlSize = .small
        apply.bezelColor = AnnotateSymbols.brand
        apply.toolTip = "Apply (Return)"
        for view in [AnnotateUI.label("Aspect"), popup, size, reset, AnnotateUI.separator(), hint, cancel, apply] as [NSView] {
            stack.addArrangedSubview(view)
        }
        syncers.append { [weak self] in
            guard let self else { return }
            popup.selectItem(at: aspects.firstIndex(of: self.editor.settings.cropAspect) ?? 0)
            if let crop = self.canvas?.cropRect {
                let s = self.editor.document.scale
                size.stringValue = "\(Int((crop.width * s).rounded())) × \(Int((crop.height * s).rounded())) px"
            } else {
                size.stringValue = ""
            }
        }
    }
}
