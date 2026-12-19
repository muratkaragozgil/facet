import CoreImage
import Foundation

/// How Studio draws the pointer in a plan.
struct StudioCursorLayer {
    var sprite: StudioSprite
    /// Size relative to the real pointer.
    var size: CGFloat
    var hidesWhenIdle: Bool
    var motionBlur: Bool
}

/// How Studio draws click ripples in a plan.
struct StudioRippleLayer {
    var sprite: StudioSprite
    /// Size relative to `StudioAssets.rippleRadius`.
    var size: CGFloat
}

/// Everything a frame needs, built on the main thread when settings change and then only read.
/// It is immutable, so the video compositor's threads can share it.
struct StudioRenderPlan: @unchecked Sendable {
    let geometry: StudioGeometry
    /// Canvas-sized background with the shadow in it.
    let background: CIImage
    /// Rounded-rect mask of the content rect.
    let mask: CIImage
    let zoom: StudioZoomTrack
    let tracks: StudioCursorData
    /// Nil when Studio doesn't draw the pointer (off, no pointer data, or already in the video).
    let cursor: StudioCursorLayer?
    /// Nil when click effects are off.
    let ripple: StudioRippleLayer?
}

extension StudioRenderPlan {
    /// The background and mask for a geometry and style; the editor caches these, since they are
    /// the expensive part of a plan.
    struct Backdrop {
        let background: CIImage
        let mask: CIImage

        init(geometry: StudioGeometry, style: BackgroundStyle, wallpaper: CGImage?) {
            background = StudioAssets.background(geometry: geometry, style: style, wallpaper: wallpaper)
            mask = StudioAssets.mask(geometry: geometry)
        }
    }

    /// Builds a plan. Call on the main thread (the arrow cursor comes from AppKit).
    /// - Parameters:
    ///   - segments: all zoom segments; disabled ones, and auto ones while Auto zoom is off, are skipped.
    ///   - drawsCursor: whether the recording lacks the pointer, so Studio has to draw it.
    static func make(
        settings: StudioSettings, geometry: StudioGeometry, tracks: StudioCursorData,
        segments: [StudioZoomSegment], drawsCursor: Bool, backdrop: Backdrop
    ) -> StudioRenderPlan {
        let active = segments.filter { $0.isEnabled && (!$0.isAuto || settings.autoZoom) }
        let zoom = StudioZoomTrack(segments: active, duration: tracks.duration)
        // Canvas pixels per event-log point at the strongest zoom: sprites are rasterized for that.
        let fit = geometry.contentRect.width / geometry.sourceSize.width
        let densest = geometry.pixelsPerPoint.width * fit * CGFloat(zoom.maxScale)
        let cursorSize = CGFloat(settings.cursorSize)

        var cursor: StudioCursorLayer?
        if drawsCursor, settings.showCursor, tracks.cursor != nil,
           let sprite = StudioAssets.cursorSprite(style: settings.cursorStyle, pixelsPerPoint: densest * cursorSize) {
            cursor = StudioCursorLayer(
                sprite: sprite, size: cursorSize,
                hidesWhenIdle: settings.hideIdleCursor, motionBlur: settings.motionBlur
            )
        }
        var ripple: StudioRippleLayer?
        let rippleSize = 0.75 + 0.25 * cursorSize
        if settings.clickEffect, !tracks.clicks.isEmpty,
           let sprite = StudioAssets.rippleSprite(color: settings.clickColor, pixelsPerPoint: densest * rippleSize) {
            ripple = StudioRippleLayer(sprite: sprite, size: rippleSize)
        }
        return StudioRenderPlan(
            geometry: geometry, background: backdrop.background, mask: backdrop.mask,
            zoom: zoom, tracks: tracks, cursor: cursor, ripple: ripple
        )
    }
}

/// The per-frame function: (time, source frame, plan) → output frame. Pure and thread-safe; it only
/// builds a Core Image recipe, which the caller renders.
enum StudioRenderer {
    static let rippleDuration = 0.55
    static let pressDuration = 0.3
    /// Motion-blur copies, oldest first: how far back in time, and how opaque.
    private static let motionTrail: [(delay: Double, weight: Double)] = [
        (0.030, 0.06), (0.025, 0.1), (0.020, 0.15), (0.015, 0.2), (0.010, 0.26), (0.005, 0.32),
    ]

    /// One context for preview and export (contexts are expensive and thread-safe).
    static let context = CIContext(options: [.cacheIntermediates: false])

    /// The part of the source the camera shows at `time`, in source pixels (bottom-left origin).
    static func visibleRect(at time: Double, plan: StudioRenderPlan) -> CGRect {
        let geometry = plan.geometry
        let scale = plan.zoom.scale(at: time)
        guard scale > 1.0005 else { return CGRect(origin: .zero, size: geometry.sourceSize) }
        let target = geometry.sourcePoint(plan.tracks.camera.point(at: time))
        return geometry.visibleRect(scale: CGFloat(scale), center: target)
    }

