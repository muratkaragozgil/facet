import AppKit
import SwiftUI

/// The strip under the preview: transport controls, and a timeline with the trim range (yellow
/// handles), clicks, zoom segments and the playhead. Drag a handle to trim, a zoom's edge to resize
/// it, its middle to move it; click or drag anywhere else to scrub.
struct StudioTimelineView: View {
    @ObservedObject var model: StudioEditorModel
    @ObservedObject var playback: StudioPlaybackModel

    @State private var drag: DragMode?

    private enum DragMode: Equatable {
        case scrub
        case trimStart, trimEnd
        case segmentStart(UUID), segmentEnd(UUID)
        /// `offset` is the time from the segment's start to where it was grabbed.
        case segmentMove(UUID, offset: Double)
    }

    /// Vertical layout of the timeline, in points.
    private enum Metrics {
        static let rulerBottom: CGFloat = 14
        static let clipTop: CGFloat = 18
        static let clipHeight: CGFloat = 30
        static let laneTop: CGFloat = 54
        static let laneHeight: CGFloat = 20
        static let height: CGFloat = 78
        static var clipBottom: CGFloat { clipTop + clipHeight }
        static var laneBottom: CGFloat { laneTop + laneHeight }
    }

    /// Horizontal mapping between time and x.
    private struct Scale {
        let width: CGFloat
        let duration: Double
        let inset: CGFloat = 10

        var trackWidth: CGFloat { max(1, width - inset * 2) }

        func x(_ time: Double) -> CGFloat {
            inset + CGFloat(duration > 0 ? min(max(time / duration, 0), 1) : 0) * trackWidth
        }

