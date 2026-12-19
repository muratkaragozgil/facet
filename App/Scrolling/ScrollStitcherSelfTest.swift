import CoreGraphics
import Foundation

/// Checks `ScrollStitcher` on synthetic pages: a tall page with text-like lines, image-like
/// blocks, tables, lists, rules and blank stretches is cut into frames the way a scrolling window
/// shows it (a sticky header and footer, irregular scroll steps, pauses, scrolling back), the
/// frames are stitched, and the result is compared with the page.
///
/// No AppKit: it compiles on its own with the stitcher files, and `run()` can also be called from
/// a debug menu.
enum ScrollStitcherSelfTest {
    struct CaseResult: CustomStringConvertible {
        let name: String
        let passed: Bool
        let detail: String

        var description: String { "\(passed ? "PASS" : "FAIL")  \(name)\n      \(detail)" }
    }

    /// Receives the stitcher's per-frame log lines, prefixed with the frame's position.
    static var log: ((String) -> Void)?

    static func run() -> [CaseResult] {
        [
            verticalIrregular(),
            verticalScrollingBack(),
            verticalOverlayScrollBar(),
            verticalRenderingNoise(),
            verticalElasticOverscroll(),
            verticalLongBlankStretch(),
            verticalFastAutoScroll(),
            horizontal(),
            noMovement(),
        ]
    }

    /// One line per case, then a summary.
    static func report() -> String {
        let results = run()
        let failed = results.filter { !$0.passed }.count
        return results.map(\.description).joined(separator: "\n")
            + "\n\(results.count - failed) of \(results.count) passed"
    }

    // MARK: Cases

    private static let layout = Layout(width: 420, header: 48, viewport: 320, footer: 36)

    private static func verticalIrregular() -> CaseResult {
        var random = Random(seed: 1)
        let page = makePage(width: layout.width, height: 2600, random: &random)
        var positions = [0, 0, 0]
        var position = 0
        let last = page.height - layout.viewport
        while position < last {
            position = min(last, position + random.int(12...110))
            positions.append(position)
            if random.int(0...5) == 0 { positions.append(position) }
        }
        return check("Vertical: irregular steps, pauses, sticky header and footer", page: page, positions: positions)
    }

    private static func verticalScrollingBack() -> CaseResult {
        var random = Random(seed: 2)
        let page = makePage(width: layout.width, height: 3000, random: &random)
        var positions = [0]
        var position = 0
        let last = page.height - layout.viewport
        while position < last {
            if random.int(0...6) == 0 {
                // Back up a little, then carry on.
                let back = random.int(20...140)
                position = max(0, position - back)
                positions.append(position)
                position = max(0, position - random.int(0...60))
                positions.append(position)
            }
            position = min(last, position + random.int(10...120))
            positions.append(position)
        }
        return check("Vertical: scrolling back up and down again", page: page, positions: positions)
    }

    private static func verticalOverlayScrollBar() -> CaseResult {
        var random = Random(seed: 3)
        let page = makePage(width: layout.width, height: 2400, random: &random)
        var positions = [0]
        var position = 0
        let last = page.height - layout.viewport
        while position < last {
            position = min(last, position + random.int(15...90))
            positions.append(position)
        }
        // The thumb moves in every frame, so the right edge can't match the page; the rest must.
        return check("Vertical: overlay scroll bar at the right edge", page: page, positions: positions,
                     scrollBar: true, ignoreRightColumns: 16)
    }

    private static func verticalRenderingNoise() -> CaseResult {
        var random = Random(seed: 4)
        let page = makePage(width: layout.width, height: 2200, random: &random)
        var positions = [0, 0]
        var position = 0
        let last = page.height - layout.viewport
        while position < last {
            position = min(last, position + random.int(15...100))
            positions.append(position)
        }
        // ±2 per channel on every pixel of every frame: no row hash ever repeats.
        return check("Vertical: rendering noise on every pixel (profile matching)", page: page, positions: positions,
                     noise: 2, tolerance: 2)
    }

    private static func verticalElasticOverscroll() -> CaseResult {
        var random = Random(seed: 5)
        let page = makePage(width: layout.width, height: 2000, random: &random)
        var positions = [0]
        var position = 0
        let last = page.height - layout.viewport
        while position < last {
            position = min(last, position + random.int(20...100))
            positions.append(position)
        }
        // Past the end the page shows its background, then bounces back.
        positions += [last + 24, last + 52, last + 61, last + 40, last + 15, last + 3, last]
        return check("Vertical: elastic overscroll at the end bounces back", page: page, positions: positions)
    }

