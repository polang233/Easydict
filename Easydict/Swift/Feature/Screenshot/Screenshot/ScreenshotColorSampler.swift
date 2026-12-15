import AppKit

/// Sample a strip just outside each text line from a small sRGB copy of the screenshot.
struct ScreenshotColorSampler {
    private let context: CGContext
    private let size: CGSize

    init?(image: NSImage) {
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, 3072 / CGFloat(max(source.width, source.height)))
        let width = max(1, Int(CGFloat(source.width) * scale))
        let height = max(1, Int(CGFloat(source.height) * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue)
        else { return nil }
        // Interpolating bright glyphs into these samples leaves visible bands on flat backgrounds.
        context.interpolationQuality = .none
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        size = image.size
        self.context = context
    }

    /// Sample the strongest stroke pixels. Background and antialiased edges occupy most of a word box.
    func ink(in box: CGRect, background: NSColor) -> NSColor? {
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let width = CGFloat(context.width), height = CGFloat(context.height)
        let left = max(0, Int(box.minX * width)), right = min(context.width, Int(ceil(box.maxX * width)))
        let top = max(0, Int((1 - box.maxY) * height)), bottom = min(context.height, Int(ceil((1 - box.minY) * height)))
        guard right > left, bottom > top else { return nil }
        let bg = [background.redComponent, background.greenComponent, background.blueComponent].map { Int($0 * 255) }
        var histogram: [Int: Int] = [:]
        var strongest = 0
        let step = max(1, Int(sqrt(Double((right - left) * (bottom - top)) / 1600)))
        for y in stride(from: top, to: bottom, by: step) {
            for x in stride(from: left, to: right, by: step) {
                let i = y * context.bytesPerRow + x * 4
                let red = Int(pixels[i]), green = Int(pixels[i + 1]), blue = Int(pixels[i + 2])
                let distance = abs(red - bg[0]) + abs(green - bg[1]) + abs(blue - bg[2])
                guard distance > 36 else { continue }
                strongest = max(strongest, distance)
                histogram[red << 16 | green << 8 | blue, default: 0] += 1
            }
        }
        let candidates = histogram.filter { entry in
            let colorKey = entry.key
            let distance = abs((colorKey >> 16) - bg[0]) + abs(((colorKey >> 8) & 255) - bg[1]) + abs((colorKey & 255) - bg[2])
            return distance >= strongest * 3 / 4
        }
        guard let key = candidates.max(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key else { return nil }
        return NSColor(srgbRed: CGFloat(key >> 16) / 255, green: CGFloat((key >> 8) & 255) / 255,
                       blue: CGFloat(key & 255) / 255, alpha: 1)
    }

    func color(near rect: CGRect) -> NSColor {
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else {
            return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        }
        let y = min(context.height - 1, max(0, Int(rect.minY / size.height * CGFloat(context.height)) - 1))
        let colors = [0.25, 0.5, 0.75].map { fraction in
            let x = min(context.width - 1, max(0, Int((rect.minX + rect.width * fraction) / size.width * CGFloat(context.width))))
            let index = y * context.bytesPerRow + x * 4
            return (0..<3).map { CGFloat(pixels[index + $0]) / 255 }
        }
        func median(_ channel: Int) -> CGFloat { colors.map { $0[channel] }.sorted()[1] }
        return NSColor(srgbRed: median(0), green: median(1), blue: median(2), alpha: 1)
    }
}

/// Visible ink is generally shorter than a Vision box, which may also include an adjacent pictogram.
struct ScreenshotInk {
    var bounds: CGRect
    var spans: [CGRect]
    var density: CGFloat
    var background: NSColor
}

private struct SampleRGB {
    let red: Int
    let green: Int
    let blue: Int

    init(_ bytes: UnsafePointer<UInt8>) {
        red = Int(bytes[0])
        green = Int(bytes[1])
        blue = Int(bytes[2])
    }

