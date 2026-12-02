import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Long Shot's stitching: screenshots of a page taken a swipe apart, joined into one tall picture. Each frame overlaps
/// the one before, and the overlap says how far the page scrolled between them.
///
/// The status bar (and whatever else stays put at the top: a navigation bar) comes from the first frame, and the
/// bottom of the screen (a tab bar, the home indicator) from the last. Between frames the seam goes through the
/// middle of their overlap, away from bars that float over the page at the top or bottom, so they don't repeat at
/// every seam.
enum Stitch {
    /// A frame's rows, each as the brightness of a few strips across it: enough to tell rows apart and line frames
    /// up, at a fraction of the pixels' cost. The rightmost strip of the screen is left out: the scroll bar shows
    /// there while scrolling, in a different place in each frame.
    struct Rows: Equatable {
        let width: Int
        let height: Int
        /// height × bins values, row by row: each strip's mean brightness (red + green + blue) / 3, times `scale`.
        let values: [Int32]
        /// Whether each row has something on it: its strips' brightness spans more than `featureSpan`.
        let features: [Bool]
    }

    static let bins = 48
    /// Brightness 0…255 is kept × 64, so small differences survive the averaging.
    static let scale: Int32 = 64
    /// Two rows are the same when no strip differs by more than this (brightness 3 of 255): the same pixels, give or
    /// take a few antialiased edges. Screenshots are lossless, so the same content scrolled is the same pixels.
    static let sameRow: Int32 = 3 * scale
    /// A row counts towards lining frames up when it has something on it: its strips' brightness spans more than
    /// this. A blank row matches any other blank row, wherever it is.
    static let featureSpan: Int32 = 8 * scale
    /// Two frames line up at a shift when at most this share of the overlap's rows with something on them differ: a
    /// page's ads and videos change between screenshots a few seconds apart, and the right shift has to allow for
    /// them. At a wrong shift nearly all of them differ.
    static let misses = 0.2

    /// Whether frame b lines up below frame a: the page scrolled down from one to the other, and they overlap enough
    /// to say how far.
    static func linesUp(_ a: Rows, _ b: Rows) -> Bool {
        let (top, bottom) = fixed([a, b])
        return shift(from: a, to: b, top: top, bottom: bottom) != nil
    }

    /// The status bar, at the top of every frame, which isn't part of the page (its clock changes as it goes): 7.5% of
    /// the screen, an iPhone's status bar.
    static func statusBar(height: Int) -> Int { height * 3 / 40 }
    /// The home indicator, at the bottom.
    static func homeIndicator(height: Int) -> Int { height / 25 }

    /// A frame's rows, read from its PNG.
    static func rows(at path: String) -> Rows? {
        guard let image = image(at: path) else { return nil }
        return rows(of: image)
    }

