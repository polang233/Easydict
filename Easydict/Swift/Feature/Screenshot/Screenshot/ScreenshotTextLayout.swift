// Layout and styling of text over the captured image.

import AppKit

/// All geometry is in image points, measured from the top left.
struct PreviewTextBlock {
    var text: String
    var rect: CGRect
    var sources: [EZRecognizedTextObservation]
    var fragments: [CGRect]
    var rows: [CGRect]
    var lineHeight: CGFloat
    var isAloneOnRow = true
    var centered = false

    static func layout(_ observations: [EZRecognizedTextObservation], size: CGSize, separator: String,
                       leftToRight: Bool) -> [Self] {
        let fragments = observations.compactMap { observation -> Self? in
            let box = observation.boundingBox
            let rect = CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
                              width: box.width * size.width, height: box.height * size.height)
            guard !rect.isEmpty, !observation.firstText.isEmpty else { return nil }
            return Self(text: observation.firstText, rect: rect, sources: [observation],
                        fragments: [rect], rows: [rect], lineHeight: rect.height)
        }.sorted { $0.rect.midY < $1.rect.midY }
        guard !fragments.isEmpty else { return [] }
        let heights = fragments.map(\.lineHeight).sorted()
        let typicalHeight = heights[heights.count / 2]
        var bands: [[Self]] = []
        for fragment in fragments {
            if let anchor = bands.last?.first,
               fragment.rect.midY - anchor.rect.midY < min(fragment.lineHeight, anchor.lineHeight) * 0.45 {
                bands[bands.count - 1].append(fragment)
            } else {
                bands.append([fragment])
            }
        }

        var blocks: [Self] = []
        var previousBandWasSingle = false
        for band in bands {
            var row: [Self] = []
            for fragment in band.sorted(by: { $0.rect.minX < $1.rect.minX }) {
                if leftToRight, let last = row.last {
                    let gap = fragment.rect.minX - last.rect.maxX
                    let height = min(fragment.lineHeight, last.lineHeight)
                    if abs(gap) <= height * 0.65 {
                        let index = row.count - 1
                        row[index].text += separator + fragment.text
                        row[index].rect = last.rect.union(fragment.rect)
                        row[index].rows = [row[index].rect]
                        row[index].sources += fragment.sources
                        row[index].fragments.append(fragment.rect)
                        continue
                    }
                }
                row.append(fragment)
            }
            if leftToRight, previousBandWasSingle, row.count == 1, let next = row.first,
               let last = blocks.last, last.continues(with: next.rect) {
                let index = blocks.count - 1
                blocks[index].text += separator + next.text
                blocks[index].rect = last.rect.union(next.rect)
                blocks[index].rows.append(next.rect)
                blocks[index].sources += next.sources
                blocks[index].fragments += next.fragments
            } else {
                for index in row.indices { row[index].isAloneOnRow = row.count == 1 }
                blocks += row
            }
            previousBandWasSingle = row.count == 1
        }

        // Infer the local column from nearby wrapped prose, even in an off-center crop.
        let paragraphs = blocks.filter { $0.rows.count > 1 }
        for index in blocks.indices {
            let block = blocks[index]
            let rowHeights = block.rows.map(\.height).sorted()
            let height = rowHeights[rowHeights.count / 2]
            blocks[index].lineHeight = (0.75 ... 1.28).contains(height / typicalHeight) ? typicalHeight : height
            guard block.isAloneOnRow, block.rows.count == 1 else { continue }
            blocks[index].centered = paragraphs.contains { paragraph in
                let column = paragraph.rect
                let verticalGap = max(column.minY - block.rect.maxY, block.rect.minY - column.maxY)
                return verticalGap >= 0 && verticalGap < height * 10
                    && block.rect.minX - column.minX > height * 2 && column.maxX - block.rect.maxX > height * 2
                    && abs(column.midX - block.rect.midX) < column.width * 0.16
            }
        }
        return blocks
    }

    /// Keep adjacent words of a similar color in one translation request.
    func colorRuns(samples: ScreenshotColorSampler?, separator: String) -> [(text: String, color: NSColor)] {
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
            let string = source.firstText as NSString
            let background = samples?.color(near: fragments[index]) ?? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            let light = background.brightnessComponent > 0.55 ? CGFloat(0) : 1
            let fallback = samples?.ink(in: source.boundingBox, background: background)
                ?? NSColor(srgbRed: light, green: light, blue: light, alpha: 1)
            var end = 0
            for word in source.words ?? [] {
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
            && max(previous.height, next.height) <= height * 1.55 && previous.width >= height * 10
            && leftOffset >= -height * (rows.count == 1 ? 1.65 : 0.4) && leftOffset <= height * 0.4
    }
}

struct TranslatedRegion {
    let masks: [(rect: CGRect, color: NSColor)]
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

    init(block: PreviewTextBlock, translation: NSAttributedString, samples: ScreenshotColorSampler?) {
        masks = block.fragments.map { rect in
            let color = samples?.color(near: rect) ?? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
            return (rect.insetBy(dx: -rect.height * 0.13, dy: -rect.height * 0.2), color)
        }
        let style = NSMutableParagraphStyle()
        style.alignment = block.centered ? .center : .natural
        if let first = block.rows.first, block.rows.count > 1 {
            let indent = first.minX - block.rect.minX
            if indent > block.lineHeight * 0.3 { style.firstLineHeadIndent = indent }
        }
        let height = block.lineHeight
        var box = block.rect.insetBy(dx: 0, dy: -height * 0.12)
        let single = block.rows.count == 1
        style.lineBreakMode = single ? .byClipping : .byWordWrapping
        var fontSize = height * 0.84
        var label: NSAttributedString
        var measured: CGRect
        repeat {
            let styled = NSMutableAttributedString(attributedString: translation)
            styled.addAttributes([.font: NSFont.systemFont(ofSize: fontSize), .paragraphStyle: style],
                                 range: NSRange(location: 0, length: styled.length))
            label = styled
            let constraint = CGSize(width: single ? .greatestFiniteMagnitude : box.width, height: .greatestFiniteMagnitude)
            measured = label.boundingRect(with: constraint, options: .usesLineFragmentOrigin)
            if measured.height <= box.height && measured.width <= box.width { break }
            fontSize *= 0.92
        } while fontSize >= height * 0.14
        if single {
            box.origin.y = box.midY - measured.height / 2
            box.size.height = measured.height
        }
        frame = box
        text = label
    }
}
