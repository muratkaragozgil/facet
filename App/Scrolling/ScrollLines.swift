import Foundation

/// Signatures of the lines of one frame along one axis: its rows for vertical scrolling, its
/// columns for horizontal scrolling. Each line is summarized over a central band that leaves out
/// the frame's edges, where overlay scroll bars come and go while scrolling.
///
/// Frames are 32-bit BGRA (what ScreenCaptureKit delivers), rows packed.
struct ScrollLines {
    /// Number of lines.
    let count: Int
    /// Values per line in `profiles`.
    let segments: Int
    /// Hash of the line's pixels with the 3 low bits of each channel dropped, so tiny rendering
    /// differences don't change it.
    let hashes: [UInt64]
    /// Lines of one flat color (brightness within a few levels across the band). They match
    /// anywhere, so they are no evidence of where the content went.
    let blank: [Bool]
    /// Mean brightness of each segment of each line, `count * segments` values. Brightness is
    /// `b + 2g + r` (0...1020, four times the usual 0...255 scale).
    let profiles: [UInt16]

    /// Brightness range (in profile units) up to which a line counts as blank: 6 levels of 255.
    static let blankRange: UInt32 = 24

    /// The part of a line used for signatures: `leading` and `trailing` pixels are left out, unless
    /// that leaves too little, then the central 80%.
    static func band(length: Int, leading: Int, trailing: Int) -> Range<Int> {
        let start = max(0, leading)
        let end = length - max(0, trailing)
        if end - start >= max(16, length / 3) { return start..<end }
        let margin = length / 10
        return length - 2 * margin >= 1 ? margin..<(length - margin) : 0..<length
    }

    // MARK: Computing

    /// Signatures of every row, over the columns in `band(width, leading, trailing)`.
    static func rows(
        bgra pixels: UnsafeRawBufferPointer, width: Int, height: Int,
        leadingInset: Int, trailingInset: Int, segments wanted: Int
    ) -> ScrollLines {
        let columns = band(length: width, leading: leadingInset, trailing: trailingInset)
        let segments = max(1, min(wanted, columns.count))
        var bounds = [Int](repeating: 0, count: segments + 1)
        for i in 0...segments { bounds[i] = columns.lowerBound + columns.count * i / segments }

        var hashes = [UInt64](repeating: 0, count: height)
        var blank = [Bool](repeating: false, count: height)
        var profiles = [UInt16](repeating: 0, count: height * segments)
        guard let raw = pixels.baseAddress, pixels.count >= width * height * 4 else {
            return ScrollLines(count: height, segments: segments, hashes: hashes, blank: blank, profiles: profiles)
        }
        let base = raw.assumingMemoryBound(to: UInt32.self)

        hashes.withUnsafeMutableBufferPointer { hashOut in
            blank.withUnsafeMutableBufferPointer { blankOut in
                profiles.withUnsafeMutableBufferPointer { profileOut in
                    bounds.withUnsafeBufferPointer { bound in
                        for y in 0..<height {
                            let row = base + y * width
                            var hash: UInt64 = 0xCBF2_9CE4_8422_2325
                            var low: UInt32 = 1020
                            var high: UInt32 = 0
                            for s in 0..<segments {
                                let start = bound[s]
                                let end = bound[s + 1]
                                var sum: UInt32 = 0
                                var x = start
                                while x < end {
                                    let p = row[x]
                                    hash = (hash ^ UInt64((p >> 3) & 0x1F1F1F)) &* 0x0000_0100_0000_01B3
                                    let luma = (p & 0xFF) &+ ((p >> 7) & 0x1FE) &+ ((p >> 16) & 0xFF)
                                    sum &+= luma
                                    if luma < low { low = luma }
                                    if luma > high { high = luma }
                                    x += 1
                                }
                                let n = UInt32(end - start)
                                profileOut[y * segments + s] = n > 0 ? UInt16((sum + n / 2) / n) : 0
                            }
                            hashOut[y] = hash
                            blankOut[y] = high &- low <= blankRange || high < low
                        }
                    }
                }
            }
        }
        return ScrollLines(count: height, segments: segments, hashes: hashes, blank: blank, profiles: profiles)
    }

