import Foundation

/// Works out how far the content moved between two frames, from their line signatures
/// (`ScrollLines`). Pure functions; the stitcher keeps the state.
///
/// Line `y` of the new frame is compared with line `y + shift` of the old one. Lines that are the
/// same at the same place in both frames are static (sticky headers, footers, toolbars) and say
/// nothing about the movement, so the search runs on the zone between the static edges:
/// 1. Lines with equal hashes vote for a shift. Blank lines and lines repeated more than a few
///    times don't vote: they match in too many places.
/// 2. The best-voted shifts are verified over the whole overlap; the shift must explain nearly
///    every line, textured ones in particular.
/// 3. If no hash votes hold up (rendering noise), brightness profiles are compared at every shift.
/// 4. If the frames are mostly blank, the smallest shift that explains every line is taken, so a
///    long blank stretch doesn't lose track (it may come out shorter than it was).
enum ScrollLineMatcher {
    static var trace: ((String) -> Void)?
    /// A confident movement.
    struct Match {
        /// Line `y` of the new frame shows what line `y + shift` of the old frame showed. Positive
        /// when scrolling towards the end (down or right).
        var shift: Int
        /// Textured lines of the overlap that matched exactly.
        var exact = 0
        /// Textured lines of the overlap that matched, exactly or closely.
        var textured = 0
        /// Inferred from blank areas rather than matched on content.
        var guessed = false
        /// Lines at the end that stayed in place (allowing a couple of changed lines in between).
        var staticRun = 0
        /// Lines at the end that stayed in place or don't follow the movement: the most the footer
        /// can be.
        var footerRun = 0
        /// Whether the static lines beyond the current footer include a textured one.
        var staticRunHasTexture = false
    }

    enum Comparison {
        /// Nothing changed outside the footer.
        case same
        /// Every line looks like its old self, closely but not exactly.
        case nearlySame
        case moved(Match)
        /// Something changed that no movement explains. `inPlace` when most of the content stayed
        /// where it was (an animation, a blinking caret), so it wasn't a scroll.
        case unmatched(inPlace: Bool)
    }

    /// Compares a new frame's lines with an old frame's. `footer` is the session's footer length
    /// (lines at the end that never scroll); `previousShift` breaks ties for repetitive content;
    /// `allowGuess` permits step 4.
    static func compare(
        _ new: ScrollLines, to old: ScrollLines, footer: Int, previousShift: Int?, allowGuess: Bool
    ) -> Comparison {
        let n = new.count
        guard n == old.count, n >= 8, new.segments == old.segments else { return .unmatched(inPlace: false) }
        let contentEnd = n - min(max(0, footer), n)

        var strict = [Bool](repeating: false, count: n)
        var loose = [Bool](repeating: false, count: n)
        var changed = false
        for y in 0..<n {
            let same = new.hashes[y] == old.hashes[y]
            strict[y] = same
            loose[y] = same || new.isClose(y, to: old, y)
            if !same && y < contentEnd { changed = true }
        }
        if !changed { return .same }

        // The zone between the lines that stayed in place at both edges.
        var lo = 0
        while lo < contentEnd && loose[lo] { lo += 1 }
        var hi = contentEnd
        while hi > lo && loose[hi - 1] { hi -= 1 }
        if hi <= lo { return .nearlySame }

        var best: Match?
        for shift in voteForShifts(new, old, strict: strict, lo: lo, hi: hi, count: 4) {
            guard let match = verify(new, old, strict: strict, shift: shift, lo: lo, hi: hi) else { continue }
            if best == nil || isBetter(match, than: best!, previousShift: previousShift) { best = match }
        }
        if best == nil {
            best = searchProfiles(new, old, strict: strict, lo: lo, hi: hi)
        }
        if best == nil, allowGuess {
            best = guessFromBlankAreas(new, old, strict: strict, loose: loose, lo: lo, hi: hi, contentEnd: contentEnd)
        }
        trace?("zone \(lo)..<\(hi) contentEnd=\(contentEnd) best=\(String(describing: best))")
        if var match = best {
            addFooterEvidence(&match, new: new, old: old, loose: loose, footer: footer)
            return .moved(match)
        }

        var textured = 0
        var stayed = 0
        for y in 0..<contentEnd where !new.blank[y] {
            textured += 1
            if strict[y] { stayed += 1 }
        }
        return .unmatched(inPlace: textured > 0 && stayed * 10 >= textured * 7)
    }

    // MARK: Voting

