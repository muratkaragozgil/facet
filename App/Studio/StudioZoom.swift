import CoreGraphics
import Foundation

/// Turns clicks into zoom segments and describes how a segment eases in and out.
enum StudioZoomPlanner {
    /// Clicks closer together than this (seconds) share one zoom.
    static let clusterGap = 2.5
    /// A zoom starts this long before its first click, so it has arrived when the click lands.
    static let leadIn = 0.6
    /// ...and ends this long after its last click (including the ease out).
    static let tail = 1.6
    static let easeIn = 0.45
    static let easeOut = 0.6
    static let minAutoScale = 1.5
    static let maxAutoScale = 2.2
    /// Zooms closer than this get merged instead of zooming out and straight back in.
    static let mergeGap = 1.0
    /// Default for zooms added by hand.
    static let defaultScale = 2.0

    /// Auto zoom segments for a recording's clicks. Clicks outside the recorded area are ignored.
    /// Clicks close in time share a zoom; its scale (1.5–2.2) is the most that keeps the clicks
    /// comfortably in view together (the camera follows the pointer, so wider spreads still work).
    static func autoSegments(clicks: [RecordingEventLog.Click], areaSize: CGSize, duration: Double) -> [StudioZoomSegment] {
        let width = Double(areaSize.width)
        let height = Double(areaSize.height)
        guard width > 0, height > 0, duration > 0 else { return [] }
        let margin = 0.12 * min(width, height)
        let usable = clicks
            .filter { $0.t >= 0 && $0.t <= duration && $0.x >= 0 && $0.y >= 0 && $0.x <= width && $0.y <= height }
            .sorted { $0.t < $1.t }

        var clusters: [[RecordingEventLog.Click]] = []
        for click in usable {
            if let previous = clusters.last?.last, click.t - previous.t <= clusterGap {
                clusters[clusters.count - 1].append(click)
            } else {
                clusters.append([click])
            }
        }

        var segments: [StudioZoomSegment] = []
        for cluster in clusters {
            guard let first = cluster.first, let last = cluster.last else { continue }
            let xs = cluster.map(\.x)
            let ys = cluster.map(\.y)
            let spanX = (xs.max() ?? 0) - (xs.min() ?? 0)
            let spanY = (ys.max() ?? 0) - (ys.min() ?? 0)
            let fit = min(width / (spanX + 2 * margin), height / (spanY + 2 * margin))
            let scale = (min(max(fit, minAutoScale), maxAutoScale) * 10).rounded() / 10
            let start = max(0, first.t - leadIn)
            let end = min(duration, last.t + tail)
            if var previous = segments.last, start - previous.end < mergeGap {
                // Too close to zoom out and back in: stay zoomed, at the gentler of the two scales.
                previous.end = max(previous.end, end)
                previous.scale = min(previous.scale, scale)
                segments[segments.count - 1] = previous
            } else {
                segments.append(StudioZoomSegment(start: start, end: end, scale: scale, isAuto: true))
            }
        }
        return segments.filter { $0.duration >= 0.8 }
    }

    /// 0 outside the segment, easing to 1 while it holds.
    static func envelope(start: Double, end: Double, at time: Double) -> Double {
        guard time > start, time < end else { return 0 }
        let length = end - start
        var inDuration = easeIn
        var outDuration = easeOut
        if inDuration + outDuration > length {
            let k = length / (inDuration + outDuration)
            inDuration *= k
            outDuration *= k
        }
        if time < start + inDuration { return ease((time - start) / inDuration) }
        if time > end - outDuration { return ease((end - time) / outDuration) }
        return 1
    }

    /// Cubic ease in and out.
    static func ease(_ u: Double) -> Double {
        let x = min(max(u, 0), 1)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }
}

/// Magnification over time, sampled once when the segments change. Zooms are interpolated in log
/// space so zooming in and out feels even; where segments overlap the stronger one wins.
struct StudioZoomTrack {
    let rate: Double
    /// log(scale) per grid sample; empty when nothing zooms.
    private let logScales: [Double]
    /// The strongest zoom anywhere (sizes the cursor sprites so they never upscale).
    let maxScale: Double

    init(segments: [StudioZoomSegment], duration: Double) {
        let active = segments.filter { $0.isEnabled && $0.end > $0.start && $0.scale > 1.001 }
        rate = StudioSampling.gridRate(duration: duration)
        guard !active.isEmpty, duration > 0 else {
            logScales = []
            maxScale = 1
            return
        }
        let count = StudioSampling.count(duration: duration, rate: rate)
        var values = [Double](repeating: 0, count: count)
        for segment in active {
            let target = log(segment.scale)
            let first = max(0, Int((segment.start * rate).rounded(.down)))
            let last = min(count - 1, Int((segment.end * rate).rounded(.up)))
            guard first <= last else { continue }
            for k in first...last {
                let e = StudioZoomPlanner.envelope(start: segment.start, end: segment.end, at: Double(k) / rate)
                values[k] = max(values[k], e * target)
            }
        }
        logScales = values
        maxScale = exp(values.max() ?? 0)
    }

    /// 1 means not zoomed.
    func scale(at time: Double) -> Double {
        logScales.isEmpty ? 1 : exp(StudioSampling.value(logScales, at: time, rate: rate))
    }
}
