import SwiftUI

/// The Studio inspector: layout, smart zoom, cursor, trim and export.
struct StudioInspectorView: View {
    @ObservedObject var model: StudioEditorModel

    var body: some View {
        Form {
            layoutSection
            zoomSection
            cursorSection
            trimSection
            exportSection
            Section {
                Button("Reset Style to Defaults") { model.resetStyle() }
                    .disabled(model.isExporting)
            }
        }
        .formStyle(.grouped)
        .disabled(!model.isReady)
    }

    // MARK: Layout

    private var layoutSection: some View {
        Section("Layout") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Aspect ratio")
                StudioAspectPicker(
                    selection: $model.settings.background.aspect,
                    sourceAspect: model.sourceSize.height > 0 ? model.sourceSize.width / model.sourceSize.height : 16 / 9
                )
            }
            Picker("Size", selection: $model.settings.resolution) {
                ForEach(StudioResolution.allCases) { resolution in
                    let size = model.outputSize(resolution: resolution)
                    Text("\(resolution.title) · \(Int(size.width)) × \(Int(size.height))").tag(resolution)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Background")
                StudioBackgroundPicker(model: model)
            }
            if case .solid = model.settings.background.fill {
                ColorPicker("Color", selection: solidColor, supportsOpacity: false)
            }
            if case .image(let path) = model.settings.background.fill {
                LabeledContent("Image") {
                    HStack {
                        Text((path as NSString).lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…") { model.chooseImageFill(forceNew: true) }
                    }
                }
            }
            StudioSliderRow(title: "Padding", value: $model.settings.background.padding, range: StudioSettings.paddingRange, step: 1) {
                "\(Int($0))"
            }
            StudioSliderRow(title: "Corners", value: $model.settings.background.cornerRadius, range: StudioSettings.cornerRadiusRange, step: 1) {
                "\(Int($0))"
            }
            StudioSliderRow(title: "Shadow", value: $model.settings.background.shadow, range: 0...1, step: 0.01) {
                "\(Int(($0 * 100).rounded()))%"
            }
        }
        .disabled(model.isExporting)
    }

    private var solidColor: Binding<Color> {
        Binding(
            get: { Color(nsColor: model.settings.solidColor.nsColor) },
            set: { color in
                let rgba = RGBA(NSColor(color))
                var settings = model.settings
                settings.solidColor = rgba
                settings.background.fill = .solid(rgba)
                model.settings = settings
            }
        )
    }

    // MARK: Smart zoom