    private static func verticalLongBlankStretch() -> CaseResult {
        var random = Random(seed: 6)
        var page = makePage(width: layout.width, height: 2600, random: &random)
        // A blank stretch taller than the viewport can't be measured; it may come out shorter, but
        // nothing textured may be lost, repeated or reordered.
        page.fill(x: 0, y: 1000, width: page.width, height: 560, color: Bitmap.white)
        var positions = [0]
        var position = 0
        let last = page.height - layout.viewport
        while position < last {
            position = min(last, position + random.int(12...60))
            positions.append(position)
        }
        return check("Vertical: blank stretch taller than the viewport", page: page, positions: positions,
                     ignoreBlankRows: true)
    }

    private static func verticalFastAutoScroll() -> CaseResult {
        var random = Random(seed: 7)
        let page = makePage(width: layout.width, height: 6000, random: &random)
        // Steady steps of a third of the viewport, like auto-scroll on a busy machine.
        let positions = Array(stride(from: 0, to: page.height - layout.viewport, by: 107)) + [page.height - layout.viewport]
        return check("Vertical: steady large steps (auto-scroll)", page: page, positions: positions)
    }

    private static func horizontal() -> CaseResult {
        var random = Random(seed: 8)
        let page = makePage(width: layout.width, height: 2400, random: &random)
        var positions = [0, 0]
        var position = 0
        let last = page.height - layout.viewport
        while position < last {
            if random.int(0...7) == 0 {
                position = max(0, position - random.int(20...90))
                positions.append(position)
            }
            position = min(last, position + random.int(12...110))
            positions.append(position)
        }
        // The same page turned on its side: a static column at the left and right, scrolling right.
        return check("Horizontal: irregular steps, static side columns, scrolling back", page: page, positions: positions,
                     transposed: true)
    }

    private static func noMovement() -> CaseResult {
        var random = Random(seed: 9)
        let page = makePage(width: layout.width, height: 1200, random: &random)
        return check("No movement: the result is the frame itself", page: page, positions: [200, 200, 200, 200])
    }

    // MARK: Running a case

    private struct Layout {
        var width: Int
        var header: Int
        var viewport: Int
        var footer: Int
        var height: Int { header + viewport + footer }
    }

