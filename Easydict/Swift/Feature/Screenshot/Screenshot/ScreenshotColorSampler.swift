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