    var color: NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    func distance(_ other: Self) -> Int {
        max(abs(red - other.red), abs(green - other.green), abs(blue - other.blue))
    }
}

extension ScreenshotColorSampler {
    private var scaleX: CGFloat { CGFloat(context.width) / size.width }
    private var scaleY: CGFloat { CGFloat(context.height) / size.height }

    private func pixel(_ x: Int, _ y: Int) -> SampleRGB {
        SampleRGB(context.data!.assumingMemoryBound(to: UInt8.self) + y * context.bytesPerRow + x * 4)
    }

    /// Estimate the background locally along the line, including across a gradient or an inline badge.
    private func backdrop(_ x: Int, top: Int, bottom: Int, radius: Int) -> SampleRGB {
        var colors: [SampleRGB] = []
        let inset = (bottom - top) / 10
        for col in stride(from: max(0, x - radius), through: min(context.width - 1, x + radius), by: max(1, radius / 3)) {
            for row in [top, top + inset, (top + bottom) / 2, bottom - inset, bottom] {
                colors.append(pixel(col, row))
            }
        }
        colors.sort { $0.red + $0.green + $0.blue < $1.red + $1.green + $1.blue }
        return colors[colors.count / 2]
    }

    func profile(_ rect: CGRect, bounded: Bool = false) -> ScreenshotInk? {
        let box = rect.applying(CGAffineTransform(scaleX: scaleX, y: scaleY))
        let height = Int(box.height.rounded())
        let pad = max(1, height / 5)
        let side = bounded ? 0 : max(1, height / 7)
        let left = max(0, Int(box.minX) - side), right = min(context.width, Int(ceil(box.maxX)) + side)
        let top = max(0, Int(box.minY)), bottom = min(context.height - 1, Int(box.maxY))
        guard height >= 6, right > left, bottom > top, context.data != nil else { return nil }
        let start = max(0, top - pad), end = min(context.height - 1, bottom + pad)
        let inner = side + min(pad, max(0, (right - left - 2 * side) / 5))
        var counts = [Int](repeating: 0, count: end - start + 1)
        var column = [Int](repeating: 0, count: right - left)
        var background = pixel(left, top)
        var backgrounds: [SampleRGB] = []
        let step = max(5, height / 2)
        for x in left..<right {
            if (x - left) % step == 0 {
                background = backdrop(min(right - 1, x + step / 2), top: max(0, top - pad / 2),
                                      bottom: min(context.height - 1, bottom + pad / 2), radius: step / 2)
                backgrounds.append(background)
            }
            for y in start...end where pixel(x, y).distance(background) > 51 {
                if x >= left + inner, x < right - inner { counts[y - start] += 1 }
                if y >= top, y <= bottom { column[x - left] += 1 }
            }
        }

        // Extend only through contiguous ink. Stop at the whitespace before a neighbouring line or rule.
        let rule = max(3, (right - left - side * 2) * 9 / 10)
        func occupied(_ y: Int) -> Bool { counts[y - start] > 0 && counts[y - start] < rule }
        guard var first = (top...bottom).first(where: occupied),
              var last = (top...bottom).last(where: occupied) else { return nil }
        while first > start, occupied(first - 1) { first -= 1 }
        while last < end, occupied(last + 1) { last += 1 }
        let gap = max(2, height / 7)
        var spans: [CGRect] = []
        var pixels = 0
        var previous = left - gap - 1
        for x in left..<right where column[x - left] > 0 && column[x - left] <= height + 1 {
            pixels += column[x - left]
            let slice = CGRect(x: CGFloat(x) / scaleX, y: CGFloat(first) / scaleY, width: 1 / scaleX,
                               height: CGFloat(last - first + 1) / scaleY)
            if x - previous > gap {
                spans.append(slice)
            } else {
                spans[spans.count - 1] = spans[spans.count - 1].union(slice)
            }
            previous = x
        }
        spans.removeAll { span in
            let overlap = span.intersection(rect)
            return overlap.isNull || (overlap.width < span.width * 0.55 && span.width < rect.height * 0.42)
        }
        guard let head = spans.first, let tail = spans.last, last - first + 1 >= height / 3 else { return nil }
        let width = spans.reduce(CGFloat.zero) { $0 + $1.width } * scaleX
        let density = CGFloat(pixels) / (max(1, width) * CGFloat(last - first + 1))
        return ScreenshotInk(bounds: head.union(tail), spans: spans, density: density,
                             background: backgrounds[backgrounds.count / 2].color)
    }