    private static func check(
        _ name: String, page: Bitmap, positions: [Int], noise: Int = 0, tolerance: Int = 0,
        scrollBar: Bool = false, ignoreRightColumns: Int = 0, ignoreBlankRows: Bool = false, transposed: Bool = false
    ) -> CaseResult {
        var random = Random(seed: UInt64(positions.count) &* 7919)
        let header = makeBar(width: layout.width, height: layout.header, dark: true, random: &random)
        let footer = makeBar(width: layout.width, height: layout.footer, dark: false, random: &random)

        var frames: [Bitmap] = []
        for position in positions {
            var frame = makeFrame(page: page, position: position, header: header, footer: footer, scrollBar: scrollBar)
            if noise > 0 { frame.addNoise(noise, random: &random) }
            frames.append(transposed ? frame.transposed() : frame)
        }
        guard let first = frames.first else { return CaseResult(name: name, passed: false, detail: "no frames") }

        let stitcher = ScrollStitcher(width: first.width, height: first.height)
        var current = 0
        if let log { stitcher.log = { log("[\(name.prefix(24))] page \(current): \($0)") } }
        var moved = 0
        var unchanged = 0
        var unmatched = 0
        let start = Date()
        for (index, frame) in frames.enumerated() {
            current = positions[index]
            guard let input = ScrollStitcher.Frame(width: frame.width, height: frame.height, pixels: frame.bytes) else {
                return CaseResult(name: name, passed: false, detail: "couldn't make a frame")
            }
            switch stitcher.add(input) {
            case .moved: moved += 1
            case .unchanged, .started: unchanged += 1
            case .unmatched: unmatched += 1
            case .limitReached, .rejected: return CaseResult(name: name, passed: false, detail: "frame refused")
            }
        }
        let size = stitcher.resultSize
        let preview = stitcher.makePreview(maxWidth: 300, maxHeight: 520)
        guard let image = stitcher.finish(), let result = Bitmap(image: image) else {
            return CaseResult(name: name, passed: false, detail: "no result image")
        }
        let milliseconds = Int(Date().timeIntervalSince(start) * 1000)

        // What a perfect stitch gives: the header, the page down to the furthest point shown, the footer.
        let end = min(page.height, positions.map { $0 + layout.viewport }.max() ?? 0)
        let isStill = Set(positions).count == 1
        var expected: Bitmap
        if isStill {
            expected = makeFrame(page: page, position: positions[0], header: header, footer: footer, scrollBar: scrollBar)
        } else {
            expected = Bitmap(width: layout.width, height: layout.header + end + layout.footer, fill: 0)
            expected.paste(header, y: 0)
            expected.paste(page, rows: 0..<end, y: layout.header)
            expected.paste(footer, y: layout.header + end)
        }
        if transposed { expected = expected.transposed() }

        var summary = "\(frames.count) frames (\(moved) moved, \(unchanged) still, \(unmatched) unmatched), "
            + "\(result.width)×\(result.height) px, expected \(expected.width)×\(expected.height), \(milliseconds) ms"
        if preview == nil { summary += ", no preview" }
        let sizeMatches = size.width == result.width && size.height == result.height

        if ignoreBlankRows {
            let got = result.removingBlankRows()
            let want = expected.removingBlankRows()
            let same = got.width == want.width && got.height == want.height && got.differences(from: want, tolerance: tolerance) == 0
            return CaseResult(name: name, passed: same && sizeMatches && preview != nil,
                              detail: summary + ", \(want.height) textured rows, " + (same ? "all in order" : "MISMATCH"))
        }
        guard result.width == expected.width, result.height == expected.height else {
            return CaseResult(name: name, passed: false, detail: summary + ", WRONG SIZE")
        }
        let ignore = transposed ? (columns: 0, rows: ignoreRightColumns) : (columns: ignoreRightColumns, rows: 0)
        let wrong = result.differences(from: expected, tolerance: tolerance, ignoringRightColumns: ignore.columns, bottomRows: ignore.rows)
        return CaseResult(
            name: name, passed: wrong == 0 && sizeMatches && preview != nil,
            detail: summary + (wrong == 0 ? ", pixels match" : ", \(wrong) PIXELS DIFFER") + (tolerance > 0 ? " (±\(tolerance))" : "")
        )
    }

    /// What the window shows with the page scrolled to `position`.
    private static func makeFrame(page: Bitmap, position: Int, header: Bitmap, footer: Bitmap, scrollBar: Bool) -> Bitmap {
        var frame = Bitmap(width: layout.width, height: layout.height, fill: Bitmap.white)
        frame.paste(header, y: 0)
        for row in 0..<layout.viewport {
            let source = position + row
            // Beyond the page (elastic overscroll) the background shows.
            if source >= 0 && source < page.height {
                frame.paste(page, rows: source..<(source + 1), y: layout.header + row)
            }
        }
        frame.paste(footer, y: layout.header + layout.viewport)
        if scrollBar {
            let track = layout.viewport - 8
            let thumb = max(24, track * layout.viewport / page.height)
            let top = layout.header + 4 + (track - thumb) * max(0, position) / max(1, page.height - layout.viewport)
            frame.fill(x: layout.width - 10, y: top, width: 6, height: thumb, color: Bitmap.rgb(120, 120, 124))
        }
        return frame
    }

    // MARK: Synthetic content

