// Layout and styling of text over the captured image.

import AppKit
import CoreText

/// All geometry is in image points, measured from the top left.
struct PreviewTextBlock {
    var text: String
    var rect: CGRect
    var sources: [PreviewFragment]
    var rows: [CGRect]
    var lineHeight: CGFloat
    var isAloneOnRow = true
    var centered = false
    var trailing = false
    var extraWidth: CGFloat = 0
    var labelHeight: CGFloat = 0
    var wrapsAroundInlineContent = false
    var preserve: Bool { sources.first?.preserve == true }
    var isControl: Bool { !isAloneOnRow || sources.first?.hasIcon == true }
    var ink: CGRect { sources.reduce(CGRect.null) { $0.union($1.visible) } }

    struct Options {
        let separator: String
        let leftToRight: Bool
        let targetChinese: Bool
    }

    static func layout(_ observations: [EZRecognizedTextObservation], size: CGSize, options: Options,
                       samples: ScreenshotColorSampler?) -> [Self] {
        let leftToRight = options.leftToRight
        let separator = options.separator
        let targetChinese = options.targetChinese
        let fragments = observations.compactMap { PreviewFragment($0, size: size) }.sorted { $0.rect.midY < $1.rect.midY }
        var bands: [[PreviewFragment]] = []
        for fragment in fragments {
            if let anchor = bands.last?.first,
               fragment.rect.midY - anchor.rect.midY < min(fragment.rect.height, anchor.rect.height) * 0.48 {
                bands[bands.count - 1].append(fragment)
            } else {
                bands.append([fragment])
            }
        }

        var blocks: [Self] = []
        var previousBandWasSingle = false
        for band in bands {
            let pieces = band.sorted { $0.rect.minX < $1.rect.minX }.flatMap {
                $0.analyze(samples: samples, size: size, inRow: band.count > 1, leftToRight: leftToRight, targetChinese: targetChinese)
            }
            var row: [Self] = []
            for piece in pieces {
                if leftToRight, let last = row.last, last.canJoin(piece) {
                    let index = row.count - 1
                    row[index].text += separator + piece.text
                    row[index].rect = last.rect.union(piece.rect)
                    row[index].rows = [row[index].rect]
                    row[index].sources.append(piece)
                    continue
                }
                row.append(Self(text: piece.text, rect: piece.rect, sources: [piece], rows: [piece.rect],
                                lineHeight: piece.rect.height))
            }
            if leftToRight, previousBandWasSingle, row.count == 1, let next = row.first,
               let last = blocks.last, !next.preserve, !last.preserve, !next.isControl, !last.isControl, !last.wrapsAroundInlineContent,
               last.continues(with: next.rect) {
                let index = blocks.count - 1
                blocks[index].text += separator + next.text
                blocks[index].rect = last.rect.union(next.rect)
                blocks[index].rows.append(next.rect)
                blocks[index].sources += next.sources
            } else {
                align(&row, samples: samples, width: size.width, leftToRight: leftToRight)
                // A paragraph can wrap around preserved inline code or a link icon, leaving two unequal text slots.
                if leftToRight, separator.isEmpty, let prior = blocks.last, let first = row.first,
                   prior.isolated || first.isolated, !prior.preserve, !first.preserve, prior.rows.count == 1,
                   prior.ink.maxX > size.width * 0.9, first.ink.minX < size.width * 0.1,
                   prior.ink.width > prior.lineHeight * 12, first.rect.minY - prior.rect.maxY < prior.lineHeight * 0.6,
                   first.rect.minY >= prior.rect.midY, !prior.text.hasSuffix("。") {
                    let index = blocks.count - 1
                    blocks[index].text += first.text
                    blocks[index].rect = prior.rect.union(first.rect)
                    blocks[index].rows = [prior.ink, first.ink]
                    blocks[index].sources += first.sources
                    blocks[index].wrapsAroundInlineContent = true
                    row.removeFirst()
                }
                blocks += row
            }
            previousBandWasSingle = row.count == 1
        }
        refineColumns(&blocks)
        return blocks
    }

