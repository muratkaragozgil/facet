import CoreGraphics
import Foundation

/// Stitches the frames of an area the user scrolls into one long image.
///
/// Pure and single-threaded: create it, `add(_:)` frames in order, then `finish()`, all from one
/// queue. Frames are 32-bit BGRA (what ScreenCaptureKit delivers), all the same size.
///
/// The document is built in "document lines" (rows, or columns for horizontal scrolling): the
/// first frame that moved starts it, every later frame is placed by its shift from the last
/// matched frame (`ScrollLineMatcher`), and only lines past the current end are appended.
/// Scrolling back up just moves the position. A frame's last `footer` lines are its footer
/// (a sticky bar at the bottom, or for horizontal scrolling at the right): they never go into the
/// document; the result ends with the footer of the frame that ended the document. Static
/// headers need no special case: rows are only ever appended at the end, so the header appears
/// once, from the first frame.
final class ScrollStitcher {
    /// The direction a session scrolls in, decided by its first confident movement.
    enum Axis: String {
        case vertical
        case horizontal
    }

    struct Options {
        /// Longest result along the scroll axis, in pixels.
        var maxLength = 30_000
        /// Pixels left out of line signatures at the start of each line: the left edge of rows,
        /// the top edge of columns.
        var leadingInset = 4
        /// Pixels left out at the end of each line: the right edge of rows and the bottom edge of
        /// columns, where overlay scroll bars appear while scrolling.
        var trailingInset = 32
        /// Values per line in the brightness profiles.
        var profileSegments = 24

        init() {}

        /// Insets for a display with `scale` pixels per point: 16 pt for scroll bars, 2 pt at the start.
        init(scale: CGFloat) {
            let s = max(1, scale)
            leadingInset = Int((2 * s).rounded())
            trailingInset = Int((16 * s).rounded())
        }
    }

    /// What one frame did.
    enum FrameResult: Equatable {
        /// The first frame.
        case started
        /// Nothing scrolled.
        case unchanged
        /// The content moved by this many pixels (positive: towards the end, down or right).
        case moved(Int)
        /// Something changed that couldn't be matched: scrolled too fast, or the content changed.
        case unmatched
        /// The result reached `maxLength`; the frame wasn't used.
        case limitReached
        /// The frame has a different size, or memory ran out.
        case rejected
    }

    /// One frame: BGRA pixels with rows packed, and its line signatures once computed.
    final class Frame {
        let width: Int
        let height: Int
        let pixels: [UInt8]
        var rows: ScrollLines?
        var columns: ScrollLines?

        /// `pixels` holds `width * height * 4` bytes, BGRA.
        init?(width: Int, height: Int, pixels: [UInt8]) {
            guard width > 0, height > 0, pixels.count >= width * height * 4 else { return nil }
            self.width = width
            self.height = height
            self.pixels = pixels
        }

        /// Copies BGRA pixels with any row stride, such as a locked `CVPixelBuffer`.
        convenience init?(width: Int, height: Int, bytesPerRow: Int, copying base: UnsafeRawPointer) {
            guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }
            let packed = width * 4
            let bytes = [UInt8](unsafeUninitializedCapacity: packed * height) { buffer, count in
                guard let target = buffer.baseAddress else {
                    count = 0
                    return
                }
                if bytesPerRow == packed {
                    memcpy(target, base, packed * height)
                } else {
                    for y in 0..<height {
                        memcpy(target + y * packed, base + y * bytesPerRow, packed)
                    }
                }
                count = packed * height
            }
            self.init(width: width, height: height, pixels: bytes)
        }

