import CoreGraphics
import Foundation

/// A long screenshot laid out wide: the tall picture cut into pages the shape of the device's screen, side by side, so
/// it reads like a row of screenshots. Each cut goes where the page is blank all the way across (between lines of
/// text, paragraphs, pictures), as far from what's above and below as the gap allows; only when a whole screen's
/// height has no such gap does a cut go through something. Pages shorter than the screen are filled out with their
/// own background, so every page is the screen's size.
enum Repage {
    /// Whether each row of the picture is blank: every pixel the same colour, give or take this much in each channel
    /// (left of the right 5%, where a scroll bar can show).
    static let tolerance = 8

    static func blankRows(_ image: CGImage) -> [Bool]? {
        guard let pixels = Stitch.rgba(image) else { return nil }
        let width = image.width, covered = max(1, width - width / 20)
        return (0..<image.height).map { y in
            let row = y * width * 4
            let (r, g, b) = (Int(pixels[row]), Int(pixels[row + 1]), Int(pixels[row + 2]))
            for x in 1..<covered {
                let i = row + x * 4
                if abs(Int(pixels[i]) - r) > tolerance || abs(Int(pixels[i + 1]) - g) > tolerance
                    || abs(Int(pixels[i + 2]) - b) > tolerance { return false }
            }
            return true
        }
    }

    /// A cut at least this many rows from anything on the page costs nothing; nearer, it costs more the nearer it is.
    static let clearance = 12

    /// Where to cut a picture whose rows are `blank` into pages at most `screen` rows high: the rows each page starts
    /// at, then the picture's height. Chosen together, for the least cost over all of them: each page costs more the
    /// shorter it is than the screen (the last one excepted: it's whatever is left), and each cut costs nothing in the
    /// middle of a wide gap, a little in a narrow one, and a lot through something.
    static func cuts(blank: [Bool], screen: Int) -> [Int] {
        let height = blank.count
        guard height > screen, screen > 0 else { return [0, height] }
        // How far each row boundary is from the nearest row with something on it, above and below.
        var above = [Int](repeating: 0, count: height + 1), below = [Int](repeating: 0, count: height + 1)
        for y in 1...height { above[y] = blank[y - 1] ? above[y - 1] + 1 : 0 }
        for y in stride(from: height - 1, through: 0, by: -1) { below[y] = blank[y] ? below[y + 1] + 1 : 0 }
        func cutCost(_ y: Int) -> Double {
            if y == height { return 0 }
            let clear = min(above[y], below[y])
            if clear == 0 { return 10 }  // through something
            return 0.5 * max(0, Double(clearance - clear) / Double(clearance))
        }
        // In proportion to how short it is, and twice as much at the top of the picture as at the bottom: the pages
        // fill up from the first, like screenshots of the page, and what's left over goes on the last one. (Squared,
        // the shortfall would be shared out over every page; unweighted, it could go on any of them.) A page 1% short
        // costs about as much as a cut 1 row nearer the text in a narrow gap.
        func pageCost(_ start: Int, _ rows: Int) -> Double {
            4 * Double(screen - rows) / Double(screen) * (2 - Double(start) / Double(height))
        }
        let shortest = max(1, screen / 3)
        var best = [Double](repeating: .infinity, count: height + 1)
        var from = [Int](repeating: -1, count: height + 1)
        best[0] = 0
        for end in 1...height {
            let last = end == height
            let lowest = max(0, end - screen), highest = last ? end - 1 : end - shortest
            guard highest >= lowest else { continue }
            let cost = cutCost(end)
            for start in lowest...highest where best[start] < .infinity {
                let total = best[start] + (last ? 0 : pageCost(start, end - start)) + cost
                if total < best[end] { best[end] = total; from[end] = start }
            }
        }
        var cuts = [height]
        var at = height
        while at > 0 {
            at = from[at]
            guard at >= 0 else { return Array(stride(from: 0, to: height, by: screen)) + [height] }
            cuts.append(at)
        }
        return cuts.reversed()
    }

    /// The pages side by side, each `screen` rows high: page i is rows cuts[i]..<cuts[i + 1] of the picture, filled
    /// out below with the colour of its last row.
    static func render(_ image: CGImage, cuts: [Int], screen: Int) -> CGImage? {
        guard cuts.count >= 2, let pixels = Stitch.rgba(image) else { return nil }
        let width = image.width, pages = cuts.count - 1
        let height = max(screen, zip(cuts, cuts.dropFirst()).map { $1 - $0 }.max() ?? 0)
        var out = [UInt8](repeating: 255, count: width * pages * height * 4)
        let outRow = width * pages * 4
        for page in 0..<pages {
            let (start, end) = (cuts[page], cuts[page + 1])
            let fill = (end - 1) * width * 4  // the page's last row: its first pixel's colour fills the rest
            for y in 0..<height {
                let to = y * outRow + page * width * 4
                if start + y < end {
                    let from = (start + y) * width * 4
                    out.replaceSubrange(to..<(to + width * 4), with: pixels[from..<(from + width * 4)])
                } else {
                    for x in 0..<width { for c in 0..<4 { out[to + x * 4 + c] = pixels[fill + c] } }
                }
            }
        }
        guard let data = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(width: width * pages, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: outRow,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// The tall picture laid out wide, its pages the height of the device's screen.
    static func wide(_ image: CGImage, screen: Int) -> CGImage? {
        guard let blank = blankRows(image) else { return nil }
        return render(image, cuts: cuts(blank: blank, screen: screen), screen: screen)
    }
}
