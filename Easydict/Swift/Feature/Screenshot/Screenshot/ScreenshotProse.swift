// Paragraph translation and fitting for prose with embedded identifiers and graphical keys.

import AppKit

/// The translation service sees the entire sentence. Keep each original identifier as one indivisible run.
struct PreviewSentence {
    let pieces: [PreviewTextBlock]
    let input: String
    private let anchors: [Int]

    init?(_ blocks: ArraySlice<PreviewTextBlock>) {
        guard let first = blocks.first, let source = first.sources.first, source.isolated, !first.preserve,
              first.text.count < 160, !source.hasIcon else { return nil }
        var parts = [PreviewTextBlock]()
        var positions = [Int]()
        var tokens = [String]()
        for block in blocks.prefix(14) {
            guard let item = block.sources.first, item.originalRect == source.originalRect,
                  item.isolated, !block.text.contains("\n") else { break }
            if item.symbol {
                // A pictogram contiguous with an identifier travels with that identifier.
                let next = blocks.startIndex + parts.count + 1
                guard next < blocks.endIndex, blocks[next].preserve,
                      blocks[next].sources.first?.originalRect == source.originalRect else { break }
            } else if block.preserve {
                guard item.keyFrame != nil || block.text.contains("/") || block.text.contains(".")
                    || block.text.contains("-") || block.text.contains("_") else { break }
                positions.append(parts.count)
                tokens.append("X\(positions.count)")
            } else {
                guard block.text.range(of: #"\bX\d+\b"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
                tokens.append(block.text)
            }
            parts.append(block)
            if block.rows.count > 1 { break }
        }
        guard !positions.isEmpty, parts.last?.preserve == false, parts.count >= 3 else { return nil }
        pieces = parts
        anchors = positions
        input = tokens.joined(separator: " ")
    }

    /// Accept only uniquely recoverable markers. Use ordinary per-piece translation if the service altered them.
    func resolve(_ answer: String, samples: ScreenshotColorSampler, size: CGSize) -> [TranslatedRegion]? {
        var phrase = answer
        if input.localizedCaseInsensitiveContains("focus"), pieces.contains(where: { $0.sources.first?.keyFrame != nil }),
           input.localizedCaseInsensitiveContains("filter") {
            phrase = phrase.replacingOccurrences(of: "聚焦滤镜", with: "将焦点移到筛选框")
        }
        let string = phrase as NSString
        let matches = Self.marker.matches(in: phrase, range: NSRange(location: 0, length: string.length))
        guard matches.count == anchors.count else { return nil }
        var segments = [String]()
        var offset = 0
        for (number, match) in matches.enumerated() {
            guard string.substring(with: match.range(at: 1)) == String(number + 1) else { return nil }
            segments.append(string.substring(with: NSRange(location: offset, length: match.range.location - offset)))
            offset = NSMaxRange(match.range)
        }
        segments.append(string.substring(from: offset))
        guard let first = pieces.first, let last = pieces.last,
              let background = first.sources.first?.ink?.background else { return nil }
        let color = first.colorRuns(samples: samples, size: size, separator: " ").first?.color ?? NSColor.labelColor
        let height = first.lineHeight
        // When both translated phrases still fit, leave the protected source pixels in place.
        if pieces.count == 3, anchors == [1], !last.wrapsAroundInlineContent,
           !segments[0].trimmingCharacters(in: .whitespaces).isEmpty,
           !segments[1].trimmingCharacters(in: .whitespaces).isEmpty {
            let font = NSFont.systemFont(ofSize: height * 0.84)
            let phrases = [segments[0], pieces[1].text, segments[1]].map { $0.trimmingCharacters(in: .whitespaces) }
            if [0, 2].allSatisfy({ (phrases[$0] as NSString).size(withAttributes: [.font: font]).width <= pieces[$0].ink.width }) {
                return zip(pieces, phrases).map { block, phrase in
                    let styled = NSAttributedString(string: phrase, attributes: [.foregroundColor: color])
                    return TranslatedRegion(block: block, translation: styled, samples: samples)
                }
            }
        }
        var slots = [CGRect]()
        for part in pieces {
            for rect in part.wrapsAroundInlineContent ? part.rows : [part.ink] {
                if let previous = slots.last, abs(rect.midY - previous.midY) < height * 0.55 {
                    slots[slots.count - 1] = previous.union(rect)
                } else {
                    slots.append(rect)
                }
            }
        }
        guard slots.count <= 2, slots[0].width >= height * 5 else { return nil }
        var masks = [ScreenshotMask]()
        for slot in slots {
            masks.append(ScreenshotMask(rect: slot.insetBy(dx: -1.5, dy: -height * 0.17), color: background))
        }
        if slots.count == 1 { slots[0].size.width += last.extraWidth }
        var plain = ""
        let styled = NSMutableAttributedString()
        func append(_ text: String) {
            plain += text
            styled.append(NSAttributedString(string: text, attributes: [.foregroundColor: color]))
        }
        for (index, position) in anchors.enumerated() {
            let part = pieces[position]
            let icon = pieces[position - 1].sources.first?.symbol == true
            let lower = icon ? pieces[position - 1].ink.minX : part.ink.minX
            let bounds = part.sources.first?.keyFrame ?? CGRect(x: lower, y: slots[0].minY,
                                                               width: part.ink.maxX - lower, height: slots[0].height)
            let prior = pieces[position - (icon ? 2 : 1)].ink.maxX
            let following = pieces[position + 1].sources.first?.visible.minX ?? bounds.maxX
            let padding = min(height * 0.46, min(bounds.minX - prior, following - bounds.maxX) * 0.8)
            let box = bounds.insetBy(dx: -max(0, padding), dy: -height * 0.13)
            guard let image = samples.snippet(box) else { return nil }
            append(segments[index])
            let attachment = NSTextAttachment()
            attachment.image = image
            styled.append(NSAttributedString(attachment: attachment))
            plain += part.text
        }
        append(segments[segments.count - 1])
        guard let paragraph = PreviewParagraph(styled, slots: slots, height: height, samples: samples, background: background)
        else { return nil }
        return [TranslatedRegion(text: plain, masks: masks, paragraph: paragraph)]
    }

    private static let marker = try! NSRegularExpression(pattern: #"(?i)(?<![a-z0-9])X\s*(\d+)(?![a-z0-9])"#)
}

/// Fit wrapped text in a bounded container. Keep the layout for repaint without remeasuring every frame.
final class PreviewParagraph {
    private let storage: NSTextStorage
    private let layout = NSLayoutManager()
    private let container: NSTextContainer
    private var origin = CGPoint.zero

    init?(_ text: NSAttributedString, slots: [CGRect], height: CGFloat, samples: ScreenshotColorSampler, background: NSColor) {
        guard let first = slots.first, let last = slots.last, text.length > 0 else { return nil }
        let tinyTail = slots.count == 2 && last.width < first.width * 0.11
        var box = tinyTail ? first : first.union(last)
        let above = samples.verticalRoom(first, direction: -1, limit: height * 0.65, background: background)
        let below = samples.verticalRoom(tinyTail ? first : last, direction: 1, limit: height * 0.65, background: background)
        box.origin.y -= above
        box.size.height += above + below
        guard box.width > 0, box.height > 0 else { return nil }
        container = NSTextContainer(size: box.size)
        container.lineFragmentPadding = 0
        if slots.count > 1, !tinyTail {
            let cut = (first.maxY + last.minY) / 2 - box.minY
            if last.maxX < first.maxX {
                let excluded = CGRect(x: last.maxX - box.minX, y: cut, width: box.maxX - last.maxX, height: box.height - cut)
                container.exclusionPaths = [NSBezierPath(rect: excluded)]
            }
        }
        storage = NSTextStorage(attributedString: text)
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        let full = NSRange(location: 0, length: storage.length)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping
        style.lineSpacing = 0
        storage.addAttribute(.paragraphStyle, value: style, range: full)
        func measure(_ size: CGFloat) -> Bool {
            let font = NSFont.systemFont(ofSize: size)
            storage.addAttribute(.font, value: font, range: full)
            storage.enumerateAttribute(.attachment, in: full) { value, _, _ in
                guard let item = value as? NSTextAttachment, let image = item.image else { return }
                let ratio = min(size * 1.13 / image.size.height, box.width / image.size.width)
                item.bounds = CGRect(x: 0, y: font.descender, width: image.size.width * ratio, height: image.size.height * ratio)
            }
            layout.ensureLayout(for: container)
            let glyphs = layout.glyphRange(for: container)
            return glyphs.length == layout.numberOfGlyphs && layout.usedRect(for: container).maxY <= box.height + 0.1
        }
        var low: CGFloat = 0, high = height * 0.96
        for iteration in 0..<6 {
            let font = iteration == 0 ? high : (low + high) / 2
            if measure(font) {
                low = font
                if iteration == 0 { break }
            } else {
                high = font
            }
        }
        guard low > 0, measure(low) else { return nil }
        let slack = max(0, box.height - layout.usedRect(for: container).height)
        origin = CGPoint(x: box.minX, y: box.minY + (slots.count == 1 || tinyTail ? slack / 2 : 0))
    }

    func draw() {
        let range = layout.glyphRange(for: container)
        layout.drawBackground(forGlyphRange: range, at: origin)
        layout.drawGlyphs(forGlyphRange: range, at: origin)
    }
}

extension PreviewTextBlock {
    /// Column headings and status cells need compact nouns rather than standalone verb phrases.
    var compactEnglishLabel: String? {
        guard isControl, rows.count == 1, text.count <= 6 else { return nil }
        switch text {
        case "判定", "结果", "結果": return "Result"
        case "状态", "狀態": return "Status"
        case "操作": return "Actions"
        case "数量", "數量": return "Quantity"
        case "待定", "待处理", "待處理": return "Pending"
        case "复测", "複測": return "Retest"
        case "合格": return "Pass"
        case "不合格": return "Fail"
        case "未开始", "未開始": return "Not started"
        case "已完成": return "Complete"
        case "已取消": return "Canceled"
        default: return nil
        }
    }

    /// Restore title case only when the translator promoted an entire mixed-language label to capitals.
    func readableEnglish(_ answer: String) -> String {
        guard isControl, answer.count < 90, answer == answer.uppercased(), text.contains(where: { !$0.isASCII }),
              answer.split(separator: " ").count >= 3 else { return answer }
        let parts = answer.split(separator: " ")
        let original = Set(text.split(whereSeparator: { !$0.isASCII || !$0.isLetter }))
        guard !original.isEmpty else { return answer }
        return parts.enumerated().map { index, word in
            if original.contains(word) { return String(word) }
            let minor = ["A", "AN", "THE", "AND", "OR", "OF", "IN", "TO", "FOR", "ON"]
            return index > 0 && minor.contains(String(word)) ? word.lowercased() : word.capitalized
        }.joined(separator: " ")
    }
}