    /// A page: paragraphs of text-like lines, image-like blocks, a table with identical row
    /// frames, a list with identical bullets, rules and blank stretches.
    private static func makePage(width: Int, height: Int, random: inout Random) -> Bitmap {
        var page = Bitmap(width: width, height: height, fill: Bitmap.white)
        var y = 14
        while y < height - 24 {
            switch random.int(0...11) {
            case 0...4:
                for _ in 0..<random.int(2...7) where y < height - 24 {
                    drawTextLine(&page, x: 16, y: y, endX: width - random.int(20...140), random: &random)
                    y += 17
                }
                y += random.int(6...30)
            case 5, 6:
                let blockHeight = min(random.int(40...150), height - 24 - y)
                if blockHeight > 4 {
                    drawBlock(&page, x: random.int(10...60), y: y, width: width - random.int(80...160), height: blockHeight, random: &random)
                }
                y += blockHeight + random.int(8...28)
            case 7:
                // A table: identical row frames, different text in each.
                let rowHeight = 26
                for _ in 0..<random.int(3...6) where y + rowHeight < height - 24 {
                    page.fill(x: 12, y: y, width: width - 24, height: 1, color: Bitmap.rgb(205, 207, 212))
                    page.fill(x: 12, y: y, width: 1, height: rowHeight, color: Bitmap.rgb(205, 207, 212))
                    page.fill(x: width / 2, y: y, width: 1, height: rowHeight, color: Bitmap.rgb(205, 207, 212))
                    page.fill(x: width - 13, y: y, width: 1, height: rowHeight, color: Bitmap.rgb(205, 207, 212))
                    drawTextLine(&page, x: 20, y: y + 8, endX: width / 2 - random.int(10...80), random: &random)
                    drawTextLine(&page, x: width / 2 + 8, y: y + 8, endX: width - random.int(20...90), random: &random)
                    y += rowHeight
                }
                page.fill(x: 12, y: y, width: width - 24, height: 1, color: Bitmap.rgb(205, 207, 212))
                y += random.int(14...30)
            case 8:
                // A list: the same bullet on every item.
                for _ in 0..<random.int(3...6) where y < height - 24 {
                    page.fill(x: 18, y: y + 4, width: 5, height: 5, color: Bitmap.rgb(124, 58, 237))
                    drawTextLine(&page, x: 30, y: y, endX: width - random.int(30...160), random: &random)
                    y += 18
                }
                y += random.int(8...24)
            case 9:
                page.fill(x: 14, y: y, width: width - 28, height: random.int(1...2), color: Bitmap.rgb(220, 222, 226))
                y += random.int(12...30)
            default:
                y += random.int(30...160)
            }
        }
        return page
    }

    /// Glyph-like ink: words of columns with random vertical extents, so every row differs.
    private static func drawTextLine(_ page: inout Bitmap, x startX: Int, y: Int, endX: Int, random: inout Random) {
        var x = startX
        while x < endX {
            let wordEnd = min(endX, x + random.int(6...42))
            while x < wordEnd {
                if random.int(0...3) != 0 {
                    let top = random.int(0...4)
                    let bottom = random.int(7...11)
                    let shade = random.int(24...96)
                    for row in (y + top)..<(y + bottom) {
                        page[x, row] = Bitmap.rgb(shade, shade, min(255, shade + 10))
                    }
                }
                x += 1
            }
            x += random.int(4...7)
        }
    }

    /// An image-like block: colored, textured, with a border.
    private static func drawBlock(_ page: inout Bitmap, x: Int, y: Int, width: Int, height: Int, random: inout Random) {
        let r = random.int(40...220), g = random.int(40...220), b = random.int(40...220)
        let fx = random.int(1...5), fy = random.int(1...5)
        for row in y..<(y + height) {
            let jitter = random.int(0...15)
            for column in x..<(x + width) {
                let v = ((column * fx + row * fy + jitter) % 48) - 24
                page[column, row] = Bitmap.rgb(clamp(r + v), clamp(g + v / 2), clamp(b - v))
            }
        }
        let border = Bitmap.rgb(clamp(r - 60), clamp(g - 60), clamp(b - 60))
        page.fill(x: x, y: y, width: width, height: 1, color: border)
        page.fill(x: x, y: y + height - 1, width: width, height: 1, color: border)
        page.fill(x: x, y: y, width: 1, height: height, color: border)
        page.fill(x: x + width - 1, y: y, width: 1, height: height, color: border)
    }

    /// A toolbar-like bar (dark with light text) or a status bar (light with dark text).
    private static func makeBar(width: Int, height: Int, dark: Bool, random: inout Random) -> Bitmap {
        var bar = Bitmap(width: width, height: height, fill: dark ? Bitmap.rgb(44, 47, 54) : Bitmap.rgb(236, 237, 239))
        var text = Bitmap(width: width, height: height, fill: Bitmap.white)
        drawTextLine(&text, x: 14, y: (height - 11) / 2, endX: width * 2 / 3, random: &random)
        for y in 0..<height {
            for x in 0..<width where text[x, y] != Bitmap.white {
                bar[x, y] = dark ? Bitmap.rgb(235, 236, 240) : Bitmap.rgb(50, 52, 58)
            }
        }
        bar.fill(x: 0, y: dark ? height - 1 : 0, width: width, height: 1, color: Bitmap.rgb(150, 152, 158))
        return bar
    }