    private func canJoin(_ next: PreviewFragment) -> Bool {
        guard let last = sources.last, !last.isolated, !next.isolated, !preserve, !next.preserve else { return false }
        let height = min(lineHeight, next.rect.height)
        let gap = next.visible.minX - last.visible.maxX
        guard abs(gap) <= height * 0.56, max(lineHeight, next.rect.height) < height * 1.3 else { return false }
        if let lhs = last.ink, let rhs = next.ink {
            let left = lhs.background, right = rhs.background
            if max(abs(left.redComponent - right.redComponent),
                   abs(left.greenComponent - right.greenComponent),
                   abs(left.blueComponent - right.blueComponent)) > 0.045 { return false }
            if abs(lhs.bounds.height - rhs.bounds.height) > height * 0.28 { return false }
        }
        return true
    }

    /// Use a common visual height only among peers, never the median font size of the entire screenshot.
    private static func align(_ row: inout [Self], samples: ScreenshotColorSampler?, width: CGFloat, leftToRight: Bool) {
        let heights = row.filter { !$0.preserve }.map { $0.ink.height }.sorted()
        for index in row.indices {
            row[index].isAloneOnRow = row.count == 1
            let block = row[index]
            guard !block.preserve else { continue }
            let bounds = block.ink
            var height = bounds.height
            if heights.count >= 3, let median = heights.dropFirst(heights.count / 2).first,
               (0.76...1.24).contains(height / median) { height = median }
            row[index].labelHeight = height
            let hasNext = index + 1 < row.count
            let limit = hasNext ? row[index + 1].ink.minX - height * 0.22 : width - min(height * 0.85, bounds.minX)
            if leftToRight, hasNext, let samples, !block.preserve, block.sources.count == 1,
               block.text.count < 22, row.count > 2, limit - bounds.maxX > height * 1.45 {
                row[index].recoverKey(before: limit, samples: samples)
            }
            if hasNext, row[index + 1].preserve, row[index + 1].rect.minX < block.rect.maxX,
               block.sources.first?.hasIcon == true {
                row[index].sources[0].preserve = true
            }
            if leftToRight, bounds.width < height * 24 || row.count == 1, block.sources.first?.hasIcon != true {
                row[index].extraWidth = samples?.blankWidth(after: bounds, limit: min(limit, bounds.maxX + height * 16)) ?? 0
            }
        }
    }

    /// A missing shortcut is copied only if the frame and the glyph both pass independently.
    private mutating func recoverKey(before limit: CGFloat, samples: ScreenshotColorSampler) {
        guard sources[0].hasIcon || !sources[0].isolated, sources[0].keyFrame == nil else { return }
        let gap = min(limit - rect.maxX, lineHeight * (sources[0].hasIcon ? 12 : 3))
        guard gap > lineHeight else { return }
        let search = CGRect(x: rect.maxX, y: rect.minY, width: gap, height: lineHeight)
        let frames = samples.keyFrames(in: search).filter { $0.minX > rect.maxX && $0.maxX < limit }
        guard frames.count == 1, let frame = frames.first, let key = samples.keyLabel(in: frame) else { return }
        sources[0].shortcutSuffix = key
        let original = sources[0].correction?.original ?? text
        sources[0].correction = (original, text + " " + key)
    }