    /// Signatures of every column, over the rows in `band(height, leading, trailing)`.
    static func columns(
        bgra pixels: UnsafeRawBufferPointer, width: Int, height: Int,
        leadingInset: Int, trailingInset: Int, segments wanted: Int
    ) -> ScrollLines {
        let rows = band(length: height, leading: leadingInset, trailing: trailingInset)
        let segments = max(1, min(wanted, rows.count))
        var bounds = [Int](repeating: 0, count: segments + 1)
        for i in 0...segments { bounds[i] = rows.lowerBound + rows.count * i / segments }

        var hashes = [UInt64](repeating: 0xCBF2_9CE4_8422_2325, count: width)
        var low = [UInt32](repeating: 1020, count: width)
        var high = [UInt32](repeating: 0, count: width)
        // Segment-major while summing (contiguous in x), transposed into `profiles` at the end.
        var sums = [UInt32](repeating: 0, count: segments * width)
        var blank = [Bool](repeating: false, count: width)
        var profiles = [UInt16](repeating: 0, count: width * segments)
        guard let raw = pixels.baseAddress, pixels.count >= width * height * 4 else {
            return ScrollLines(count: width, segments: segments, hashes: hashes, blank: blank, profiles: profiles)
        }
        let base = raw.assumingMemoryBound(to: UInt32.self)

        hashes.withUnsafeMutableBufferPointer { hash in
            low.withUnsafeMutableBufferPointer { low in
                high.withUnsafeMutableBufferPointer { high in
                    sums.withUnsafeMutableBufferPointer { sums in
                        for s in 0..<segments {
                            let segmentSums = sums.baseAddress! + s * width
                            for y in bounds[s]..<bounds[s + 1] {
                                let row = base + y * width
                                for x in 0..<width {
                                    let p = row[x]
                                    hash[x] = (hash[x] ^ UInt64((p >> 3) & 0x1F1F1F)) &* 0x0000_0100_0000_01B3
                                    let luma = (p & 0xFF) &+ ((p >> 7) & 0x1FE) &+ ((p >> 16) & 0xFF)
                                    segmentSums[x] &+= luma
                                    if luma < low[x] { low[x] = luma }
                                    if luma > high[x] { high[x] = luma }
                                }
                            }
                        }
                    }
                }
            }
        }
        for x in 0..<width {
            blank[x] = high[x] &- low[x] <= blankRange || high[x] < low[x]
            for s in 0..<segments {
                let n = UInt32(bounds[s + 1] - bounds[s])
                profiles[x * segments + s] = n > 0 ? UInt16((sums[s * width + x] + n / 2) / n) : 0
            }
        }
        return ScrollLines(count: width, segments: segments, hashes: hashes, blank: blank, profiles: profiles)
    }

    // MARK: Comparing

    /// Whether line `y` here looks like line `other` of `lines`: the same hash, or brightness
    /// profiles within about 2 levels on average and 6 levels in every segment.
    @inline(__always)
    func isClose(_ y: Int, to lines: ScrollLines, _ other: Int) -> Bool {
        if hashes[y] == lines.hashes[other] { return true }
        return profileDistance(y, to: lines, other, limit: 8 * segments, segmentLimit: 24) != nil
    }

    /// Sum of absolute profile differences between two lines, or nil once it passes `limit` or a
    /// single segment differs by more than `segmentLimit`.
    @inline(__always)
    func profileDistance(_ y: Int, to lines: ScrollLines, _ other: Int, limit: Int, segmentLimit: Int) -> Int? {
        guard segments == lines.segments else { return nil }
        let k = segments
        return profiles.withUnsafeBufferPointer { mine in
            lines.profiles.withUnsafeBufferPointer { theirs in
                let a = mine.baseAddress! + y * k
                let b = theirs.baseAddress! + other * k
                var sum = 0
                for i in 0..<k {
                    let difference = abs(Int(a[i]) - Int(b[i]))
                    if difference > segmentLimit { return nil }
                    sum += difference
                    if sum > limit { return nil }
                }
                return sum
            }
        }
    }
}