    private static func clamp(_ value: Int) -> Int { min(255, max(0, value)) }

    // MARK: Helpers

    /// SplitMix64: the same pages on every run.
    struct Random {
        private var state: UInt64

        init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func int(_ range: ClosedRange<Int>) -> Int {
            range.lowerBound + Int(next() % UInt64(range.count))
        }
    }

    /// 32-bit pixels, 0xAARRGGBB, which is BGRA in memory.
    struct Bitmap {
        let width: Int
        let height: Int
        var pixels: [UInt32]

        static let white = rgb(255, 255, 255)

        static func rgb(_ r: Int, _ g: Int, _ b: Int) -> UInt32 {
            0xFF00_0000 | UInt32(r) << 16 | UInt32(g) << 8 | UInt32(b)
        }

        init(width: Int, height: Int, fill: UInt32) {
            self.width = width
            self.height = height
            pixels = [UInt32](repeating: fill, count: width * height)
        }

        /// The pixels of a 32-bit BGRA image (as the stitcher makes them).
        init?(image: CGImage) {
            guard image.bitsPerPixel == 32, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
            self.init(width: image.width, height: image.height, fill: 0)
            let raw = UnsafeRawPointer(bytes)
            for y in 0..<height {
                for x in 0..<width {
                    pixels[y * width + x] = raw.loadUnaligned(fromByteOffset: y * image.bytesPerRow + x * 4, as: UInt32.self)
                }
            }
        }

        subscript(x: Int, y: Int) -> UInt32 {
            get { pixels[y * width + x] }
            set { pixels[y * width + x] = newValue }
        }

        var bytes: [UInt8] { pixels.withUnsafeBytes { Array($0) } }

        mutating func fill(x: Int, y: Int, width w: Int, height h: Int, color: UInt32) {
            for row in max(0, y)..<min(height, y + h) {
                for column in max(0, x)..<min(width, x + w) { self[column, row] = color }
            }
        }

        /// Copies `rows` of `other` (or all of it) to row `y`.
        mutating func paste(_ other: Bitmap, rows: Range<Int>? = nil, y: Int) {
            let range = rows ?? 0..<other.height
            for (offset, row) in range.enumerated() where y + offset < height {
                let target = (y + offset) * width
                let source = row * other.width
                for x in 0..<min(width, other.width) { pixels[target + x] = other.pixels[source + x] }
            }
        }

        mutating func addNoise(_ amount: Int, random: inout Random) {
            for i in pixels.indices {
                let p = pixels[i]
                var out: UInt32 = 0xFF00_0000
                for shift in [0, 8, 16] {
                    let channel = Int((p >> UInt32(shift)) & 0xFF) + random.int(-amount...amount)
                    out |= UInt32(min(255, max(0, channel))) << UInt32(shift)
                }
                pixels[i] = out
            }
        }

        func transposed() -> Bitmap {
            var out = Bitmap(width: height, height: width, fill: 0)
            for y in 0..<height {
                for x in 0..<width { out[y, x] = self[x, y] }
            }
            return out
        }

        /// The same image without its rows of one color.
        func removingBlankRows() -> Bitmap {
            var kept: [UInt32] = []
            var rows = 0
            for y in 0..<height {
                let row = pixels[(y * width)..<((y + 1) * width)]
                let first = row.first.map { $0 & 0xFFFFFF }
                if row.allSatisfy({ $0 & 0xFFFFFF == first }) { continue }
                kept += row
                rows += 1
            }
            var out = Bitmap(width: width, height: rows, fill: 0)
            out.pixels = kept
            return out
        }

        /// Pixels whose color differs by more than `tolerance` in some channel (alpha ignored).
        func differences(from other: Bitmap, tolerance: Int, ignoringRightColumns: Int = 0, bottomRows: Int = 0) -> Int {
            var count = 0
            for y in 0..<min(height, other.height - bottomRows) {
                for x in 0..<min(width, other.width - ignoringRightColumns) {
                    let a = self[x, y], b = other[x, y]
                    if a & 0xFFFFFF == b & 0xFFFFFF { continue }
                    for shift in [0, 8, 16] where abs(Int((a >> UInt32(shift)) & 0xFF) - Int((b >> UInt32(shift)) & 0xFF)) > tolerance {
                        count += 1
                        break
                    }
                }
            }
            return count
        }
    }
}
