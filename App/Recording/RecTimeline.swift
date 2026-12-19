import CoreMedia
import Foundation

/// The recording's clock. It turns capture timestamps (host time) into video time: zero at the
/// first video frame, paused stretches removed, nothing after the stop. The video, the audio
/// tracks, the elapsed time and the Studio events all go through it, so they stay in sync.
/// Thread-safe: the sample queue and the main thread both use it.
final class RecTimeline {
    private struct Pause {
        var start: CMTime
        var end: CMTime?
    }

    private let lock = NSLock()
    private var origin: CMTime?
    private var pauses: [Pause] = []
    private var cutoff: CMTime?

    var hasStarted: Bool { lock.withLock { origin != nil } }

    var isPaused: Bool { lock.withLock { isPausedLocked } }

    /// Starts the clock at `host` (the first video frame). Returns false when it already started,
    /// is paused at that moment, or was cut.
    func start(at host: CMTime) -> Bool {
        lock.withLock {
            guard origin == nil, cutoff.map({ host < $0 }) ?? true else { return false }
            if let last = pauses.last, host >= last.start, last.end.map({ host < $0 }) ?? true { return false }
            origin = host
            return true
        }
    }

    /// Stops counting at `host` until `resume`. Ignored while paused or after the cut.
    func pause(at host: CMTime) {
        lock.withLock {
            guard cutoff == nil, !isPausedLocked else { return }
            pauses.append(Pause(start: host, end: nil))
        }
    }

    func resume(at host: CMTime) {
        lock.withLock {
            guard let last = pauses.last, last.end == nil else { return }
            pauses[pauses.count - 1].end = max(host, last.start)
        }
    }

    /// Ends the recording at `host`: anything later is dropped. Only the first cut counts.
    func cut(at host: CMTime) {
        lock.withLock {
            if cutoff == nil { cutoff = host }
        }
    }

    /// Video time of a capture timestamp; nil before the first frame, while paused, or after the cut.
    func mediaTime(at host: CMTime) -> CMTime? {
        lock.withLock { compute(host, clamped: false) }
    }

    /// Like `mediaTime`, but never nil: zero before the start, the time the pause began while
    /// paused, the time of the cut after it.
    func clampedMediaTime(at host: CMTime) -> CMTime {
        lock.withLock { compute(host, clamped: true) ?? .zero }
    }

    private var isPausedLocked: Bool {
        guard let last = pauses.last else { return false }
        return last.end == nil
    }

    private func compute(_ host: CMTime, clamped: Bool) -> CMTime? {
        guard let origin, host.isValid else { return clamped ? .zero : nil }
        var time = host
        if let cutoff, time >= cutoff {
            guard clamped else { return nil }
            time = cutoff
        }
        guard time >= origin else { return clamped ? .zero : nil }
        var paused = CMTime.zero
        for pause in pauses {
            if let end = pause.end, end <= origin { continue }
            let start = max(pause.start, origin)
            if time < start { break }
            if let end = pause.end, time >= end {
                paused = paused + (end - start)
                continue
            }
            // Inside this pause.
            return clamped ? start - origin - paused : nil
        }
        return time - origin - paused
    }
}