    /// The shifts most textured lines agree on, best first.
    private static func voteForShifts(
        _ new: ScrollLines, _ old: ScrollLines, strict: [Bool], lo: Int, hi: Int, count limit: Int
    ) -> [Int] {
        let zone = hi - lo
        guard zone >= 2 else { return [] }
        var size = 16
        while size < zone * 2 { size <<= 1 }
        let mask = size - 1
        @inline(__always) func slot(_ hash: UInt64) -> Int {
            Int(truncatingIfNeeded: (hash &* 0x9E37_79B9_7F4A_7C15) >> 40) & mask
        }

        // A chained hash table of the old frame's textured lines in the zone.
        var heads = [Int32](repeating: -1, count: size)
        var next = [Int32](repeating: -1, count: hi)
        for y in lo..<hi where !old.blank[y] {
            let s = slot(old.hashes[y])
            next[y] = heads[s]
            heads[s] = Int32(y)
        }

        var votes = [Int32](repeating: 0, count: 2 * zone + 1)
        for y in lo..<hi where !new.blank[y] && !strict[y] {
            let hash = new.hashes[y]
            let s = slot(hash)
            var occurrences = 0
            var i = heads[s]
            while i >= 0 {
                if old.hashes[Int(i)] == hash { occurrences += 1 }
                i = next[Int(i)]
            }
            // Lines that appear many times (table rules, repeated icons) vote everywhere.
            guard occurrences > 0, occurrences <= 4 else { continue }
            i = heads[s]
            while i >= 0 {
                let line = Int(i)
                if line != y, old.hashes[line] == hash { votes[line - y + zone] += 1 }
                i = next[line]
            }
        }

        var top: [(shift: Int, votes: Int32)] = []
        for index in votes.indices where votes[index] > 0 && index != zone {
            let entry = (shift: index - zone, votes: votes[index])
            if top.count < limit {
                top.append(entry)
            } else if let weakest = top.indices.min(by: { top[$0].votes < top[$1].votes }), top[weakest].votes < entry.votes {
                top[weakest] = entry
            } else {
                continue
            }
        }
        return top.sorted { $0.votes > $1.votes }.map(\.shift)
    }

    // MARK: Verifying

    /// Fewest lines two frames must share for a shift to count.
    private static func minimumOverlap(zone: Int) -> Int { max(6, zone / 12) }

    /// Checks a shift over the whole overlap in the zone. Textured lines that stayed in place are
    /// skipped (they are static, not content); every other line must mostly be explained.
    private static func verify(
        _ new: ScrollLines, _ old: ScrollLines, strict: [Bool], shift: Int, lo: Int, hi: Int
    ) -> Match? {
        let start = max(lo, lo - shift)
        let end = min(hi, hi - shift)
        guard end - start >= minimumOverlap(zone: hi - lo) else { return nil }
        var total = 0
        var matched = 0
        var textured = 0
        var texturedMatched = 0
        var exact = 0
        for y in start..<end {
            let isTextured = !new.blank[y]
            if isTextured && strict[y] { continue }
            total += 1
            let source = y + shift
            let isExact = new.hashes[y] == old.hashes[source]
            let ok = isExact || new.isClose(y, to: old, source)
            if ok { matched += 1 }
            if isTextured {
                textured += 1
                if ok {
                    texturedMatched += 1
                    if isExact { exact += 1 }
                }
            }
        }
        guard texturedMatched >= 1, texturedMatched >= min(3, textured),
              texturedMatched * 4 >= textured * 3, matched * 20 >= total * 17 else { return nil }
        return Match(shift: shift, exact: exact, textured: texturedMatched)
    }

    /// The stronger of two verified shifts; for near ties, the one closer to the last movement
    /// (repetitive content can match at several shifts).
    private static func isBetter(_ match: Match, than other: Match, previousShift: Int?) -> Bool {
        let score = match.exact * 2 + match.textured
        let otherScore = other.exact * 2 + other.textured
        let nearTie = abs(score - otherScore) * 10 <= max(score, otherScore)
        if nearTie, let previous = previousShift {
            let distance = abs(match.shift - previous)
            let otherDistance = abs(other.shift - previous)
            if distance != otherDistance { return distance < otherDistance }
        }
        if score != otherScore { return score > otherScore }
        return abs(match.shift) < abs(other.shift)
    }

    // MARK: Profiles