    private var zoomSection: some View {
        Section {
            Toggle("Auto zoom on clicks", isOn: Binding(get: { model.settings.autoZoom }, set: { model.setAutoZoom($0) }))
                .disabled(!model.hasClicks)
            if !model.hasClicks {
                Text("This recording has no clicks. Add zooms by hand at the playhead.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            let segments = model.visibleSegments
            ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                StudioSegmentRow(model: model, segment: segment, number: index + 1)
            }
            HStack {
                Button("Add Zoom at Playhead") { model.addZoomAtPlayhead() }
                Spacer()
                if model.hasClicks {
                    Button("Reset Auto Zooms") { model.regenerateAutoZooms() }
                        .help("Make the auto zooms again from the clicks (your own zooms stay)")
                }
            }
        } header: {
            Text("Smart Zoom")
        } footer: {
            Text("Zooms follow the pointer and never show anything outside the recording.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(model.isExporting)
    }

    // MARK: Cursor

    @ViewBuilder private var cursorSection: some View {
        if model.hasCursorData || model.hasClicks {
            Section(model.hasCursorData ? "Cursor" : "Clicks") {
                if model.hasCursorData {
                    if model.cursorIsInVideo {
                        Label {
                            Text("This recording already shows the pointer, so Studio doesn't draw a second one. Zooms and click effects still work.")
                        } icon: {
                            Image(systemName: "info.circle")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    } else {
                        Toggle("Show cursor", isOn: $model.settings.showCursor)
                        Group {
                            Picker("Style", selection: $model.settings.cursorStyle) {
                                ForEach(StudioCursorStyle.allCases) { style in
                                    Text(style.title).tag(style)
                                }
                            }
                            .pickerStyle(.segmented)
                            StudioSliderRow(title: "Size", value: $model.settings.cursorSize, range: StudioSettings.cursorSizeRange, step: 0.1) {
                                String(format: "%.1f×", $0)
                            }
                            StudioSliderRow(title: "Smoothing", value: $model.settings.cursorSmoothing, range: 0...1, step: 0.05) {
                                "\(Int(($0 * 100).rounded()))%"
                            }
                            Toggle("Hide when idle", isOn: $model.settings.hideIdleCursor)
                            Toggle("Motion blur", isOn: $model.settings.motionBlur)
                        }
                        .disabled(!model.settings.showCursor)
                    }
                }
                if model.hasClicks {
                    Toggle("Click effect", isOn: $model.settings.clickEffect)
                    ColorPicker("Click color", selection: clickColor, supportsOpacity: false)
                        .disabled(!model.settings.clickEffect)
                }
            }
            .disabled(model.isExporting)
        }
    }

    private var clickColor: Binding<Color> {
        Binding(
            get: { Color(nsColor: model.settings.clickColor.nsColor) },
            set: { model.settings.clickColor = RGBA(NSColor($0)) }
        )
    }

    // MARK: Trim

    private var trimSection: some View {
        Section("Trim") {
            StudioRangeSlider(
                lower: Binding(get: { model.trimStart }, set: { model.setTrim(start: $0) }),
                upper: Binding(get: { model.trimEnd }, set: { model.setTrim(end: $0) }),
                bounds: 0...max(model.duration, 0.01)
            )
            trimRow("Start", value: model.trimStart, set: { model.setTrim(start: $0) }, help: "Start at the playhead (I)")
            trimRow("End", value: model.trimEnd, set: { model.setTrim(end: $0) }, help: "End at the playhead (O)")
            LabeledContent("Length") {
                Text(StudioTimeFormat.string(model.trimEnd - model.trimStart)).monospacedDigit()
            }
            if model.isTrimmed {
                Button("Reset Trim") { model.resetTrim() }
            }
        }
        .disabled(model.isExporting)
    }

    private func trimRow(_ title: String, value: Double, set: @escaping (Double) -> Void, help: String) -> some View {
        HStack(spacing: 8) {
            Stepper(value: Binding(get: { value }, set: set), in: 0...max(model.duration, 0.01), step: 0.1) {
                HStack {
                    Text(title)
                    Spacer()
                    Text(StudioTimeFormat.string(value)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Button {
                set(model.playback.currentTime)
            } label: {
                Image(systemName: "arrow.down.to.line.compact")
            }
            .buttonStyle(.borderless)
            .help(help)
        }
    }

    // MARK: Export

    private var exportSection: some View {
        Section("Export") {
            Group {
                Picker("Format", selection: $model.settings.codec) {
                    ForEach(StudioCodec.allCases) { codec in
                        Text(codec.title).tag(codec)
                    }
                }
                .pickerStyle(.segmented)
                Picker("Frame rate", selection: $model.settings.frameRate) {
                    ForEach(StudioFrameRate.allCases) { rate in
                        Text(rate.title).tag(rate)
                    }
                }
                .pickerStyle(.segmented)
            }
            .disabled(model.isExporting)
            let size = model.outputSize()
            LabeledContent("Output") {
                Text("\(Int(size.width)) × \(Int(size.height)) · \(StudioTimeFormat.string(model.trimEnd - model.trimStart))")
                    .monospacedDigit()
            }
            if model.isLimitedByCodec {
                Text("H.264 is limited to 4096 pixels, so this export is scaled down. HEVC keeps the full size.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if case .exporting(let progress, let toFile) = model.exportState {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: progress) {
                        Text(toFile ? "Exporting…" : "Exporting to your captures…")
                    } currentValueLabel: {
                        Text("\(Int((progress * 100).rounded()))%").monospacedDigit()
                    }
                    HStack {
                        Spacer()
                        Button("Cancel") { model.cancelExport() }
                    }
                }
            } else {
                HStack {
                    Button("Export…") { model.exportAs() }
                        .help("Save the video as a file")
                    Spacer()
                    Button("Export") { model.export() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut("e", modifiers: .command)
                        .help("Add the video to your captures (⌘E)")
                }
            }
        }
    }
}

/// One zoom in the inspector list. Selecting it shows its scale and times.
struct StudioSegmentRow: View {
    @ObservedObject var model: StudioEditorModel
    let segment: StudioZoomSegment
    let number: Int

    private var isSelected: Bool { model.selectedSegmentID == segment.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Toggle("Enabled", isOn: Binding(get: { segment.isEnabled }, set: { model.setSegmentEnabled(segment.id, $0) }))
                    .labelsHidden()
                    .toggleStyle(.checkbox)
                    .help(segment.isEnabled ? "Turn this zoom off" : "Turn this zoom on")
                VStack(alignment: .leading, spacing: 1) {
                    Text(segment.isAuto ? "Zoom \(number)" : "Zoom \(number) · added")
                    Text("\(StudioTimeFormat.string(segment.start)) – \(StudioTimeFormat.string(segment.end))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(String(format: "%.1f×", segment.scale))
                    .monospacedDigit()
                    .foregroundStyle(segment.isEnabled ? StudioPalette.violet : Color.secondary)
                Button {
                    model.removeSegment(segment.id)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .help("Delete this zoom")
            }
            .contentShape(Rectangle())
            .onTapGesture { toggleSelection() }

            if isSelected {
                StudioSliderRow(
                    title: "Scale",
                    value: Binding(get: { segment.scale }, set: { model.setSegmentScale(segment.id, $0) }),
                    range: StudioZoomSegment.scaleRange, step: 0.1
                ) { String(format: "%.1f×", $0) }
                Stepper(value: Binding(get: { segment.start }, set: { model.setSegmentStart(segment.id, $0) }), in: 0...max(model.duration, 0.01), step: 0.1) {
                    HStack {
                        Text("Start")
                        Spacer()
                        Text(StudioTimeFormat.string(segment.start)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
                Stepper(value: Binding(get: { segment.end }, set: { model.setSegmentEnd(segment.id, $0) }), in: 0...max(model.duration, 0.01), step: 0.1) {
                    HStack {
                        Text("End")
                        Spacer()
                        Text(StudioTimeFormat.string(segment.end)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func toggleSelection() {
        if isSelected {
            model.selectedSegmentID = nil
        } else {
            model.selectedSegmentID = segment.id
            model.pause()
            model.seek(to: min(segment.start + StudioZoomPlanner.easeIn, segment.end))
        }
    }
}