        func lines(_ axis: Axis) -> ScrollLines? {
            axis == .vertical ? rows : columns
        }
    }

    let width: Int
    let height: Int
    let options: Options
    let colorSpace: CGColorSpace

    /// Nil until the first confident movement.
    private(set) var axis: Axis?
    private(set) var isLimitReached = false
    /// Frames in a row that changed but couldn't be matched.
    private(set) var unmatchedStreak = 0

    /// The last matched frame, where the next one is compared, and where its line 0 is in the document.
    private var anchor: Frame?
    private var anchorPosition = 0
    /// The frame that ends the document: its lines up to `tailOffset` are the document's last
    /// lines, the rest becomes the result's footer.
    private var tail: Frame?
    private var tailPosition = 0
    private var tailOffset = 0
    /// Lines in the document (the canvas).
    private var documentEnd = 0
    /// Whether each document line is blank, for undoing an elastic overscroll.
    private var documentBlank: [Bool] = []
    /// Lines at the end of each frame that don't scroll.
    private var footer = 0
    private var pendingFooter = 0
    private var pendingFooterCount = 0
    private var lastShift: Int?
    private var canvas: Canvas?

    /// Called with a line about every frame, for diagnosing a capture.
    var log: ((String) -> Void)?

    init(width: Int, height: Int, options: Options = Options(), colorSpace: CGColorSpace? = nil) {
        self.width = width
        self.height = height
        self.options = options
        if let colorSpace, colorSpace.model == .rgb {
            self.colorSpace = colorSpace
        } else {
            self.colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        }
    }

    /// Whether the content has moved yet (before that, the result is just the latest frame).
    var hasMoved: Bool { canvas != nil }

    /// Whether the last few frames changed but couldn't be matched (scrolling too fast).
    var isLost: Bool { unmatchedStreak >= 3 }

    /// Size of the image `finish()` would return now, in pixels.
    var resultSize: (width: Int, height: Int) {
        guard canvas != nil, let axis else { return (width, height) }
        let length = documentEnd + (lineCount - tailOffset)
        return axis == .vertical ? (width, length) : (length, height)
    }

    private var lineCount: Int { axis == .horizontal ? width : height }
    private var crossCount: Int { axis == .horizontal ? height : width }
    /// Overestimating the footer is harmless (its lines enter the document once they scroll up),
    /// but it shrinks the area used for matching.
    private var maxFooter: Int { lineCount * 3 / 5 }

    // MARK: Adding frames

    @discardableResult
    func add(_ frame: Frame) -> FrameResult {
        guard frame.width == width, frame.height == height else { return .rejected }
        guard !isLimitReached else { return .limitReached }
        computeLines(of: frame)
        guard let anchor else {
            self.anchor = frame
            tail = frame
            return .started
        }
        let result = axis.map { addLocked(frame, axis: $0, anchor: anchor) } ?? addUnlocked(frame, anchor: anchor)
        log?("\(result) axis=\(axis?.rawValue ?? "-") position=\(anchorPosition) end=\(documentEnd) footer=\(footer) tail=\(tailPosition)+\(tailOffset)")
        return result
    }

    private func computeLines(of frame: Frame) {
        frame.pixels.withUnsafeBytes { raw in
            if axis != .horizontal, frame.rows == nil {
                frame.rows = ScrollLines.rows(
                    bgra: raw, width: width, height: height,
                    leadingInset: options.leadingInset, trailingInset: options.trailingInset,
                    segments: options.profileSegments
                )
            }
            if axis != .vertical, frame.columns == nil {
                frame.columns = ScrollLines.columns(
                    bgra: raw, width: width, height: height,
                    leadingInset: options.leadingInset, trailingInset: options.trailingInset,
                    segments: options.profileSegments
                )
            }
        }
    }

    /// Before the axis is known: both axes are compared, and the first confident movement decides.
    private func addUnlocked(_ frame: Frame, anchor: Frame) -> FrameResult {
        guard let newRows = frame.rows, let oldRows = anchor.rows,
              let newColumns = frame.columns, let oldColumns = anchor.columns else { return .rejected }
        let vertical = ScrollLineMatcher.compare(newRows, to: oldRows, footer: 0, previousShift: nil, allowGuess: false)
        let horizontal = ScrollLineMatcher.compare(newColumns, to: oldColumns, footer: 0, previousShift: nil, allowGuess: false)

        var chosen: (axis: Axis, match: ScrollLineMatcher.Match)?
        if case .moved(let match) = vertical { chosen = (.vertical, match) }
        if case .moved(let match) = horizontal {
            let score = match.exact * 2 + match.textured
            if let current = chosen, current.match.exact * 2 + current.match.textured >= score {
                // Keep vertical.
            } else {
                chosen = (.horizontal, match)
            }
        }
        if let chosen {
            guard lock(chosen.axis, anchor: anchor, match: chosen.match) else { return .rejected }
            return apply(frame, match: chosen.match, basePosition: anchorPosition)
        }

        // Rows that are all the same mean nothing inside the row band changed (and likewise for
        // columns): whatever changed is at an edge, not a scroll.
        switch (vertical, horizontal) {
        case (.same, _), (_, .same), (.unmatched(inPlace: true), _), (_, .unmatched(inPlace: true)):
            refresh(with: frame)
            return .unchanged
        case (.nearlySame, _), (_, .nearlySame):
            return .unchanged
        default:
            unmatchedStreak += 1
            return .unmatched
        }
    }

    private func addLocked(_ frame: Frame, axis: Axis, anchor: Frame) -> FrameResult {
        guard let new = frame.lines(axis), let old = anchor.lines(axis) else { return .rejected }
        switch ScrollLineMatcher.compare(new, to: old, footer: footer, previousShift: lastShift, allowGuess: true) {
        case .same:
            refresh(with: frame)
            return .unchanged
        case .nearlySame:
            // Not refreshed: very slow scrolling over smooth content looks like this, and keeping
            // the older anchor lets the movement add up until it can be measured.
            return .unchanged
        case .moved(let match):
            return apply(frame, match: match, basePosition: anchorPosition)
        case .unmatched(let inPlace):
            if inPlace {
                refresh(with: frame)
                return .unchanged
            }
            // After scrolling back up, the user may have come back to the end of the document.
            if let tail, tail !== anchor, let end = tail.lines(axis),
               case .moved(let match) = ScrollLineMatcher.compare(new, to: end, footer: footer, previousShift: lastShift, allowGuess: false) {
                return apply(frame, match: match, basePosition: tailPosition)
            }
            unmatchedStreak += 1
            return .unmatched
        }
    }

    /// The same place as the anchor: the new frame takes over (it shows the newest state).
    private func refresh(with frame: Frame) {
        if tail === anchor { tail = frame }
        anchor = frame
        unmatchedStreak = 0
    }

    /// The first movement: the axis is fixed and the document starts with the anchor frame.
    private func lock(_ axis: Axis, anchor: Frame, match: ScrollLineMatcher.Match) -> Bool {
        self.axis = axis
        for frame in [anchor, tail] {
            if axis == .vertical { frame?.columns = nil } else { frame?.rows = nil }
        }
        guard let lines = anchor.lines(axis),
              let canvas = Canvas(axis: axis, cross: crossCount, capacity: max(options.maxLength, lineCount)) else {
            isLimitReached = true
            return false
        }
        let n = lineCount
        footer = min(max(0, match.footerRun), maxFooter)
        canvas.write(anchor, lines: 0..<(n - footer), at: 0)
        documentBlank = Array(lines.blank[0..<(n - footer)])
        documentEnd = n - footer
        self.canvas = canvas
        anchorPosition = 0
        tail = anchor
        tailPosition = 0
        tailOffset = n - footer
        return true
    }

    /// Places a matched frame: appends the lines past the document's end, or undoes an elastic
    /// overscroll when it bounces back.
    private func apply(_ frame: Frame, match: ScrollLineMatcher.Match, basePosition: Int) -> FrameResult {
        guard let axis, let canvas, let lines = frame.lines(axis) else { return .rejected }
        let n = lineCount
        updateFooter(with: match)
        let position = basePosition + match.shift
        let contentEnd = position + n - footer
        if contentEnd > documentEnd {
            guard contentEnd + footer <= canvas.capacity, contentEnd + footer <= max(options.maxLength, n) else {
                isLimitReached = true
                return .limitReached
            }
            let from = max(0, documentEnd - position)
            let to = n - footer
            canvas.write(frame, lines: from..<to, at: documentEnd)
            documentBlank.append(contentsOf: lines.blank[from..<to])
            documentEnd = contentEnd
            setTail(frame, position: position)
        } else if contentEnd == documentEnd {
            setTail(frame, position: position)
        } else if contentEnd > 0 {
            // Scrolled back. If everything past this frame's end is blank and not much, it was an
            // elastic overscroll at the end of the page (or a blank stretch that will come back if
            // the user scrolls on): drop it.
            let excess = documentEnd - contentEnd
            if excess <= n / 2, documentBlank[contentEnd..<documentEnd].allSatisfy({ $0 }) {
                documentEnd = contentEnd
                documentBlank.removeLast(excess)
                setTail(frame, position: position)
            }
        }
        anchor = frame
        anchorPosition = position
        lastShift = match.shift
        unmatchedStreak = 0
        return .moved(match.shift)
    }

    private func setTail(_ frame: Frame, position: Int) {
        tail = frame
        tailPosition = position
        tailOffset = lineCount - footer
    }

    /// The footer shrinks when lines in it turn out to move with the content, and grows when
    /// textured lines past it stay in place in two frames in a row (a bar that appeared).
    private func updateFooter(with match: ScrollLineMatcher.Match) {
        if match.footerRun < footer {
            footer = max(match.footerRun, match.staticRun)
        }
        if match.staticRun > footer && match.staticRunHasTexture {
            if pendingFooterCount > 0 && abs(match.staticRun - pendingFooter) <= 4 {
                pendingFooterCount += 1
            } else {
                pendingFooter = match.staticRun
                pendingFooterCount = 1
            }
            if pendingFooterCount >= 2 {
                footer = match.staticRun
                pendingFooterCount = 0
            }
        } else {
            pendingFooterCount = 0
        }
        footer = min(max(0, footer), maxFooter)
    }

    // MARK: Results

    /// A small picture of the result so far, at most `maxWidth` × `maxHeight` pixels: scaled to
    /// fit across the scroll axis, showing the newest end when it is longer than fits.
    func makePreview(maxWidth: Int, maxHeight: Int) -> CGImage? {
        guard maxWidth > 0, maxHeight > 0 else { return nil }
        guard let canvas, let axis, let tail else {
            guard let frame = anchor ?? tail else { return nil }
            let fitted = min(1, min(Double(maxWidth) / Double(width), Double(maxHeight) / Double(height)))
            let w = max(1, Int((Double(width) * fitted).rounded()))
            let h = max(1, Int((Double(height) * fitted).rounded()))
            guard let context = makeContext(width: w, height: h) else { return nil }
            context.interpolationQuality = .medium
            Self.withImage(of: frame, colorSpace: colorSpace) { image in
                context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
            return context.makeImage()
        }

        let n = lineCount
        let footerLines = n - tailOffset
        let total = documentEnd + footerLines
        let crossLimit = axis == .vertical ? maxWidth : maxHeight
        let lengthLimit = axis == .vertical ? maxHeight : maxWidth
        let scale = min(1, Double(crossLimit) / Double(crossCount))
        let visible = min(total, max(1, Int(Double(lengthLimit) / scale)))
        let outCross = max(1, Int((Double(crossCount) * scale).rounded()))
        let outLength = max(1, Int((Double(visible) * scale).rounded()))
        let size = axis == .vertical ? (w: outCross, h: outLength) : (w: outLength, h: outCross)
        guard let context = makeContext(width: size.w, height: size.h) else { return nil }
        context.interpolationQuality = .medium
        let unit = Double(outLength) / Double(visible)

        /// Draws `count` lines starting at `start` lines into the visible window.
        func place(_ image: CGImage, start: Int, count: Int) {
            let rect: CGRect
            if axis == .vertical {
                rect = CGRect(x: 0, y: Double(outLength) - Double(start + count) * unit, width: Double(outCross), height: Double(count) * unit)
            } else {
                rect = CGRect(x: Double(start) * unit, y: 0, width: Double(count) * unit, height: Double(outCross))
            }
            context.draw(image, in: rect)
        }

        let footerShown = min(footerLines, visible)
        let documentShown = visible - footerShown
        if documentShown > 0 {
            canvas.withImage(lines: (documentEnd - documentShown)..<documentEnd, colorSpace: colorSpace) { image in
                place(image, start: 0, count: documentShown)
            }
        }
        if footerShown > 0 {
            Self.withImage(of: tail, colorSpace: colorSpace) { image in
                let crop = axis == .vertical
                    ? CGRect(x: 0, y: n - footerShown, width: width, height: footerShown)
                    : CGRect(x: n - footerShown, y: 0, width: footerShown, height: height)
                if let part = image.cropping(to: crop) {
                    place(part, start: documentShown, count: footerShown)
                }
            }
        }
        return context.makeImage()
    }

    /// The stitched image. The stitcher is spent afterwards.
    func finish() -> CGImage? {
        defer {
            anchor = nil
            tail = nil
            canvas = nil
            documentBlank = []
        }
        guard let canvas, let tail, axis != nil else {
            guard let frame = anchor ?? tail else { return nil }
            guard let data = CFDataCreate(nil, frame.pixels, frame.width * frame.height * 4),
                  let provider = CGDataProvider(data: data) else { return nil }
            return CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: colorSpace, bitmapInfo: Self.bitmapInfo, provider: provider, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent
            )
        }
        let n = lineCount
        canvas.write(tail, lines: tailOffset..<n, at: documentEnd)
        return canvas.makeImage(length: documentEnd + n - tailOffset, colorSpace: colorSpace)
    }

    // MARK: Pixels

    static let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)

    private func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        )
    }

    /// A CGImage over a frame's pixels, valid only inside `body`.
    private static func withImage(of frame: Frame, colorSpace: CGColorSpace, _ body: (CGImage) -> Void) {
        frame.pixels.withUnsafeBytes { raw in
            guard let base = raw.baseAddress,
                  let provider = CGDataProvider(dataInfo: nil, data: base, size: frame.width * frame.height * 4, releaseData: { _, _, _ in }),
                  let image = CGImage(
                    width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: frame.width * 4, space: colorSpace, bitmapInfo: bitmapInfo, provider: provider,
                    decode: nil, shouldInterpolate: true, intent: .defaultIntent
                  ) else { return }
            body(image)
        }
    }

    /// The document's pixels: one block of memory for `capacity` lines, so appending never copies
    /// what is already there. Pages that are never written are never touched, so the reserve costs
    /// address space, not memory. `makeImage` hands the memory to the image it returns.
    private final class Canvas {
        let axis: Axis
        /// Pixels across the scroll axis.
        let cross: Int
        /// Lines along the scroll axis.
        let capacity: Int
        let bytesPerRow: Int
        let memory: UnsafeMutableRawPointer
        private var ownsMemory = true

        init?(axis: Axis, cross: Int, capacity: Int) {
            guard cross > 0, capacity > 0 else { return nil }
            let bytesPerRow = axis == .vertical ? cross * 4 : capacity * 4
            let rows = axis == .vertical ? capacity : cross
            let (size, overflow) = bytesPerRow.multipliedReportingOverflow(by: rows)
            guard !overflow, let memory = malloc(size) else { return nil }
            self.axis = axis
            self.cross = cross
            self.capacity = capacity
            self.bytesPerRow = bytesPerRow
            self.memory = memory
        }

        deinit {
            if ownsMemory { free(memory) }
        }

        /// Copies lines of a frame to document lines starting at `position`.
        func write(_ frame: Frame, lines: Range<Int>, at position: Int) {
            guard !lines.isEmpty, position >= 0, position + lines.count <= capacity else { return }
            let frameRowBytes = frame.width * 4
            frame.pixels.withUnsafeBytes { raw in
                guard let source = raw.baseAddress else { return }
                switch axis {
                case .vertical:
                    memcpy(memory + position * bytesPerRow, source + lines.lowerBound * frameRowBytes, lines.count * frameRowBytes)
                case .horizontal:
                    for y in 0..<min(frame.height, cross) {
                        memcpy(memory + y * bytesPerRow + position * 4, source + y * frameRowBytes + lines.lowerBound * 4, lines.count * 4)
                    }
                }
            }
        }

        /// A CGImage over some document lines, valid only inside `body` and until the next write.
        func withImage(lines: Range<Int>, colorSpace: CGColorSpace, _ body: (CGImage) -> Void) {
            guard !lines.isEmpty else { return }
            let start = memory + (axis == .vertical ? lines.lowerBound * bytesPerRow : lines.lowerBound * 4)
            let width = axis == .vertical ? cross : lines.count
            let height = axis == .vertical ? lines.count : cross
            let size = (height - 1) * bytesPerRow + width * 4
            guard let provider = CGDataProvider(dataInfo: nil, data: start, size: size, releaseData: { _, _, _ in }),
                  let image = CGImage(
                    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                    space: colorSpace, bitmapInfo: ScrollStitcher.bitmapInfo, provider: provider, decode: nil,
                    shouldInterpolate: true, intent: .defaultIntent
                  ) else { return }
            body(image)
        }

        /// The first `length` lines as an image that owns the memory from now on.
        func makeImage(length: Int, colorSpace: CGColorSpace) -> CGImage? {
            guard ownsMemory, length > 0, length <= capacity else { return nil }
            var rowBytes = bytesPerRow
            if axis == .horizontal {
                // Pack the rows tightly; each row moves to an earlier place, so nothing unread is overwritten.
                let packed = length * 4
                if packed < bytesPerRow {
                    for y in 1..<max(1, cross) {
                        memmove(memory + y * packed, memory + y * bytesPerRow, packed)
                    }
                    rowBytes = packed
                }
            }
            let width = axis == .vertical ? cross : length
            let height = axis == .vertical ? length : cross
            guard let provider = CGDataProvider(
                dataInfo: nil, data: memory, size: rowBytes * height,
                releaseData: { _, data, _ in free(UnsafeMutableRawPointer(mutating: data)) }
            ) else { return nil }
            ownsMemory = false
            return CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
                space: colorSpace, bitmapInfo: ScrollStitcher.bitmapInfo, provider: provider, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent
            )
        }
    }
}