    /// Only expand into empty space. Stop before dividers, arrows, or unrecognised neighbours.
    func blankWidth(after rect: CGRect, limit: CGFloat) -> CGFloat {
        let start = max(0, Int(ceil(rect.maxX * scaleX)) + 1)
        let end = min(context.width, Int(limit * scaleX))
        let top = max(0, Int(rect.minY * scaleY)), bottom = min(context.height - 1, Int(rect.maxY * scaleY))
        guard start < end, top < bottom else { return 0 }
        let background = pixel(start, top)
        for x in start..<end {
            for y in top...bottom where pixel(x, y).distance(background) > 16 {
                return max(0, CGFloat(x - start) / scaleX - rect.height * 0.16)
            }
        }
        return CGFloat(end - start) / scaleX
    }
}

struct ScreenshotMask {
    var rect: CGRect
    var color: NSColor
    var gradient: CGImage?

    func draw(in context: CGContext) {
        context.setFillColor(color.cgColor)
        if let gradient {
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(gradient, in: CGRect(origin: .zero, size: rect.size))
            context.restoreGState()
        } else {
            context.fill(rect)
        }
    }
}

extension ScreenshotColorSampler {
    /// Reconstruct smooth backgrounds from the two clean edges, without copying a nearby glyph or border.
    func mask(for ink: ScreenshotInk) -> ScreenshotMask {
        let bounds = CGRect(origin: .zero, size: size)
        let rect = ink.bounds.insetBy(dx: -1.25 / scaleX, dy: -1.25 / scaleY).intersection(bounds)
        let left = max(0, Int(rect.minX * scaleX)), right = min(context.width, Int(ceil(rect.maxX * scaleX)))
        let top = max(0, Int(rect.minY * scaleY)), bottom = min(context.height - 1, Int(ceil(rect.maxY * scaleY)))
        var mask = ScreenshotMask(rect: rect, color: ink.background)
        guard right - left > 1, bottom > top else { return mask }
        let step = max(4, (bottom - top) / 2)
        var bands: [(SampleRGB, SampleRGB)] = []
        for x in stride(from: left, to: right, by: step) {
            let center = min(right - 1, x + step / 2)
            let upper = backdrop(center, top: max(0, top - 1), bottom: top, radius: step / 2)
            let lower = backdrop(center, top: bottom, bottom: min(context.height - 1, bottom + 1), radius: step / 2)
            guard upper.distance(lower) < 16 else { return mask }
            if let previous = bands.last, upper.distance(previous.0) > 12 { return mask }
            bands.append((upper, lower))
        }
        let middle = bands[bands.count / 2].0
        guard bands.contains(where: { middle.distance($0.0) > 2 || middle.distance($0.1) > 2 }),
              let space = context.colorSpace,
              let patch = CGContext(data: nil, width: bands.count, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return mask }
        for (index, pair) in bands.enumerated() {
            for (row, color) in [pair.1, pair.0].enumerated() {
                patch.setFillColor(color.color.cgColor)
                patch.fill(CGRect(x: index, y: row, width: 1, height: 1))
            }
        }
        mask.gradient = patch.makeImage()
        return mask
    }
}

extension ScreenshotColorSampler {
    /// A period occupies a small, isolated area near the baseline. Reject bullets, dashes and adjacent letters.
    func hasPeriod(_ rect: CGRect, ink: ScreenshotInk, near offset: CGFloat? = nil) -> Bool {
        let height = ink.bounds.height * scaleY
        let start = max(0, Int(((offset ?? rect.minX) - rect.height * 0.23) * scaleX))
        let end = min(context.width, Int((offset ?? ink.bounds.minX) * scaleX + height * 0.54))
        let top = max(0, Int(ink.bounds.minY * scaleY)), bottom = min(context.height, Int(ceil(ink.bounds.maxY * scaleY)))
        guard height >= 10, end > start, bottom > top else { return false }
        let background = pixel(start, top)
        var mark = CGRect.null
        for x in start..<end {
            var empty = true
            for y in top..<bottom where pixel(x, y).distance(background) > 55 {
                empty = false
                mark = mark.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
            if empty, !mark.isNull { break }
        }
        guard !mark.isNull else { return false }
        return mark.width <= height * 0.28 && mark.height <= height * 0.28 && mark.height >= height * 0.07
            && mark.midY > CGFloat(top) + height * 0.63 && mark.width < mark.height * 1.9
    }

    /// Look for a pair of vertical edges and a matching cap. Only scan lines containing shortcut-like tokens.
    func keyFrames(in rect: CGRect) -> [CGRect] {
        let box = rect.applying(CGAffineTransform(scaleX: scaleX, y: scaleY))
        let top = max(0, Int(box.minY - box.height * 0.35))
        let bottom = min(context.height, Int(box.maxY + box.height * 0.35))
        let left = max(0, Int(box.minX - box.height * 0.6))
        let right = min(context.width, Int(box.maxX + box.height * 0.6))
        guard bottom > top, right > left, box.height >= 10 else { return [] }
        let bg = backdrop(left, top: top, bottom: bottom - 1, radius: 3)
        let middle = Int(box.midY)
        let radius = max(2, Int(box.height * 0.27))
        guard middle - radius >= top, middle + radius < bottom else { return [] }
        var edges = [Int]()
        for x in left..<right where pixel(x, middle).distance(bg) > 40 {
            if (middle - radius...middle + radius).allSatisfy({ pixel(x, $0).distance(bg) > 37 }) { edges.append(x) }
        }
        var result = [CGRect]()
        guard edges.count < 160 else { return [] }
        for x in edges where result.last.map({ $0.maxX * scaleX < CGFloat(x) }) ?? true {
            let candidates = edges.lazy.drop(while: { $0 <= x + Int(box.height * 0.65) }).prefix(while: {
                $0 < x + Int(box.height * 2.8)
            })
            for edge in candidates {
                let inset = max(2, (edge - x) / 5)
                func solid(_ y: Int) -> Bool {
                    (x + inset...edge - inset).allSatisfy { pixel($0, y).distance(bg) > 40 }
                }
                guard let upper = (top..<middle - radius).first(where: solid),
                      let lower = (middle + radius..<bottom).last(where: solid),
                      CGFloat(lower - upper) > box.height * 0.77,
                      CGFloat(edge - x + 4) > CGFloat(lower - upper) * 0.8 else { continue }
                result.append(CGRect(x: CGFloat(x - 1) / scaleX, y: CGFloat(upper - 1) / scaleY,
                                     width: CGFloat(edge - x + 4) / scaleX, height: CGFloat(lower - upper + 3) / scaleY))
                break
            }
        }
        return result
    }

    /// Keep a margin on both sides of a line, so two neighbours cannot claim the same space.
    func verticalRoom(_ rect: CGRect, direction: Int, limit: CGFloat, background: NSColor) -> CGFloat {
        let left = max(0, Int(rect.minX * scaleX)), right = min(context.width, Int(ceil(rect.maxX * scaleX)))
        let edge = direction < 0 ? Int(rect.minY * scaleY) - 1 : Int(ceil(rect.maxY * scaleY))
        let maxDepth = Int(ceil(limit * scaleY * 2))
        guard left < right, maxDepth > 1 else { return 0 }
        let reference = [background.redComponent, background.greenComponent, background.blueComponent].map { Int($0 * 255) }
        for depth in 1...maxDepth {
            let y = edge + depth * direction
            guard y >= 0, y < context.height else { return min(limit, CGFloat(depth - 1) / scaleY) }
            for x in left..<right {
                let color = pixel(x, y)
                if max(abs(color.red - reference[0]), abs(color.green - reference[1]), abs(color.blue - reference[2])) > 20 {
                    return CGFloat(depth - 1) * 0.45 / scaleY
                }
            }
        }
        return limit
    }

    func snippet(_ rect: CGRect) -> NSImage? {
        let box = rect.applying(CGAffineTransform(scaleX: scaleX, y: scaleY)).integral
        guard let crop = context.makeImage()?.cropping(to: box),
              let space = context.colorSpace, crop.width > 0, crop.height > 0,
              let copy = CGContext(data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        // Cropped images can retain the full screenshot after the sampling pass.
        copy.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
        guard let image = copy.makeImage() else { return nil }
        return NSImage(cgImage: image, size: rect.size)
    }
}

extension ScreenshotColorSampler {
    /// Some OCR passes skip a single letter inside a keycap. Compare only isolated, framed glyphs.
    /// Keep ambiguous shapes untouched rather than interpreting a bare icon as a shortcut.
    func keyLabel(in frame: CGRect) -> String? {
        let box = frame.applying(CGAffineTransform(scaleX: scaleX, y: scaleY))
        guard box.width > box.height * 0.76, box.width < box.height * 1.22, box.height >= 17 else { return nil }
        let inset = max(3, Int(box.height * 0.16))
        let left = max(0, Int(box.minX) + inset), right = min(context.width, Int(box.maxX) - inset)
        let top = max(0, Int(box.minY) + inset), bottom = min(context.height, Int(box.maxY) - inset)
        guard right > left, bottom > top else { return nil }
        let bg = pixel(left, top)
        var bounds = CGRect.null
        for y in top..<bottom {
            for x in left..<right where pixel(x, y).distance(bg) > 68 {
                bounds = bounds.union(CGRect(x: x, y: y, width: 1, height: 1))
            }
        }
        guard !bounds.isNull, bounds.height > box.height * 0.35, bounds.height < box.height * 0.69,
              abs(box.midX - bounds.midX) < box.width * 0.13 else { return nil }
        let shape = KeyShape.sample { x, y in
            pixel(Int(bounds.minX + x * bounds.width), Int(bounds.minY + y * bounds.height)).distance(bg) > 68
        }
        let ranked = KeyShape.templates.map { template in
            (template.letter, zip(template.shape, shape).reduce(0) { $0 + ($1.0 ^ $1.1).nonzeroBitCount })
        }.sorted { $0.1 < $1.1 }
        guard ranked.count > 1, ranked[0].1 <= 40, ranked[1].1 - ranked[0].1 >= 13 else { return nil }
        return ranked[0].0
    }

    private enum KeyShape {
        static let templates: [(letter: String, shape: [UInt16])] = {
            let font = CTFontCreateWithName("Menlo" as CFString, 32, nil)
            return "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/".compactMap { letter in
                var code = String(letter).utf16.first ?? 0
                var glyph: CGGlyph = 0
                guard CTFontGetGlyphsForCharacters(font, &code, &glyph, 1),
                      let path = CTFontCreatePathForGlyph(font, glyph, nil) else { return nil }
                let box = path.boundingBoxOfPath
                let mask = sample { x, y in
                    path.contains(CGPoint(x: box.minX + x * box.width, y: box.maxY - y * box.height))
                }
                return (String(letter), mask)
            }
        }()

        static func sample(_ contains: (CGFloat, CGFloat) -> Bool) -> [UInt16] {
            (0..<16).map { y in
                var row: UInt16 = 0
                for x in 0..<12 where contains((CGFloat(x) + 0.5) / 12, (CGFloat(y) + 0.5) / 16) {
                    row |= 1 << x
                }
                return row
            }
        }
    }
}