        func time(_ x: CGFloat) -> Double {
            guard duration > 0 else { return 0 }
            return min(max(Double((x - inset) / trackWidth), 0), 1) * duration
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(spacing: 8) {
                transport
                GeometryReader { proxy in
                    let scale = Scale(width: proxy.size.width, duration: model.duration)
                    Canvas { context, _ in
                        draw(in: &context, scale: scale)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { dragChanged($0, scale: scale) }
                            .onEnded { dragEnded($0, scale: scale) }
                    )
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let point):
                            switch hitTest(point, scale: scale) {
                            case .trimStart, .trimEnd, .segmentStart, .segmentEnd: NSCursor.resizeLeftRight.set()
                            case .segmentMove: NSCursor.openHand.set()
                            case .scrub: NSCursor.arrow.set()
                            }
                        case .ended:
                            NSCursor.arrow.set()
                        }
                    }
                }
                .frame(height: Metrics.height)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 10)
        }
        .disabled(!model.isReady || model.isExporting)
    }

    // MARK: Transport

    private var transport: some View {
        HStack(spacing: 12) {
            Button {
                model.togglePlay()
            } label: {
                Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.borderless)
            .help(playback.isPlaying ? "Pause (Space)" : "Play (Space)")

            Text("\(StudioTimeFormat.string(playback.currentTime)) / \(StudioTimeFormat.string(model.duration))")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.secondary)

            if model.isTrimmed {
                Text("Trimmed to \(StudioTimeFormat.string(model.trimEnd - model.trimStart))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                model.addZoomAtPlayhead()
            } label: {
                Label("Add Zoom", systemImage: "plus.magnifyingglass")
            }
            .buttonStyle(.borderless)
            .help("Add a zoom at the playhead (Z)")

            if model.hasAudio {
                Button {
                    model.toggleMute()
                } label: {
                    Image(systemName: playback.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 20)
                }
                .buttonStyle(.borderless)
                .help(playback.isMuted ? "Unmute the preview" : "Mute the preview")
            }
        }
    }

    // MARK: Drawing

    private func draw(in context: inout GraphicsContext, scale: Scale) {
        guard model.duration > 0 else { return }

        // Ruler
        let step = Self.tickStep(duration: model.duration, width: scale.trackWidth)
        var tick = 0.0
        while tick <= model.duration + 0.0001 {
            let x = scale.x(tick)
            context.fill(Path(CGRect(x: x - 0.5, y: Metrics.rulerBottom - 4, width: 1, height: 4)), with: .color(.secondary.opacity(0.6)))
            context.draw(
                Text(StudioTimeFormat.short(tick)).font(.system(size: 9).monospacedDigit()).foregroundColor(.secondary),
                at: CGPoint(x: x + 3, y: -1), anchor: .topLeading
            )
            tick += step
        }

        // The recording
        let clip = CGRect(x: scale.x(0), y: Metrics.clipTop, width: scale.trackWidth, height: Metrics.clipHeight)
        context.fill(Path(roundedRect: clip, cornerRadius: 5), with: .color(.secondary.opacity(0.18)))
        for time in model.clickTimes where time >= 0 && time <= model.duration {
            let dot = CGRect(x: scale.x(time) - 2.5, y: clip.midY - 2.5, width: 5, height: 5)
            context.fill(Path(ellipseIn: dot), with: .color(.primary.opacity(0.5)))
        }

        // Trim
        let trimX0 = scale.x(model.trimStart)
        let trimX1 = scale.x(model.trimEnd)
        if trimX0 > clip.minX {
            context.fill(Path(CGRect(x: clip.minX, y: clip.minY, width: trimX0 - clip.minX, height: clip.height)), with: .color(.black.opacity(0.3)))
        }
        if trimX1 < clip.maxX {
            context.fill(Path(CGRect(x: trimX1, y: clip.minY, width: clip.maxX - trimX1, height: clip.height)), with: .color(.black.opacity(0.3)))
        }
        let kept = CGRect(x: trimX0, y: clip.minY, width: max(0, trimX1 - trimX0), height: clip.height)
        context.stroke(Path(roundedRect: kept.insetBy(dx: 1, dy: 1), cornerRadius: 4), with: .color(StudioPalette.trim), lineWidth: 2)
        for (x, leading) in [(trimX0, true), (trimX1, false)] {
            let handle = CGRect(x: leading ? x : x - 8, y: clip.minY, width: 8, height: clip.height)
            context.fill(Path(roundedRect: handle, cornerRadius: 3), with: .color(StudioPalette.trim))
            let grip = CGRect(x: handle.midX - 0.75, y: clip.midY - 6, width: 1.5, height: 12)
            context.fill(Path(roundedRect: grip, cornerRadius: 0.75), with: .color(.black.opacity(0.45)))
        }

        // Zooms
        for segment in model.visibleSegments {
            let rect = CGRect(
                x: scale.x(segment.start), y: Metrics.laneTop,
                width: max(3, scale.x(segment.end) - scale.x(segment.start)), height: Metrics.laneHeight
            )
            let selected = segment.id == model.selectedSegmentID
            let color = segment.isEnabled ? StudioPalette.violet : Color.secondary
            context.fill(Path(roundedRect: rect, cornerRadius: 5), with: .color(color.opacity(selected ? 1 : 0.75)))
            if selected {
                context.stroke(Path(roundedRect: rect.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 4.5), with: .color(.white.opacity(0.9)), lineWidth: 1.5)
            }
            if rect.width > 40 {
                context.draw(
                    Text(String(format: "%.1f×", segment.scale)).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundColor(.white),
                    at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center
                )
            }
        }

        // Playhead
        let x = scale.x(playback.currentTime)
        context.fill(Path(CGRect(x: x - 0.75, y: 2, width: 1.5, height: Metrics.laneBottom - 2)), with: .color(.primary))
        var knob = Path()
        knob.move(to: CGPoint(x: x - 5, y: 0))
        knob.addLine(to: CGPoint(x: x + 5, y: 0))
        knob.addLine(to: CGPoint(x: x, y: 7))
        knob.closeSubpath()
        context.fill(knob, with: .color(.primary))
    }

    /// Seconds between ruler labels: the smallest "nice" step that leaves room for a label.
    private static func tickStep(duration: Double, width: CGFloat) -> Double {
        let steps: [Double] = [0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600]
        let minimumGap: CGFloat = 54
        for step in steps where CGFloat(step / max(duration, 0.001)) * width >= minimumGap {
            return step
        }
        return steps[steps.count - 1]
    }

    // MARK: Dragging

    private func hitTest(_ point: CGPoint, scale: Scale) -> DragMode {
        guard model.duration > 0 else { return .scrub }
        if point.y >= Metrics.clipTop - 4, point.y <= Metrics.clipBottom + 4 {
            let toStart = abs(point.x - scale.x(model.trimStart))
            let toEnd = abs(point.x - scale.x(model.trimEnd))
            if min(toStart, toEnd) <= 9 { return toStart <= toEnd ? .trimStart : .trimEnd }
        }
        if point.y >= Metrics.laneTop - 3, point.y <= Metrics.laneBottom + 3 {
            // The selected zoom wins where zooms overlap.
            let visible = model.visibleSegments
            let selected = model.selectedSegmentID
            let ordered = visible.filter { $0.id == selected } + visible.filter { $0.id != selected }
            for segment in ordered {
                let x0 = scale.x(segment.start)
                let x1 = scale.x(segment.end)
                let edge = min(6, (x1 - x0) / 3)
                if abs(point.x - x0) <= edge { return .segmentStart(segment.id) }
                if abs(point.x - x1) <= edge { return .segmentEnd(segment.id) }
                if point.x > x0, point.x < x1 { return .segmentMove(segment.id, offset: scale.time(point.x) - segment.start) }
            }
        }
        return .scrub
    }

    private func dragChanged(_ value: DragGesture.Value, scale: Scale) {
        if drag == nil {
            let mode = hitTest(value.startLocation, scale: scale)
            drag = mode
            model.pause()
            switch mode {
            case .segmentStart(let id), .segmentEnd(let id), .segmentMove(let id, _):
                model.selectedSegmentID = id
            case .scrub, .trimStart, .trimEnd:
                break
            }
        }
        let time = scale.time(value.location.x)
        switch drag {
        case .scrub:
            model.seek(to: time)
        case .trimStart:
            model.setTrim(start: time)
            model.seek(to: model.trimStart)
        case .trimEnd:
            model.setTrim(end: time)
            model.seek(to: model.trimEnd)
        case .segmentStart(let id):
            model.setSegmentStart(id, time)
        case .segmentEnd(let id):
            model.setSegmentEnd(id, time)
        case .segmentMove(let id, let offset):
            if abs(value.translation.width) >= 2 {
                model.moveSegment(id, toStart: time - offset)
            }
        case nil:
            break
        }
    }

    private func dragEnded(_ value: DragGesture.Value, scale: Scale) {
        defer { drag = nil }
        // A click on a zoom shows it fully zoomed in.
        if case .segmentMove(let id, _) = drag,
           abs(value.translation.width) < 2, abs(value.translation.height) < 2,
           let segment = model.segment(id) {
            model.seek(to: min(segment.start + StudioZoomPlanner.easeIn, segment.end))
        }
    }
}
