import SwiftUI

/// Colors the Studio UI uses besides the system ones.
enum StudioPalette {
    /// Facet's brand violet (#7C3AED), for zoom segments.
    static let violet = Color(red: 0x7C / 255, green: 0x3A / 255, blue: 0xED / 255)
    /// Trim handles, as in QuickTime.
    static let trim = Color(red: 1, green: 0.78, blue: 0.1)

    /// A SwiftUI gradient that matches `BackgroundRenderer.drawGradient` for a square swatch.
    static func gradient(_ preset: GradientPreset) -> LinearGradient {
        let radians = preset.angle * .pi / 180
        let reach = (abs(cos(radians)) + abs(sin(radians))) / 2
        let dx = cos(radians) * reach
        let dy = sin(radians) * reach
        return LinearGradient(
            colors: preset.colors.map { Color(nsColor: $0.nsColor) },
            startPoint: UnitPoint(x: 0.5 - dx, y: 0.5 - dy),
            endPoint: UnitPoint(x: 0.5 + dx, y: 0.5 + dy)
        )
    }
}

/// A labeled slider with its value on the right. `step` rounds the value without drawing ticks.
struct StudioSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    let format: (Double) -> String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Slider(value: Binding(
                    get: { value },
                    set: { newValue in
                        if let step, step > 0 {
                            value = min(max((newValue / step).rounded() * step, range.lowerBound), range.upperBound)
                        } else {
                            value = newValue
                        }
                    }
                ), in: range)
                Text(format(value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 42, alignment: .trailing)
            }
        }
    }
}

/// Output aspect buttons, each showing its shape.
struct StudioAspectPicker: View {
    @Binding var selection: CanvasAspect
    /// Width / height of the recording, for "Original".
    let sourceAspect: CGFloat

    var body: some View {
        HStack(spacing: 6) {
            ForEach(StudioSettings.aspects) { aspect in
                let selected = aspect == selection
                Button {
                    selection = aspect
                } label: {
                    VStack(spacing: 5) {
                        shape(ratio: aspect.ratio ?? sourceAspect)
                            .frame(width: 26, height: 22)
                        Text(aspect == .auto ? "Original" : aspect.title)
                            .font(.system(size: 10))
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor.opacity(0.16) : Color.clear))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.25), lineWidth: selected ? 1.5 : 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .help(aspect == .auto ? "Same shape as the recording" : "\(aspect.title) canvas")
            }
        }
    }

    private func shape(ratio: CGFloat) -> some View {
        let box = CGSize(width: 24, height: 18)
        let safe = ratio > 0 ? ratio : 1
        let size = safe >= box.width / box.height
            ? CGSize(width: box.width, height: box.width / safe)
            : CGSize(width: box.height * safe, height: box.height)
        return RoundedRectangle(cornerRadius: 2.5)
            .strokeBorder(lineWidth: 1.5)
            .frame(width: size.width, height: size.height)
    }
}

/// Background fills as swatches: none, desktop picture, image, solid color and the gradients.
struct StudioBackgroundPicker: View {
    @ObservedObject var model: StudioEditorModel

    private let columns = [GridItem(.adaptive(minimum: 30, maximum: 36), spacing: 4)]

    var body: some View {
        let fill = model.settings.background.fill
        LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
            swatch(selected: fill == .none, help: "None (black)", action: { model.settings.background.fill = .none }) {
                ZStack {
                    Color.black
                    Image(systemName: "nosign").font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.7))
                }
            }
            swatch(selected: fill == .wallpaper, help: "Desktop picture", action: { model.settings.background.fill = .wallpaper }) {
                if let thumbnail = model.wallpaperThumbnail {
                    Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill)
                } else {
                    ZStack {
                        Color.secondary.opacity(0.15)
                        Image(systemName: "photo").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            swatch(selected: isImage(fill), help: "Image…", action: { model.chooseImageFill() }) {
                ZStack {
                    Color.secondary.opacity(0.15)
                    Image(systemName: "photo.badge.plus").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            swatch(selected: isSolid(fill), help: "Solid color", action: { model.settings.background.fill = .solid(model.settings.solidColor) }) {
                Color(nsColor: model.settings.solidColor.nsColor)
            }
            ForEach(GradientPresets.all) { preset in
                swatch(selected: fill == .gradient(preset.id), help: preset.name, action: { model.settings.background.fill = .gradient(preset.id) }) {
                    StudioPalette.gradient(preset)
                }
            }
        }
    }

    private func isImage(_ fill: BackgroundFill) -> Bool {
        if case .image = fill { return true }
        return false
    }

    private func isSolid(_ fill: BackgroundFill) -> Bool {
        if case .solid = fill { return true }
        return false
    }

    private func swatch<Content: View>(selected: Bool, help: String, action: @escaping () -> Void, @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            content()
                .frame(width: 24, height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
                .padding(3)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

/// A slider with two thumbs for a range.
struct StudioRangeSlider: View {
    @Binding var lower: Double
    @Binding var upper: Double
    let bounds: ClosedRange<Double>

    private static let space = "StudioRangeSlider"
    private let thumb: CGFloat = 16

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - thumb)
            let span = max(bounds.upperBound - bounds.lowerBound, 0.0001)
            let x0 = CGFloat((lower - bounds.lowerBound) / span) * width
            let x1 = CGFloat((upper - bounds.lowerBound) / span) * width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(width: width, height: 4)
                    .offset(x: thumb / 2)
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: max(0, x1 - x0), height: 4)
                    .offset(x: x0 + thumb / 2)
                knob
                    .offset(x: x0)
                    .gesture(drag(width: width, span: span) { lower = $0 })
                knob
                    .offset(x: x1)
                    .gesture(drag(width: width, span: span) { upper = $0 })
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
            .coordinateSpace(.named(Self.space))
        }
        .frame(height: 20)
    }

    private var knob: some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().strokeBorder(Color.black.opacity(0.15), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
            .frame(width: thumb, height: thumb)
    }

    private func drag(width: CGFloat, span: Double, update: @escaping (Double) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let fraction = Double(min(max((value.location.x - thumb / 2) / width, 0), 1))
                update(bounds.lowerBound + fraction * span)
            }
    }
}