    /// For noisy frames where hashes never agree: the shift with the smallest brightness-profile
    /// difference, if it is clearly better than every other shift.
    private static func searchProfiles(
        _ new: ScrollLines, _ old: ScrollLines, strict: [Bool], lo: Int, hi: Int
    ) -> Match? {
        let zone = hi - lo
        let minOverlap = minimumOverlap(zone: zone)
        let maxShift = zone - minOverlap
        guard maxShift >= 1 else { return nil }
        var changedTextured = 0
        for y in lo..<hi where !new.blank[y] && !strict[y] { changedTextured += 1 }
        guard changedTextured >= 6 else { return nil }

        let k = new.segments
        func cost(_ shift: Int, step: Int) -> Double? {
            let start = max(lo, lo - shift)
            let end = min(hi, hi - shift)
            guard end - start >= minOverlap else { return nil }
            return new.profiles.withUnsafeBufferPointer { mine in
                old.profiles.withUnsafeBufferPointer { theirs in
                    var sum = 0
                    var lines = 0
                    var textured = 0
                    var y = start
                    while y < end {
                        let isTextured = !new.blank[y]
                        if !(isTextured && strict[y]) {
                            let a = mine.baseAddress! + y * k
                            let b = theirs.baseAddress! + (y + shift) * k
                            for i in 0..<k { sum += abs(Int(a[i]) - Int(b[i])) }
                            lines += 1
                            if isTextured { textured += 1 }
                        }
                        y += step
                    }
                    guard lines > 0, textured >= 3 else { return nil }
                    return Double(sum) / Double(lines * k)
                }
            }
        }

        // Coarse pass on every other line, then refine around the best.
        var costs = [Double](repeating: .infinity, count: 2 * maxShift + 1)
        for shift in -maxShift...maxShift where shift != 0 {
            if let c = cost(shift, step: 2) { costs[shift + maxShift] = c }
        }
        guard let bestIndex = costs.indices.min(by: { costs[$0] < costs[$1] }), costs[bestIndex].isFinite else { return nil }
        let coarseBest = bestIndex - maxShift
        var runnerUp = Double.infinity
        for index in costs.indices where abs(index - bestIndex) > 3 { runnerUp = min(runnerUp, costs[index]) }

        var best = coarseBest
        var bestCost = Double.infinity
        for shift in (coarseBest - 2)...(coarseBest + 2) where shift != 0 && abs(shift) <= maxShift {
            if let c = cost(shift, step: 1), c < bestCost {
                bestCost = c
                best = shift
            }
        }
        // Mean difference within 3 brightness levels (profile units are 4 per level), and clearly
        // better than anywhere else.
        guard bestCost <= 12, runnerUp >= bestCost * 1.6 + 2 else { return nil }
        return verify(new, old, strict: strict, shift: best, lo: lo, hi: hi)
    }

    // MARK: Blank areas

    /// When nothing textured stayed in place and nothing matched, the frames are mostly blank: the
    /// smallest shift that explains every line. The zone is widened over the page background
    /// around it, since those lines say where the content can't have gone; it stops at anything
    /// else, such as the padding of a toolbar, which doesn't scroll.
    private static func guessFromBlankAreas(
        _ new: ScrollLines, _ old: ScrollLines, strict: [Bool], loose: [Bool], lo: Int, hi: Int, contentEnd: Int
    ) -> Match? {
        var anyTexture = false
        var blankCounts: [UInt64: Int] = [:]
        for y in lo..<hi {
            if strict[y] && !new.blank[y] { return nil }
            if !new.blank[y] || !old.blank[y] { anyTexture = true }
            if new.blank[y] { blankCounts[new.hashes[y], default: 0] += 1 }
            if old.blank[y] { blankCounts[old.hashes[y], default: 0] += 1 }
        }
        guard anyTexture, let background = blankCounts.max(by: { $0.value < $1.value })?.key else { return nil }
        func isBackground(_ y: Int) -> Bool { loose[y] && new.blank[y] && new.hashes[y] == background }
        var top = lo
        while top > 0 && isBackground(top - 1) { top -= 1 }
        var bottom = hi
        while bottom < contentEnd && isBackground(bottom) { bottom += 1 }
        let span = bottom - top
        trace?("guess: extended \(top)..<\(bottom) from \(lo)..<\(hi)")
        let minOverlap = minimumOverlap(zone: span)
        let maxShift = min(span - minOverlap, span * 35 / 100)
        guard maxShift >= 1 else { return nil }
        for magnitude in 1...maxShift {
            for shift in [magnitude, -magnitude] {
                let start = max(top, top - shift)
                let end = min(bottom, bottom - shift)
                guard end - start >= minOverlap else { continue }
                var explained = true
                var y = start
                while y < end {
                    if !new.isClose(y, to: old, y + shift) {
                        explained = false
                        break
                    }
                    y += 1
                }
                if explained { return Match(shift: shift, guessed: true) }
            }
        }
        return nil
    }

    // MARK: Footer

    /// How many lines at the end stayed in place, and how many don't follow the movement.
    private static func addFooterEvidence(
        _ match: inout Match, new: ScrollLines, old: ScrollLines, loose: [Bool], footer: Int
    ) {
        let n = new.count
        var run = 0
        var gap = 0
        for i in 0..<n {
            if loose[n - 1 - i] {
                run = i + 1
                gap = 0
            } else {
                gap += 1
                if gap > 2 { break }
            }
        }
        match.staticRun = run
        if run > footer {
            for y in (n - run)..<(n - max(0, footer)) where loose[y] && !new.blank[y] {
                match.staticRunHasTexture = true
                break
            }
        }

        // Up to the first three textured lines in a row that clearly moved with the content.
        var footerRun = n
        var streak = 0
        var y = n - 1
        while y >= 0 {
            let source = y + match.shift
            let moved = source >= 0 && source < n && !loose[y] && !new.blank[y] && new.isClose(y, to: old, source)
            if moved {
                streak += 1
                if streak == 3 {
                    footerRun = n - (y + 3)
                    break
                }
            } else {
                streak = 0
            }
            y -= 1
        }
        match.footerRun = max(footerRun, run)
    }
}
