import CoreGraphics
import Foundation

/// Helpers for values sampled on a uniform time grid that starts at 0.
enum StudioSampling {
    /// Grid rate for a recording: 120 Hz, or 60 Hz for very long ones.
    static func gridRate(duration: Double) -> Double { duration > 1200 ? 60 : 120 }

    /// Number of grid samples covering `duration` at `rate` (at least 2).
    static func count(duration: Double, rate: Double) -> Int {
        max(2, Int((max(0, duration) * rate).rounded(.up)) + 1)
    }

    /// Grid index and fraction towards the next sample; clamped to the grid.
    static func index(_ time: Double, rate: Double, count: Int) -> (index: Int, fraction: Double) {
        guard count > 1, time.isFinite else { return (0, 0) }
        let position = min(max(time * rate, 0), Double(count - 1))
        let index = min(Int(position), count - 2)
        return (index, position - Double(index))
    }

    /// Linear interpolation into `values`; 0 when empty.
    static func value(_ values: [Double], at time: Double, rate: Double) -> Double {
        guard let first = values.first else { return 0 }
        guard values.count > 1 else { return first }
        let (i, f) = index(time, rate: rate, count: values.count)
        return values[i] + (values[i + 1] - values[i]) * f
    }

    /// A critically damped spring (two one-pole low-passes) run forward, then backward over the
    /// result, so the smoothed path has no lag behind the original. `cutoff` is in Hz.
    static func smooth(_ values: [Double], rate: Double, cutoff: Double) -> [Double] {
        guard values.count > 2, rate > 0, cutoff > 0 else { return values }
        let alpha = 1 - exp(-2 * Double.pi * cutoff / rate)
        var result = values
        var a = values[0]
        var b = values[0]
        for i in 0..<result.count {
            a += alpha * (result[i] - a)
            b += alpha * (a - b)
            result[i] = b
        }
        a = result[result.count - 1]
        b = a
        for i in stride(from: result.count - 1, through: 0, by: -1) {
            a += alpha * (result[i] - a)
            b += alpha * (a - b)
            result[i] = b
        }
        return result
    }
}

/// Positions on a uniform grid, in event-log points (origin top-left of the recorded area).
struct StudioPointTrack {
    let rate: Double
    let xs: [Double]
    let ys: [Double]

    func point(at time: Double) -> CGPoint {
        CGPoint(x: StudioSampling.value(xs, at: time, rate: rate), y: StudioSampling.value(ys, at: time, rate: rate))
    }
}

/// The pointer at one moment.
struct StudioCursorState {
    /// Smoothed position in event-log points.
    var position: CGPoint
    /// Points per second.
    var speed: Double
    /// 1 while the pointer moves (or is about to), 0 once it has rested a while.
    var activity: Double
}

/// What Studio derives from a recording's event log. Built once per smoothing change, then only read
/// (also from the video compositor's threads), so it is immutable.
final class StudioCursorData: @unchecked Sendable {
    /// Pointer at rest this long starts fading out (when "Hide when idle" is on).
    static let idleDelay = 1.5
    static let idleFadeOut = 0.35
    /// Fading back in starts this long before the pointer moves again.
    static let idleFadeIn = 0.2
    /// How smoothly zooms pan after the pointer, in Hz (lower is calmer).
    static let cameraCutoff = 0.7

    let duration: Double
    let rate: Double
    let smoothing: Double
    /// Smoothed pointer; nil when the log has no cursor samples.
    let cursor: StudioPointTrack?
    /// Speed of the smoothed pointer, points per second (same grid as `cursor`).
    let speed: [Double]
    /// See `StudioCursorState.activity`.
    let activity: [Double]
    /// Where zooms look: a slow version of the pointer, or of the clicks when there is no pointer data.
    let camera: StudioPointTrack
    /// Clicks sorted by time.
    let clicks: [RecordingEventLog.Click]

    /// - Parameter smoothing: 0 follows the pointer exactly, 1 glides (cutoff 12 Hz down to 1.5 Hz).
    init(log: RecordingEventLog, areaSize: CGSize, duration: Double, smoothing: Double) {
        let duration = max(duration, 0.01)
        let rate = StudioSampling.gridRate(duration: duration)
        let count = StudioSampling.count(duration: duration, rate: rate)
        self.duration = duration
        self.rate = rate
        self.smoothing = smoothing
        clicks = log.clicks
            .filter { $0.t.isFinite && $0.x.isFinite && $0.y.isFinite }
            .sorted { $0.t < $1.t }
        let samples = log.cursor
            .filter { $0.t.isFinite && $0.x.isFinite && $0.y.isFinite }
            .sorted { $0.t < $1.t }

        if samples.isEmpty {
            cursor = nil
            speed = []
            activity = []
            camera = Self.clickCamera(clicks: clicks, areaSize: areaSize, rate: rate, count: count)
            return
        }

        let raw = Self.resample(samples, rate: rate, count: count)
        let cutoff = 12 * pow(1.5 / 12, min(max(smoothing, 0), 1))
        let xs = StudioSampling.smooth(raw.xs, rate: rate, cutoff: cutoff)
        let ys = StudioSampling.smooth(raw.ys, rate: rate, cutoff: cutoff)
        cursor = StudioPointTrack(rate: rate, xs: xs, ys: ys)

        var speed = [Double](repeating: 0, count: count)
        for i in 0..<count {
            let a = max(0, i - 1)
            let b = min(count - 1, i + 1)
            guard b > a else { continue }
            speed[i] = hypot(xs[b] - xs[a], ys[b] - ys[a]) * rate / Double(b - a)
        }
        self.speed = speed
        activity = Self.activity(xs: raw.xs, ys: raw.ys, clicks: clicks, rate: rate)
        camera = StudioPointTrack(
            rate: rate,
            xs: StudioSampling.smooth(raw.xs, rate: rate, cutoff: Self.cameraCutoff),
            ys: StudioSampling.smooth(raw.ys, rate: rate, cutoff: Self.cameraCutoff)
        )
    }