    private static func refineColumns(_ blocks: inout [Self]) {
        let paragraphs = blocks.filter { $0.rows.count > 1 }
        let identifiers = Set(blocks.filter { $0.preserve && $0.text.contains("/") }
            .flatMap { $0.text.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map(String.init) })
        for index in blocks.indices {
            let block = blocks[index]
            let rowHeights = block.rows.map(\.height).sorted()
            let height = rowHeights[(rowHeights.count - 1) / 2]
            blocks[index].lineHeight = height
            guard block.rows.count == 1 else { continue }
            if !block.isAloneOnRow {
                let neighbours = blocks[max(0, index - 32)..<min(blocks.count, index + 33)]
                if block.text.count >= 4, identifiers.contains(block.text) { blocks[index].sources[0].preserve = true }
                // A name that lost its leading dot can still be identified by a column of file entries.
                if block.text.count <= 36, block.sources.count == 1, !block.isolated, !block.preserve,
                   block.text.range(of: #"^[A-Za-z_][\w-]*(?: [A-Za-z][\w-]*)?$"#, options: .regularExpression) != nil {
                    let files = neighbours.filter { file in
                        guard file.isControl, abs(file.rect.minX - block.rect.minX) < height * 0.55,
                              abs(file.rect.midY - block.rect.midY) < height * 10 else { return false }
                        return file.sources.first?.isFileEntry == true
                    }
                    if files.count >= 2, files.contains(where: { $0.rect.midY < block.rect.midY - height }) {
                        blocks[index].sources[0].preserve = true
                    }
                }
                blocks[index].trailing = !block.isolated && neighbours.contains { other in
                    !other.isAloneOnRow && !other.isolated && abs(other.rect.midY - block.rect.midY) > height * 1.6
                        && abs(other.rect.midY - block.rect.midY) < height * 6 && abs(other.rect.minX - block.rect.minX) < height * 3
                        && abs(other.ink.maxX - block.ink.maxX) < height * 0.28
                        && abs(other.ink.minX - block.ink.minX) > height * 0.5
                }
                blocks[index].centered = !blocks[index].trailing && !block.isolated && blocks[index].extraWidth < height
                    && block.text.count < 12
                continue
            }
            blocks[index].centered = paragraphs.contains { paragraph in
                let column = paragraph.rect
                let verticalGap = max(column.minY - block.rect.maxY, block.rect.minY - column.maxY)
                return verticalGap >= 0 && verticalGap < height * 10
                    && block.rect.minX - column.minX > height * 2 && column.maxX - block.rect.maxX > height * 2
                    && abs(column.midX - block.rect.midX) < column.width * 0.16
            }
        }
    }

    private var isolated: Bool { sources.first?.isolated == true }

    /// Keep adjacent words of a similar color in one translation request.
    func colorRuns(samples: ScreenshotColorSampler?, size: CGSize, separator: String) -> [(text: String, color: NSColor)] {
        var runs: [(text: String, color: NSColor)] = []
        func append(_ text: String, _ color: NSColor) {
            if let previous = runs.last?.color,
               max(abs(previous.redComponent - color.redComponent), abs(previous.greenComponent - color.greenComponent),
                   abs(previous.blueComponent - color.blueComponent)) < 0.16 {
                runs[runs.count - 1].text += text
            } else {
                runs.append((text, color))
            }
        }
        for (index, source) in sources.enumerated() {
            if index > 0, !runs.isEmpty { runs[runs.count - 1].text += separator }
            let string = source.text as NSString
            let background = source.ink?.background ?? samples?.color(near: source.rect) ?? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            let light = background.brightnessComponent > 0.55 ? CGFloat(0) : 1
            let rect = source.visible
            let box = CGRect(x: rect.minX / size.width, y: 1 - rect.maxY / size.height,
                             width: rect.width / size.width, height: rect.height / size.height)
            let fallback = samples?.ink(in: box, background: background)
                ?? NSColor(srgbRed: light, green: light, blue: light, alpha: 1)
            var end = 0
            for word in source.words {
                let start = word.range.location
                guard start >= end, NSMaxRange(word.range) <= string.length else { continue }
                let color = samples?.ink(in: word.box, background: background) ?? fallback
                let range = NSRange(location: end, length: NSMaxRange(word.range) - end)
                let piece = string.substring(with: range)
                append(piece, piece.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (runs.last?.color ?? color) : color)
                end = NSMaxRange(word.range)
            }
            if end < string.length {
                append(string.substring(from: end), end == 0 ? fallback : (runs.last?.color ?? fallback))
            }
        }
        return runs
    }

