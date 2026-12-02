import CoreGraphics
import Foundation
import ImageIO
import Vision

/// A device's battery as its status bar shows it: read from a screenshot (Battery, at the bottom of the menu), since
/// devicectl has no way to ask a device for it.
struct Battery: Codable, Equatable {
    /// 0–100.
    var level: Int
    /// Whether level is the number the status bar shows (Battery Percentage turned on in the device's Settings), not
    /// measured from how full the battery icon is (good to a few percent).
    var exact: Bool
    /// Plugged in: the icon is green.
    var charging: Bool
    /// Low Power Mode: the icon is yellow.
    var lowPower: Bool
    /// When the screenshot was taken.
    var at: Date
}

/// Finds the battery in a screenshot's status bar and reads it. Only the top of the screenshot is looked at, and only
/// the battery is kept: the rest of the picture (the time, notifications, whatever app is open) is never read.
enum StatusBar {
    /// The rows of a screenshot the status bar can be in: an iPhone's is up to about 62 points tall (186 pixels at 3x),
    /// an iPad's 24 (48 pixels at 2x).
    static let band = 200

    /// The battery in the screenshot at path, or nil when it doesn't show one (the screen is off, an app hides the
    /// status bar, a notification covers it) or it can't be told apart from what's behind it.
    static func battery(inScreenshotAt path: String, at date: Date = Date()) -> Battery? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return battery(in: image, at: date)
    }

    static func battery(in image: CGImage, at date: Date = Date()) -> Battery? {
        guard let top = image.cropping(to: CGRect(x: 0, y: 0, width: image.width, height: min(band, image.height))),
              let pixels = Pixels(top), let icon = findIcon(pixels) else { return nil }
        let reading = measure(icon, in: pixels)
        guard !reading.unsure else { return nil }
        // The number is taken only when it agrees with the icon: anything else is something else read as a number
        // (the charging bolt looks like a 4).
        let number = readNumber(near: icon, in: top).flatMap { abs($0 - reading.level) <= 5 ? $0 : nil }
        return Battery(level: number ?? reading.level, exact: number != nil, charging: reading.charging,
                       lowPower: reading.lowPower, at: date)
    }

    /// The battery icon's body (without its nub), in pixels from the top left.
    struct Icon: Equatable {
        var x0: Int, y0: Int, x1: Int, y1: Int
        var width: Int { x1 - x0 + 1 }
        var height: Int { y1 - y0 + 1 }
    }

    /// The battery icon: the shape the status bar draws at its right end, a rounded bar about twice as wide as it's
    /// tall. Its filled part is solid, the rest see-through, so both stand out from what's behind the status bar. The
    /// highest such bar on the right of the screen, the rightmost if several; nil when there's none.
    static func findIcon(_ p: Pixels) -> Icon? {
        let startX = p.width / 2
        let w = p.width - startX, h = p.height
        guard w > 0, h > 8 else { return nil }
        // What's behind the status bar, column by column: the colour at the very top (wallpapers and app backgrounds
        // change across, little from one row to the next this near the top).
        var background = [RGB](repeating: RGB(r: 0, g: 0, b: 0), count: w)
        for i in 0..<w {
            let x = startX + i
            let samples = (0..<6).map { p[x, $0] }
            background[i] = RGB(r: median(samples.map(\.r)), g: median(samples.map(\.g)), b: median(samples.map(\.b)))
        }
        var mask = [Bool](repeating: false, count: w * h)
        for y in 0..<h {
            for i in 0..<w where p[startX + i, y].distance(to: background[i]) > 14 { mask[y * w + i] = true }
            // The charging bolt's outline is the colour behind the icon: bridged, so the icon stays one shape.
            var last = -1
            for i in 0..<w where mask[y * w + i] {
                if last >= 0 && i - last > 1 && i - last <= 7 { for j in (last + 1)..<i { mask[y * w + j] = true } }
                last = i
            }
        }
        // Each shape that stands out, as the box round it, its area and the pixels in each column.
        var label = [Int32](repeating: 0, count: w * h)
        var next: Int32 = 0
        var best: (icon: Icon, centre: Int)?
        var stack: [Int] = []
        for start in 0..<(w * h) where mask[start] && label[start] == 0 {
            next += 1
            label[start] = next
            stack.append(start)
            var (minX, minY, maxX, maxY, area) = (Int.max, Int.max, Int.min, Int.min, 0)
            var members: [Int] = []
            while let at = stack.popLast() {
                members.append(at)
                let x = at % w, y = at / w
                area += 1
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)]
                where nx >= 0 && nx < w && ny >= 0 && ny < h {
                    let n = ny * w + nx
                    if mask[n] && label[n] == 0 { label[n] = next; stack.append(n) }
                }
            }
            let height = maxY - minY + 1
            // A battery is 11 to 13 points tall: 22 to 40 pixels at 2x or 3x, with room for the edges.
            guard (16...56).contains(height), maxX - minX + 1 >= height * 3 / 2, area >= height * height / 2,
                  minY > 0, maxY < h - 1 else { continue }
            // Without its nub: the columns as tall as most of the body.
            var counts = [Int](repeating: 0, count: maxX - minX + 1)
            for m in members { counts[m % w - minX] += 1 }
            guard let last = counts.lastIndex(where: { $0 >= height * 6 / 10 }) else { continue }
            let icon = Icon(x0: startX + minX, y0: minY, x1: startX + minX + last, y1: maxY)
            let aspect = Double(icon.width) / Double(icon.height)
            let filled = counts[0...last].reduce(0, +)
            guard (1.6...2.7).contains(aspect), Double(filled) / Double(icon.width * icon.height) > 0.55 else { continue }
            let centre = (icon.y0 + icon.y1) / 2
            // The highest bar; of bars side by side, the rightmost.
            if let current = best {
                if centre < current.centre - icon.height / 2
                    || (abs(centre - current.centre) <= icon.height / 2 && icon.x1 > current.icon.x1) {
                    best = (icon, centre)
                }
            } else {
                best = (icon, centre)
            }
        }
        return best?.icon
    }

    /// How full the icon is, and its colour: the solid fill runs from the left (green while charging, yellow in Low
    /// Power Mode, red when low), the rest is see-through. Unsure when the fill can't be told from the rest.
    struct Reading: Equatable {
        var level: Int
        var charging: Bool
        var lowPower: Bool
        var unsure: Bool
    }

    static func measure(_ icon: Icon, in p: Pixels) -> Reading {
        // The fill's colour, just inside the left end; then how far right it goes, along two rows a third of the way
        // in from the top and bottom: clear of the rounded corners, and of most of the percentage drawn in the middle
        // (the charging bolt is another colour).
        let mid = (icon.y0 + icon.y1) / 2
        let fill = p[icon.x0 + max(2, icon.width / 25), mid]
        // The empty part's colour, at the right end (the fill's own when it's full). On a pale wallpaper the two can
        // be close, so each pixel goes with whichever it's nearer.
        let empty = p[icon.x1 - max(2, icon.width / 25), mid]
        let rows = [icon.y0 + icon.height * 3 / 10, icon.y1 - icon.height * 3 / 10]
        func filled(_ c: RGB) -> Bool { c.distance(to: fill) <= 24 && c.distance(to: fill) <= c.distance(to: empty) }
        var right = icon.x0 - 1
        for x in icon.x0...icon.x1 where rows.contains(where: { filled(p[x, $0]) }) { right = x }
        let level = max(0, min(100, Int((100 * Double(right - icon.x0 + 1) / Double(icon.width)).rounded())))
        // A fill too like the empty part to tell where it ends (it can't be, unless it's full).
        let unsure = level < 95 && empty.distance(to: fill) <= 6
        return Reading(level: level, charging: fill.isGreen, lowPower: fill.isYellow, unsure: unsure)
    }

    /// The number the status bar shows with Battery Percentage on: inside the icon on an iPhone, beside it on an
    /// iPad. Read only from the icon and the strip just left of it.
    static func readNumber(near icon: Icon, in image: CGImage) -> Int? {
        let left = max(0, icon.x0 - icon.width * 2)
        let region = CGRect(x: left, y: max(0, icon.y0 - icon.height / 4), width: icon.x1 - left + 1,
                            height: min(image.height, icon.y1 + icon.height / 4 + 1) - max(0, icon.y0 - icon.height / 4))
        guard let crop = image.cropping(to: region) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cgImage: crop).perform([request])) != nil else { return nil }
        // The rightmost number: the one nearest the battery.
        let found = (request.results ?? []).compactMap { observation -> (x: CGFloat, value: Int)? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            return number(in: text).map { (observation.boundingBox.maxX, $0) }
        }
        return found.max { $0.x < $1.x }?.value
    }

    /// "87", "87%", "87 %": the percentage; nil for anything else.
    static func number(in text: String) -> Int? {
        var text = text.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("%") { text = String(text.dropLast()).trimmingCharacters(in: .whitespaces) }
        guard (1...3).contains(text.count), text.allSatisfy(\.isASCII), let value = Int(text),
              (0...100).contains(value) else { return nil }
        return value
    }

    private static func median(_ values: [UInt8]) -> UInt8 { values.sorted()[values.count / 2] }
}

struct RGB: Equatable {
    var r: UInt8, g: UInt8, b: UInt8

    /// The largest difference in any channel.
    func distance(to other: RGB) -> Int {
        max(abs(Int(r) - Int(other.r)), abs(Int(g) - Int(other.g)), abs(Int(b) - Int(other.b)))
    }

    /// iOS's green (charging), yellow (Low Power Mode).
    var isGreen: Bool { Int(g) > 120 && Int(g) > Int(r) + 60 && Int(g) > Int(b) + 40 }
    var isYellow: Bool { Int(r) > 180 && Int(g) > 140 && Int(b) < 90 && Int(r) - Int(g) < 90 }
}

/// An image's pixels, as 8-bit sRGB.
struct Pixels {
    let width: Int, height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage) {
        let (width, height) = (image.width, image.height)
        self.width = width
        self.height = height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.bytes = bytes
    }

    /// The pixel at x, y from the top left.
    subscript(x: Int, y: Int) -> RGB {
        let i = (y * width + x) * 4
        return RGB(r: bytes[i], g: bytes[i + 1], b: bytes[i + 2])
    }
}