    /// One output frame: background, the zoomed video with rounded corners, click ripples and the
    /// pointer. `time` is seconds of the recording; `source` is its frame at that time.
    static func render(time: Double, source: CIImage, plan: StudioRenderPlan) -> CIImage {
        let geometry = plan.geometry
        let frame = normalized(source, to: geometry.sourceSize)
        let toCanvas = geometry.transform(showing: visibleRect(at: time, plan: plan))
        var content = frame
            .clampedToExtent()
            .transformed(by: toCanvas, highQualityDownsample: toCanvas.a < 1)
            .cropped(to: geometry.contentRect)

        // Canvas pixels per event-log point at this zoom.
        let pointScale = geometry.pixelsPerPoint.width * toCanvas.a
        func canvasPoint(_ point: CGPoint) -> CGPoint {
            geometry.sourcePoint(point).applying(toCanvas)
        }

        if let ripple = plan.ripple {
            for click in plan.tracks.clicks(from: time - rippleDuration, to: time) {
                let u = (time - click.t) / rippleDuration
                let grow = 0.35 + 0.65 * (1 - pow(1 - u, 3))
                let alpha = pow(max(0, 1 - u), 1.6)
                let sprite = place(
                    ripple.sprite, at: canvasPoint(CGPoint(x: click.x, y: click.y)),
                    pointScale: pointScale, size: ripple.size * CGFloat(grow), alpha: CGFloat(alpha)
                )
                content = sprite.composited(over: content)
            }
        }

        if let layer = plan.cursor, let track = plan.tracks.cursor, let state = plan.tracks.cursorState(at: time) {
            var alpha: CGFloat = 1
            if layer.hidesWhenIdle {
                let a = min(max(state.activity, 0), 1)
                alpha = CGFloat(a * a * (3 - 2 * a))
            }
            if alpha > 0.01 {
                let size = layer.size * pressFactor(at: time, tracks: plan.tracks)
                if layer.motionBlur {
                    // A few fading copies along the last ~30 ms of the path when the pointer moves fast.
                    let intensity = min(max((state.speed - 700) / 1600, 0), 1)
                    if intensity > 0.02 {
                        for copy in motionTrail {
                            let ghost = place(
                                layer.sprite, at: canvasPoint(track.point(at: time - copy.delay)),
                                pointScale: pointScale, size: size, alpha: alpha * CGFloat(copy.weight * intensity)
                            )
                            content = ghost.composited(over: content)
                        }
                    }
                }
                let pointer = place(layer.sprite, at: canvasPoint(state.position), pointScale: pointScale, size: size, alpha: alpha)
                content = pointer.composited(over: content)
            }
        }

        return content
            .applyingFilter("CIBlendWithAlphaMask", parameters: [
                kCIInputBackgroundImageKey: plan.background,
                kCIInputMaskImageKey: plan.mask,
            ])
            .cropped(to: geometry.canvasRect)
    }

    /// The pointer dips briefly when it clicks.
    static func pressFactor(at time: Double, tracks: StudioCursorData) -> CGFloat {
        guard let click = tracks.clicks(from: time - pressDuration, to: time).last else { return 1 }
        let u = min(max((time - click.t) / pressDuration, 0), 1)
        return CGFloat(1 - 0.18 * sin(Double.pi * sqrt(u)))
    }

    /// A sprite scaled so one event-log point is `pointScale * size` canvas pixels, its hotspot on
    /// `point`, faded to `alpha`.
    private static func place(_ sprite: StudioSprite, at point: CGPoint, pointScale: CGFloat, size: CGFloat, alpha: CGFloat) -> CIImage {
        let s = pointScale * size / sprite.pixelsPerPoint
        let transform = CGAffineTransform(a: s, b: 0, c: 0, d: s, tx: point.x - sprite.hotspot.x * s, ty: point.y - sprite.hotspot.y * s)
        let image = sprite.image.transformed(by: transform, highQualityDownsample: s < 1)
        guard alpha < 0.999 else { return image }
        return image.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)])
    }

    /// Moves the frame to the origin and to the size the plan expects.
    private static func normalized(_ image: CIImage, to size: CGSize) -> CIImage {
        let extent = image.extent
        guard !extent.isInfinite, extent.width > 0, extent.height > 0 else { return image }
        if extent.origin == .zero, extent.size == size { return image }
        let sx = size.width / extent.width
        let sy = size.height / extent.height
        return image.transformed(by: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: -extent.minX * sx, ty: -extent.minY * sy))
    }
}