    private func continues(with next: CGRect) -> Bool {
        guard let previous = rows.last else { return false }
        let height = min(previous.height, next.height)
        let gap = next.minY - previous.maxY
        // Allow a first-line indent. Later lines must return to the paragraph margin.
        let leftOffset = next.minX - previous.minX
        return gap >= -height * 0.3 && gap <= height * 0.8
            && max(previous.height, next.height) <= height * 1.62 && previous.width >= height * 10
            && leftOffset >= -height * (rows.count == 1 ? 1.65 : 0.4) && leftOffset <= height * 0.4
    }
}

struct TranslatedRegion {
    var copyText: String { [text.string, shortcut].compactMap { $0 }.joined(separator: " ") }
    private var shortcut: String?
    let masks: [ScreenshotMask]
    private var lines: [(line: CTLine, origin: CGPoint)] = []
    private var paragraph: PreviewParagraph?
    let frame: CGRect
    let text: NSAttributedString

    /// Color confident phrase matches in the complete translation, preserving its grammar and word order.
    static func tintMatches(of phrase: String, in target: NSMutableAttributedString, color: NSColor) {
        var words: [String] = []
        phrase.enumerateSubstrings(in: phrase.startIndex..<phrase.endIndex, options: .byWords) { word, _, _, _ in
            if let word, word.rangeOfCharacter(from: .alphanumerics) != nil { words.append(word) }
        }
        var start = 0
        let text = target.string as NSString
        while start < words.count {
            var end = min(start + 12, words.count)
            while end > start {
                let candidate = words[start..<end]
                let length = candidate.reduce(0) { $0 + $1.count }
                if length < 2 || (candidate.count == 1 && length < 5 && words.count > 1) { end = start; break }
                let pattern = candidate.map(NSRegularExpression.escapedPattern(for:)).joined(separator: #"[\s\p{P}]*"#)
                let left = candidate.first?.first?.isASCII == true ? #"(?<![a-zA-Z0-9])"# : ""
                let right = candidate.last?.last?.isASCII == true ? #"(?![a-zA-Z0-9])"# : ""
                let match = text.range(of: left + pattern + right, options: [.regularExpression, .caseInsensitive])
                if match.location != NSNotFound {
                    target.addAttribute(.foregroundColor, value: color, range: match)
                    break
                }
                end -= 1
            }
            start = max(start + 1, end)
        }
    }

    init(text: String, masks: [ScreenshotMask], paragraph: PreviewParagraph) {
        self.text = NSAttributedString(string: text)
        self.masks = masks
        self.paragraph = paragraph
        frame = .zero
    }

    init(block: PreviewTextBlock, translation: NSAttributedString, samples: ScreenshotColorSampler?) {
        shortcut = block.sources.first?.shortcutSuffix
        guard !block.preserve, translation.string != block.text else {
            masks = []
            frame = .zero
            text = translation
            return
        }
        masks = block.sources.map { source in
            if let ink = source.ink, let samples { return samples.mask(for: ink) }
            return ScreenshotMask(rect: source.rect, color: samples?.color(near: source.rect) ?? .white)
        }
        let height = block.lineHeight
        let style = NSMutableParagraphStyle()
        style.alignment = block.centered ? .center : .natural
        if block.wrapsAroundInlineContent || (block.rows.count == 1 && !translation.string.contains("\n")) {
            let bounds = block.ink
            let target = min(height, max(height * 0.53, block.labelHeight))
            let density = block.sources.first?.ink?.density ?? 0
            let weight: NSFont.Weight = density > 0.46 ? .semibold : (density > 0.39 ? .medium : .regular)
            var slots = block.wrapsAroundInlineContent ? block.rows : [bounds]
            if !block.centered, !block.trailing, slots.count == 1 { slots[0].size.width += block.extraWidth }
            let styled = NSMutableAttributedString(attributedString: translation)
            if let samples, let bg = block.sources.first?.ink?.background, styled.length > 14,
               block.wrapsAroundInlineContent || (block.isAloneOnRow && bounds.width > height * 4) {
                let probe = NSMutableAttributedString(attributedString: styled)
                probe.addAttribute(.font, value: NSFont.systemFont(ofSize: target), range: NSRange(location: 0, length: probe.length))
                let capacity = slots.reduce(CGFloat.zero) { $0 + $1.width }
                if probe.size().width > capacity * 1.13,
                   let flow = PreviewParagraph(styled, slots: slots, height: height, samples: samples, background: bg) {
                    paragraph = flow
                    frame = bounds
                    text = styled
                    return
                }
            }
            lines = Self.fit(styled, slots: slots, target: target, weight: weight, block: block)
            text = styled
            frame = bounds
            return
        }
        if let samples, let bg = block.sources.first?.ink?.background,
           block.text.range(of: #"\p{Han}"#, options: .regularExpression) != nil,
           let flow = PreviewParagraph(translation, slots: [block.ink], height: height, samples: samples, background: bg) {
            paragraph = flow
            text = translation
            frame = block.ink
            return
        }
        if let first = block.rows.first {
            let indent = first.minX - block.rect.minX
            if indent > height * 0.3 { style.firstLineHeadIndent = indent }
        }
        style.lineBreakMode = .byWordWrapping
        let box = block.rect.insetBy(dx: 0, dy: -height * 0.12)
        let styled = NSMutableAttributedString(attributedString: translation)
        var fontSize = height * 0.84
        repeat {
            styled.addAttributes([.font: NSFont.systemFont(ofSize: fontSize), .paragraphStyle: style],
                                 range: NSRange(location: 0, length: styled.length))
            let constraint = CGSize(width: box.width, height: .greatestFiniteMagnitude)
            let measured = styled.boundingRect(with: constraint, options: .usesLineFragmentOrigin)
            if measured.height <= box.height && measured.width <= box.width { break }
            fontSize *= 0.92
        } while fontSize >= height * 0.14
        frame = box
        text = styled
    }

    /// Fit actual glyph outlines to one label or two staggered slots, preserving the shared translation.
    private static func fit(_ styled: NSMutableAttributedString, slots: [CGRect], target: CGFloat,
                            weight: NSFont.Weight, block: PreviewTextBlock) -> [(CTLine, CGPoint)] {
        let full = NSRange(location: 0, length: styled.length)
        var fontSize = target * 1.1
        var result: [(CTLine, CGPoint)] = []
        for _ in 0..<4 {
            styled.addAttribute(.font, value: NSFont.systemFont(ofSize: fontSize, weight: weight), range: full)
            let typesetter = CTTypesetterCreateWithAttributedString(styled)
            var start = 0
            var scale = CGFloat.greatestFiniteMagnitude
            result.removeAll(keepingCapacity: true)
            for (index, slot) in slots.enumerated() where start < styled.length {
                let remaining = styled.length - start
                var count = remaining
                if index + 1 < slots.count {
                    let total = CTLineCreateWithAttributedString(styled)
                    let width = CTLineGetTypographicBounds(total, nil, nil, nil)
                    let share = slot.width / (slot.width + slots[index + 1].width)
                    let suggested = CTTypesetterSuggestLineBreak(typesetter, start, width * share)
                    // A very short final slot should not force a whole word into a few pixels.
                    if suggested > 0, share < 0.91 { count = min(suggested, remaining) }
                }
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                start += count
                let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                guard !ink.isEmpty else { continue }
                scale = min(scale, slot.width / ink.width, target / ink.height)
                let x = block.trailing ? slot.maxX - ink.width : (block.centered ? slot.midX - ink.width / 2 : slot.minX)
                result.append((line, CGPoint(x: x - ink.minX, y: slot.midY + ink.midY)))
            }
            guard !result.isEmpty, !(0.975...1.005).contains(scale) else { break }
            fontSize = max(1, min(block.lineHeight * 1.45, fontSize * scale))
        }
        return result
    }

    func draw(in context: CGContext) {
        if let paragraph { paragraph.draw(); return }
        guard !frame.isEmpty else { return }
        if lines.isEmpty {
            text.draw(with: frame, options: .usesLineFragmentOrigin)
            return
        }
        for (line, origin) in lines {
            context.saveGState()
            context.translateBy(x: origin.x, y: origin.y)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            context.textPosition = .zero
            CTLineDraw(line, context)
            context.restoreGState()
        }
    }
}