    static func image(at path: String) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static func rows(of image: CGImage) -> Rows? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let pixels = rgba(image) else { return nil }
        // The strips cover all but the right 5%, where the scroll bar shows.
        let covered = max(1, width - width / 20)
        var values = [Int32](repeating: 0, count: height * bins)
        var features = [Bool](repeating: false, count: height)
        pixels.withUnsafeBufferPointer { p in
            for y in 0..<height {
                let row = y * width * 4
                var low = Int32.max, high = Int32.min
                for b in 0..<bins {
                    let start = b * covered / bins, end = max(start + 1, (b + 1) * covered / bins)
                    var sum = 0
                    for x in start..<end {
                        let i = row + x * 4
                        sum += Int(p[i]) + Int(p[i + 1]) + Int(p[i + 2])
                    }
                    let value = Int32(sum * Int(scale) / ((end - start) * 3))
                    values[y * bins + b] = value
                    low = min(low, value)
                    high = max(high, value)
                }
                features[y] = high - low > featureSpan
            }
        }
        return Rows(width: width, height: height, values: values, features: features)
    }

    /// The image's pixels as RGBA, 8 bits each, top row first, in sRGB unless given another colour space.
    static func rgba(_ image: CGImage, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) -> [UInt8]? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    /// Whether two frames show the same page in the same place, below the status bar: the swipe between them didn't
    /// scroll it (it's at the end).
    static func same(_ a: Rows, _ b: Rows) -> Bool {
        guard a.width == b.width, a.height == b.height else { return false }
        return (statusBar(height: a.height)..<a.height).allSatisfy { rowsMatch(a, $0, b, $0) }
    }

    private static func rowsMatch(_ a: Rows, _ ya: Int, _ b: Rows, _ yb: Int) -> Bool {
        let ia = ya * bins, ib = yb * bins
        for k in 0..<bins where abs(a.values[ia + k] - b.values[ib + k]) > sameRow { return false }
        return true
    }

    /// The rows that stay put in every frame: the first `top` rows (the status bar, a navigation bar) and the rows
    /// from `bottom` down (a tab bar, the home indicator). At most 40% of the screen at the top and 30% at the
    /// bottom, so a page that barely moved still has room to scroll.
    static func fixed(_ frames: [Rows]) -> (top: Int, bottom: Int) {
        guard let first = frames.first else { return (0, 0) }
        let height = first.height
        var top = statusBar(height: height)
        while top < height * 2 / 5, frames.dropFirst().allSatisfy({ rowsMatch(first, top, $0, top) }) { top += 1 }
        var bottom = height - homeIndicator(height: height)
        while bottom > max(top, height - height * 3 / 10),
              frames.dropFirst().allSatisfy({ rowsMatch(first, bottom - 1, $0, bottom - 1) }) { bottom -= 1 }
        return (top, bottom)
    }

    /// How many rows the page scrolled from frame a to frame b, within the scrolling part [top, bottom): the shift at
    /// which a's lower rows best match b's upper ones. Nil when no shift lines them up (they don't overlap, or the
    /// page changed).
    static func shift(from a: Rows, to b: Rows, top: Int, bottom: Int) -> Int? {
        match(from: a, to: b, top: top, bottom: bottom)?.shift
    }

    /// The shift at which a's lower rows best match b's upper ones, and the share of rows with something on them that
    /// differ there; nil when none differs by `limit` or less.
    static func match(from a: Rows, to b: Rows, top: Int, bottom: Int,
                      limit: Double = misses) -> (shift: Int, missed: Double)? {
        // Rows compared: b's below its top bars (a translucent navigation bar shows the page blurred), and a's above
        // its bottom bars (a floating tab bar), so the overlap is compared only where both show the page itself.
        let from = max(top, b.height * 22 / 100), to = min(bottom, b.height * 88 / 100)
        let minCompared = max(4, b.height / 10)
        guard to - from > minCompared else { return nil }
        // a's rows that are the same, in the same place, in b: they didn't move with the page, so they're over it
        // (a sticky ad above a translucent tab bar or toolbar, which isn't among the rows that stay put at the bottom
        // because the bar below it shows the page through it). They aren't compared: on a long swipe they'd be a
        // large share of the overlap, all of it missed. (Two frames that didn't move at all have nothing to compare.)
        let stayed = (0..<min(a.height, b.height)).map { a.features[$0] && rowsMatch(a, $0, b, $0) }
        var best: (shift: Int, missed: Double)?
        for d in 1...(to - from - minCompared) {
            // b's rows [from, to - d) against a's [from + d, to): those of b's with something on them count.
            var counted = 0
            for y in from..<(to - d) where b.features[y] && !stayed[y + d] { counted += 1 }
            guard counted >= max(3, (to - d - from) / 50) else { continue }
            // No match past this many misses, and no better one than the best so far: stop counting.
            let allowed = Int(Double(counted) * min(limit, best?.missed ?? limit))
            var missed = 0
            for y in from..<(to - d) where (a.features[y + d] || b.features[y]) && !stayed[y + d]
                && !rowsMatch(a, y + d, b, y) {
                missed += 1
                if missed > allowed { break }
            }
            guard missed <= allowed else { continue }
            let share = Double(missed) / Double(counted)
            if best == nil || share < best!.missed { best = (d, share) }
        }
        return best
    }

    /// How frame b lines up below frame a, for the log: the best shift and the share of rows that differ there, at
    /// any share.
    static func bestMatch(_ a: Rows, _ b: Rows) -> (shift: Int, missed: Double)? {
        let (top, bottom) = fixed([a, b])
        return match(from: a, to: b, top: top, bottom: bottom, limit: 1)
    }

    /// The pieces of each frame that make up the tall picture, top to bottom.
    struct Plan: Equatable {
        struct Piece: Equatable {
            let frame: Int
            let rows: Range<Int>
            /// Which run of overlapping frames it's in: a gap starts a new one, not lined up with the one before.
            var run = 0
        }
        var pieces: [Piece] = []
        /// Frames that didn't line up with the one before: joined where the others did (or whole), with a possible gap
        /// or repeat.
        var gaps = 0
        /// The rows of each frame that show the page, between what stays put at the top and bottom.
        var top = 0, bottom = 0
        var height: Int { pieces.reduce(0) { $0 + $1.rows.count } }
    }

    /// Lines the frames up (all the same size), in the order they were taken. A frame that didn't move, or scrolled
    /// back up, adds nothing; one that doesn't overlap the last one kept is joined to it whole (a gap).
    static func plan(_ frames: [Rows]) -> Plan {
        guard let first = frames.first else { return Plan() }
        let height = first.height
        let (top, bottom) = fixed(frames)
        // The frames kept, each with how far it scrolled from the one before (nil: they don't overlap).
        var kept: [(frame: Int, shift: Int?)] = [(0, nil)]
        var found: [Int] = []  // the shifts that lined up
        var gaps = 0
        for k in frames.indices.dropFirst() {
            let last = frames[kept.last!.frame]
            if let d = shift(from: last, to: frames[k], top: top, bottom: bottom) {
                kept.append((k, d))
                found.append(d)
            } else if same(last, frames[k]) || shift(from: frames[k], to: last, top: top, bottom: bottom) != nil {
                continue
            } else {
                // It doesn't line up (the page changed between them: an ad, a video): every swipe is the same, so
                // it most likely scrolled as far as the others did. Joined there, it repeats or skips a little at
                // most; joined whole, it would repeat what overlaps. Whole only when there's nothing to go by.
                kept.append((k, found.isEmpty ? nil : found.sorted()[found.count / 2]))
                gaps += 1
            }
        }
        var plan = Plan(gaps: gaps, top: top, bottom: bottom)
        var start = 0, run = 0
        for (j, frame) in kept.enumerated() {
            if j > 0, frame.shift == nil { run += 1 }
            guard j + 1 < kept.count else {
                plan.pieces.append(.init(frame: frame.frame, rows: start..<height, run: run))
                break
            }
            if let d = kept[j + 1].shift {
                // The seam: halfway down the overlap, which is rows [top + d, bottom) here and [top, bottom - d) in
                // the next frame.
                let seam = (top + d + bottom) / 2
                plan.pieces.append(.init(frame: frame.frame, rows: start..<seam, run: run))
                start = seam - d
            } else {
                plan.pieces.append(.init(frame: frame.frame, rows: start..<bottom, run: run))
                start = top
            }
        }
        return plan
    }

    /// Draws the plan's pieces of the frames (all the same size) one under the other, then takes the scroll bar out
    /// of the right edge (`clearScrollBar`) when it has the frames' rows to check them against each other.
    static func render(_ plan: Plan, frames: [CGImage], rows: [Rows]? = nil) -> CGImage? {
        guard let first = frames.first, plan.height > 0 else { return nil }
        let width = first.width, height = plan.height
        let space = first.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        var y = 0
        for piece in plan.pieces where !piece.rows.isEmpty {
            guard piece.frame < frames.count,
                  let part = frames[piece.frame].cropping(to: CGRect(x: 0, y: piece.rows.lowerBound, width: width,
                                                                     height: piece.rows.count)) else { return nil }
            // The context's origin is its bottom left.
            context.draw(part, in: CGRect(x: 0, y: height - y - piece.rows.count, width: width,
                                          height: piece.rows.count))
            y += piece.rows.count
        }
        if let rows, rows.count == frames.count, let data = context.data {
            clearScrollBar(data.assumingMemoryBound(to: UInt8.self), plan: plan, frames: frames, rows: rows, space: space)
        }
        return context.makeImage()
    }

    /// The scroll bar iOS shows at the right edge of the screen while a page scrolls, and for a moment after: it's in
    /// most frames, a little lower in each, so pieces of it would run down the picture's edge. But each part of the
    /// page shows in two or three overlapping frames, the scroll bar somewhere else in each, so for every row the
    /// right edge (the 5% the rows leave out) is taken from the frame where it's plainest: least unlike the screen's
    /// last pixel, right of the bar, as a page's margin is. (Not the pixel left of the 5%: a picture can reach into it,
    /// and then the grey bar is nearer the picture's colour than the blank margin is. A picture there is the same in
    /// every frame; only the bar comes and goes.) Only from frames whose row is otherwise the same as this one's.
    private static func clearScrollBar(_ out: UnsafeMutablePointer<UInt8>, plan: Plan, frames: [CGImage],
                                       rows: [Rows], space: CGColorSpace) {
        let width = frames[0].width, height = frames[0].height
        let covered = width - width / 20, edge = width - covered + 1  // the edge, and the pixel left of it
        // Each frame's right edge, every row: `edge` pixels from x = covered - 1.
        let edges: [[UInt8]] = frames.map { frame in
            guard let part = frame.cropping(to: CGRect(x: covered - 1, y: 0, width: edge, height: height)),
                  let pixels = rgba(part, space: space) else { return [] }
            return pixels
        }
        guard edges.allSatisfy({ $0.count == edge * height * 4 }) else { return }
        // Where each piece's frame sits in the picture: picture row = frame row + offset.
        var offsets: [Int] = []
        var y = 0
        for piece in plan.pieces {
            offsets.append(y - piece.rows.lowerBound)
            y += piece.rows.count
        }
        func plainness(_ frame: Int, _ row: Int) -> Int {
            let pixels = edges[frame], at = row * edge * 4
            var total = 0
            let last = at + (edge - 1) * 4
            for x in 1..<(edge - 1) { for c in 0..<3 { total += abs(Int(pixels[at + x * 4 + c]) - Int(pixels[last + c])) } }
            return total
        }
        for (i, piece) in plan.pieces.enumerated() {
            for row in piece.rows where (plan.top..<plan.bottom).contains(row) {
                let at = row + offsets[i]
                // The same row of the page in the other frames of its run, where they show the page.
                var best = (frame: piece.frame, row: row, plainness: plainness(piece.frame, row))
                for (j, other) in plan.pieces.enumerated() where j != i && other.run == piece.run {
                    let theirs = at - offsets[j]
                    guard (plan.top..<plan.bottom).contains(theirs),
                          rowsMatch(rows[piece.frame], row, rows[other.frame], theirs) else { continue }
                    let plain = plainness(other.frame, theirs)
                    if plain < best.plainness { best = (other.frame, theirs, plain) }
                }
                guard best.frame != piece.frame else { continue }
                let from = best.row * edge * 4 + 4, to = at * width * 4 + covered * 4
                edges[best.frame].withUnsafeBufferPointer { source in
                    (out + to).update(from: source.baseAddress! + from, count: (edge - 1) * 4)
                }
            }
        }
    }

    /// The tall picture from frames saved at these paths, and its plan; nil when it couldn't be made.
    static func tall(_ paths: [String]) -> (image: CGImage, plan: Plan)? {
        guard let first = paths.first.flatMap(image(at:)) else { return nil }
        // A frame of another size (the device turned) can't line up with the rest.
        let images = [first] + paths.dropFirst().compactMap(image(at:))
            .filter { $0.width == first.width && $0.height == first.height }
        let rows = images.compactMap(rows(of:))
        guard rows.count == images.count else { return nil }
        let plan = plan(rows)
        return render(plan, frames: images, rows: rows).map { ($0, plan) }
    }

    /// The tall picture from frames saved at these paths, written as a PNG at `to`: its plan, or nil when it couldn't
    /// be made.
    static func stitch(_ paths: [String], to path: String) -> Plan? {
        guard let (image, plan) = tall(paths), write(image, to: path) else { return nil }
        return plan
    }

    /// Writes a picture as a PNG: whether it did.
    static func write(_ image: CGImage, to path: String) -> Bool {
        guard let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                        UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(out, image, nil)
        return CGImageDestinationFinalize(out)
    }
}