    func cursorState(at time: Double) -> StudioCursorState? {
        guard let cursor else { return nil }
        return StudioCursorState(
            position: cursor.point(at: time),
            speed: StudioSampling.value(speed, at: time, rate: rate),
            activity: StudioSampling.value(activity, at: time, rate: rate)
        )
    }

    /// Clicks with `from <= t <= to`.
    func clicks(from: Double, to: Double) -> ArraySlice<RecordingEventLog.Click> {
        guard from <= to, !clicks.isEmpty else { return [] }
        var low = 0
        var high = clicks.count
        while low < high {
            let mid = (low + high) / 2
            if clicks[mid].t < from { low = mid + 1 } else { high = mid }
        }
        var end = low
        while end < clicks.count, clicks[end].t <= to { end += 1 }
        return clicks[low..<end]
    }

    // MARK: Building

    /// Samples arrive only while the pointer moves: between two close samples the pointer travels
    /// in a line, after the last one it rests.
    private static func resample(_ samples: [RecordingEventLog.CursorSample], rate: Double, count: Int) -> (xs: [Double], ys: [Double]) {
        var xs = [Double](repeating: 0, count: count)
        var ys = [Double](repeating: 0, count: count)
        var j = 0
        for k in 0..<count {
            let t = Double(k) / rate
            while j + 1 < samples.count, samples[j + 1].t <= t { j += 1 }
            let a = samples[j]
            if t > a.t, j + 1 < samples.count {
                let b = samples[j + 1]
                let gap = b.t - a.t
                if gap > 0, gap <= 0.1 {
                    let f = (t - a.t) / gap
                    xs[k] = a.x + (b.x - a.x) * f
                    ys[k] = a.y + (b.y - a.y) * f
                    continue
                }
            }
            xs[k] = a.x
            ys[k] = a.y
        }
        return (xs, ys)
    }

    private static func activity(xs: [Double], ys: [Double], clicks: [RecordingEventLog.Click], rate: Double) -> [Double] {
        let count = xs.count
        var active = [Bool](repeating: false, count: count)
        active[0] = true  // show where the pointer is when the video starts
        for k in 1..<count where hypot(xs[k] - xs[k - 1], ys[k] - ys[k - 1]) > 0.25 {
            active[k] = true
        }
        for click in clicks {
            let k = Int((click.t * rate).rounded())
            if k >= 0, k < count { active[k] = true }
        }
        var alpha = [Double](repeating: 0, count: count)
        var last = -Double.infinity
        for k in 0..<count {
            let t = Double(k) / rate
            if active[k] { last = t }
            let idle = t - last
            alpha[k] = idle <= idleDelay ? 1 : max(0, 1 - (idle - idleDelay) / idleFadeOut)
        }
        var next = Double.infinity
        for k in stride(from: count - 1, through: 0, by: -1) {
            let t = Double(k) / rate
            if active[k] { next = t }
            let ahead = next - t
            alpha[k] = max(alpha[k], ahead <= 0 ? 1 : max(0, 1 - ahead / idleFadeIn))
        }
        return alpha
    }

    /// Without pointer data, zooms look at the click nearest in time (the middle of the area when
    /// there are none), smoothed into gentle pans.
    private static func clickCamera(clicks: [RecordingEventLog.Click], areaSize: CGSize, rate: Double, count: Int) -> StudioPointTrack {
        let inside = clicks.filter { $0.x >= 0 && $0.y >= 0 && $0.x <= areaSize.width && $0.y <= areaSize.height }
        guard !inside.isEmpty else {
            return StudioPointTrack(
                rate: rate,
                xs: [Double](repeating: areaSize.width / 2, count: 2),
                ys: [Double](repeating: areaSize.height / 2, count: 2)
            )
        }
        var xs = [Double](repeating: 0, count: count)
        var ys = [Double](repeating: 0, count: count)
        var j = 0
        for k in 0..<count {
            let t = Double(k) / rate
            while j + 1 < inside.count, (inside[j].t + inside[j + 1].t) / 2 <= t { j += 1 }
            xs[k] = inside[j].x
            ys[k] = inside[j].y
        }
        return StudioPointTrack(
            rate: rate,
            xs: StudioSampling.smooth(xs, rate: rate, cutoff: cameraCutoff),
            ys: StudioSampling.smooth(ys, rate: rate, cutoff: cameraCutoff)
        )
    }
}
