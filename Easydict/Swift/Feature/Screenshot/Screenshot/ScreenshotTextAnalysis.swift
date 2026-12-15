// Keep graphical controls and machine-readable text out of the translation request.

import AppKit

struct PreviewFragment {
    var text: String
    var rect: CGRect
    var words: [OCRWordBox]
    var ink: ScreenshotInk?
    var preserve = false
    var isolated = false
    var hasIcon = false
    let originalRect: CGRect
    var symbol = false
    var shortcutSuffix: String?
    var keyFrame: CGRect?
    private let imageWidth: CGFloat
    var correction: (original: String, replacement: String)?
    var visible: CGRect { ink?.bounds ?? rect }

    init?(_ line: EZRecognizedTextObservation, size: CGSize) {
        imageWidth = size.width
        let box = line.boundingBox
        let frame = CGRect(x: box.minX * size.width, y: (1 - box.maxY) * size.height,
                           width: box.width * size.width, height: box.height * size.height)
        guard !line.firstText.isEmpty, !frame.isInfinite, frame.minX.isFinite, frame.minY.isFinite,
              frame.width.isFinite, frame.height.isFinite, frame.width > 0, frame.height > 0 else { return nil }
        rect = frame.intersection(CGRect(origin: .zero, size: size))
        guard !rect.isNull, !rect.isEmpty else { return nil }
        originalRect = rect
        text = line.firstText
        let length = text.utf16.count
        words = (line.words ?? []).filter {
            $0.range.location >= 0 && $0.range.length > 0 && NSMaxRange($0.range) <= length
                && !$0.box.isEmpty && $0.box.width > 0 && $0.box.intersects(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
    }

    // A single file, path, slug, version, identifier, or a line of source code is best left intact.
    private static let literal = try! NSRegularExpression(
        pattern: #"^(?:[.。]\s*[a-zA-Z_][\w.-]*|(?:~?/|[A-Za-z]:\\)\S+|[\w.-]+(?:[/_][\w.:-]+)+\.?|"#
            + #"[A-Za-z0-9]+(?:[.-][\w-]+)+|[a-zA-Z]+[a-z][A-Z]\w*|[a-zA-Z]+\d+\w*|[a-fA-F0-9]{7,64}|"#
            + #"[A-Z]\+\+|[a-zA-Z]#|[^\p{L}]+)$"#
    )
    private static let code = try! NSRegularExpression(
        pattern: #"(?i)^(?:(?:func|def|let|const|var|import|return|if|guard|print|for|while|class|struct)\b.*[({=;（｛；]"#
            + #"|(?:\w+\s+)?-[a-z]+\s+https?://|(?:https?|file)://\S+$|[\w.]+\s*[=<>!]+\s*[\d("']|[a-z]\w{0,2}\s*=\s*$)"#
            + #"|&&|\|\||=>|!=|[<>]=|[｛{}｝].*[;；]"#
    )
    private static let shortcut = try! NSRegularExpression(
        pattern: #"(?<!\S)[(（\[]?(?:[A-Z/?]|Esc|Tab|Ctrl|Alt|Shift|Enter|Return|Space|F\d{1,2})[)）\]]?(?=\s|$)"#
    )
    private static let spacedFile = try! NSRegularExpression(
        pattern: #"(?i)^(?:[.。]\s*)?[a-z_][\w-]*(?:\.\s*[\w-]+)+$"#
    )
    private static let extensionGap = try! NSRegularExpression(
        pattern: #"(?i)(?<=[a-z0-9])\.\s+(?=(?:csv|json|xml|log|png|jpg|pdf|ini|md|ya?ml|txt|zip|toml|js|css|html|py|swift|sql|ts)\b)"#
    )
    private static let embedded = try! NSRegularExpression(
        pattern: #"(?<![a-zA-Z0-9])(?:(?:https?://|~?/)[a-zA-Z0-9_./?%:=&-]*[a-zA-Z0-9_-]|[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.:-]+"#
            + #"|[a-zA-Z_][a-zA-Z0-9_-]*\.\s?[a-z]{2,5}|[a-zA-Z]+(?:-[a-zA-Z]+)+|[a-fA-F0-9]{7,40}|[a-zA-Z]+\d{2,}"#
            + #"|[a-zA-Z]+[（(][\w-]+[)）][:：]|v?\d+(?:\.\d+){2,}|[0-9]+\s*[×x]\s*[0-9]+(?:\s*[a-zA-Z]{1,3})?)(?![a-zA-Z0-9])"#
    )
    private static let leading = try! NSRegularExpression(pattern: #"^([^\s]{1,3}(?:\s+[^\p{L}\d\s]{1,2})?)\s+(?=[\p{L}\d.])"#)
    private static let trailing = try! NSRegularExpression(pattern: #"\s+(?:[-–−⌄▾▼∨⌃]|[0-9]{1,3})$"#)
    private static let inlineSymbol = try! NSRegularExpression(pattern: #"(?<![a-zA-Z0-9])(?:[Qⓘ]|[①-⑳])(?=[\s\p{Han}])"#)

    private func matches(_ expression: NSRegularExpression) -> Bool {
        expression.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil
    }

    var isFileEntry: Bool {
        matches(Self.literal) && text.contains(where: \.isLetter)
            && (text.contains(".") || text.hasPrefix("。") || text.contains("_")
                || text.range(of: #"[a-z][A-Z]"#, options: .regularExpression) != nil)
    }

    /// Match icon-like tokens only when a separated group of pixels supports that interpretation.
    private mutating func trimControls(inRow: Bool) {
        guard let spans = ink?.spans, spans.count >= 2 else { return }
        let string = text as NSString
        let all = NSRange(location: 0, length: string.length)
        let height = rect.height
        var lower = 0, upper = string.length
        var left = rect.minX, right = rect.maxX
        if let match = Self.leading.firstMatch(in: text, range: all) {
            let token = string.substring(with: match.range(at: 1))
            let ambiguous = token.count == 1 && token != "I" && token != "A" && token != "a" && token.first?.isASCII == true
            let symbolic = token.rangeOfCharacter(from: .letters) == nil && !token.contains(where: \.isNumber)
            let mixed = token.count > 1 && token.filter { $0.isASCII && $0.isLetter }.count <= 1
                && token.contains { !$0.isASCII || (!$0.isLetter && !$0.isNumber) }
                && !token.contains(where: { $0.isASCII && $0.isNumber })
                && !["C++", "C#", "F#"].contains(token.uppercased())
            if !matches(Self.literal), ambiguous || symbolic || mixed || token == "a" {
                for index in 1..<min(4, spans.count) {
                    let width = spans[index - 1].maxX - spans[0].minX
                    let gap = spans[index].minX - spans[index - 1].maxX
                    guard width >= height * 0.45, width <= height * 1.42, gap >= height * (symbolic ? 0.21 : 0.275) else { continue }
                    let numeric = token.allSatisfy(\.isNumber)
                    if numeric || token == "a" {
                        guard inRow, width >= height * 0.63, gap >= height * 0.34 else { continue }
                    }
                    if !inRow, !symbolic, gap < height * 0.45 { continue }
                    if let first = words.first(where: { $0.range.location >= NSMaxRange(match.range) }),
                       abs(first.box.minX * imageWidth - spans[index].minX) > height * 0.84 { continue }
                    lower = NSMaxRange(match.range)
                    left = spans[index].minX
                    hasIcon = true
                    break
                }
            }
        }
        if let match = Self.trailing.firstMatch(in: text, range: all), match.range.location > lower,
           let tail = spans.last, let prior = spans.dropLast().last {
            let gap = tail.minX - prior.maxX
            let isNumber = string.substring(with: match.range).contains(where: \.isNumber)
            if gap > height * 0.46, tail.width < height * 0.95, !isNumber || hasIcon {
                right = prior.maxX
                upper = match.range.location
                hasIcon = true
            }
        }
        if hasIcon, right > left, upper > lower {
            let original = text
            self = slice(NSRange(location: lower, length: upper - lower), left: left, right: right)
            // Keep actual operators and trailing counters in plain text even when drawn from the original pixels.
            let prefix = string.substring(to: lower).trimmingCharacters(in: .whitespaces)
            if lower > 0, inRow || prefix.count == 1 && prefix.first?.isLowercase == true,
               !["+", "-", "−", "=", "#", "$", "×", "%"].contains(prefix) {
                let suffix = string.substring(from: upper)
                correction = (original, text + (suffix.contains(where: \.isNumber) ? suffix : ""))
            }
        }
    }

    private func slice(_ range: NSRange, left: CGFloat, right: CGFloat) -> Self {
        var piece = self
        let value = (text as NSString).substring(with: range)
        piece.text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = range.location + value.prefix(while: { $0.isWhitespace }).utf16.count
        piece.rect.origin.x = left
        piece.rect.size.width = right - left
        piece.words = words.compactMap { word in
            guard word.range.location >= start, NSMaxRange(word.range) <= NSMaxRange(range) else { return nil }
            return OCRWordBox(range: NSRange(location: word.range.location - start, length: word.range.length), box: word.box)
        }
        piece.isolated = true
        return piece
    }

    func analyze(samples: ScreenshotColorSampler?, size: CGSize, inRow: Bool, leftToRight: Bool, targetChinese: Bool) -> [Self] {
        var line = self
        line.ink = samples?.profile(rect)
        if leftToRight, text.count <= 54 {
            line.trimControls(inRow: inRow)
            if line.hasIcon { line.ink = samples?.profile(line.rect) }
        }
        if leftToRight, let samples, let ink = line.ink {
            line.repairFilename(samples, ink: ink, inRow: inRow)
        }
        if inRow, line.text.count <= 8, line.matches(Self.shortcut), let frame = samples?.keyFrames(in: rect).first {
            line.keyFrame = frame
            line.preserve = true
        }
        if inRow, line.text.count <= 3, ["（＞", "(＞", "〈〉", "‹›", "〈＞"].contains(line.text) {
            line.correction = (line.text, "")
            line.preserve = true
        }
        if line.hasIcon, let samples, let tail = line.words.last, tail.range.length == 1,
           NSMaxRange(tail.range) == line.text.utf16.count, let frame = samples.keyFrames(in: line.rect).last,
           abs(frame.midX - tail.box.midX * imageWidth) < rect.height * 0.5, let key = samples.keyLabel(in: frame) {
            line.text = (line.text as NSString).replacingCharacters(in: tail.range, with: key)
            line.correction = (text, line.text)
            line.preserve = true
        }
        let ideographs = line.text.unicodeScalars.filter { (0x3400...0x9FFF).contains($0.value) }.count
        let alreadyChinese = targetChinese && ideographs > 0
            && (ideographs >= 3 || ideographs * 3 >= line.text.count)
            && line.text.range(of: #"[\p{Hiragana}\p{Katakana}\p{Hangul}]"#, options: .regularExpression) == nil
        let breadcrumb = inRow && line.text.contains(" / ") && line.text.count < 48
        let clipped = inRow && line.text.count < 14 && (line.rect.maxX > size.width - rect.height * 0.25 || rect.minX < 1)
        if breadcrumb || clipped || line.matches(Self.literal) || line.matches(Self.code) || alreadyChinese {
            line.preserve = true
        }
        guard !line.preserve, leftToRight, !line.words.isEmpty, let samples else { return [line] }
        return line.splitLiterals(samples: samples)
    }

    /// Remove only OCR-inserted spaces, adjusting the UTF-16 word ranges at the same time.
    private mutating func repairFilename(_ samples: ScreenshotColorSampler, ink: ScreenshotInk, inRow: Bool) {
        let original = text
        if inRow, text.count <= 60, text.range(of: #"^(?:[.。]\s*)?[A-Za-z_][\w.-]*$"#, options: .regularExpression) != nil,
           samples.hasPeriod(rect, ink: ink) {
            let body = text.drop(while: { $0 == "." || $0 == "。" || $0.isWhitespace })
            text = "." + body
            preserve = true
        }
        if text.contains(". ") {
            let all = NSRange(location: 0, length: text.utf16.count)
            let gaps = Self.extensionGap.matches(in: text, range: all)
            for match in gaps.reversed() {
                let cut = NSRange(location: match.range.location + 1, length: match.range.length - 1)
                text = (text as NSString).replacingCharacters(in: cut, with: "")
                words = words.compactMap { word in
                    if NSMaxRange(word.range) <= cut.location { return word }
                    guard word.range.location >= NSMaxRange(cut) else { return nil }
                    return OCRWordBox(range: NSRange(location: word.range.location - cut.length,
                                                     length: word.range.length), box: word.box)
                }
            }
            if inRow, text.first == ".", matches(Self.spacedFile) {
                text = text.replacingOccurrences(of: ". ", with: ".")
                preserve = true
            }
        }
        if inRow, words.count == 2, text.utf16.count <= 48, let word = words.last,
           text.range(of: #"^[a-zA-Z_][a-zA-Z0-9_-]* [a-z]{2,5}$"#, options: .regularExpression) != nil,
           samples.hasPeriod(rect, ink: ink, near: word.box.minX * imageWidth) {
            text = text.replacingOccurrences(of: " ", with: ".")
            preserve = true
        }
        if text != original || (preserve && text.hasPrefix(".")) { correction = (original, text) }
    }

    /// Only split when the recognizer supplies local word bounds. Never interpolate character offsets in a proportional font.
    private func splitLiterals(samples: ScreenshotColorSampler) -> [Self] {
        let string = text as NSString
        let all = NSRange(location: 0, length: string.length)
        let spans = ink?.spans ?? []
        var cuts: [(NSRange, CGFloat, CGFloat)] = []
        let cjk = text.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        var keys: [NSRange: CGRect] = [:]
        var icons = Set<NSRange>()
        if matches(Self.shortcut), text.count > 2 {
            let tokens = Self.shortcut.matches(in: text, range: all)
            let frames = samples.keyFrames(in: rect)
            for match in tokens {
                let prior = words.last { NSMaxRange($0.range) <= match.range.location }
                let next = words.first { $0.range.location >= NSMaxRange(match.range) }
                let lower = (prior?.box.maxX ?? 0) * imageWidth
                let upper = (next?.box.minX ?? 1) * imageWidth
                let nearby = frames.filter { $0.midX > lower && $0.midX < upper }
                if nearby.count == 1, let frame = nearby.first {
                    keys[match.range] = frame
                    cuts.append((match.range, frame.minX, frame.maxX))
                }
            }
        }
        let expressions = cjk ? [Self.embedded, Self.inlineSymbol] : [Self.embedded]
        for expression in expressions {
            for match in expression.matches(in: text, range: all) {
                let value = string.substring(with: match.range)
                let icon = expression === Self.inlineSymbol
                if cjk, value.first?.isNumber == true, value.contains(".") { continue }
                if value.contains(". "), value.split(separator: " ").last?.count ?? 0 > 3 { continue }
                if !cjk, value.contains("-"), !value.contains("/"), !value.contains(".") { continue }
                let boxes = words.filter { NSIntersectionRange($0.range, match.range).length > 0 }
                guard let first = boxes.first, let last = boxes.last else { continue }
                var left = max(rect.minX, first.box.minX * imageWidth)
                var right = min(rect.maxX, last.box.maxX * imageWidth)
                guard right > left, right - left < rect.width * 0.97 else { continue }
                if icon {
                    guard let span = spans.first(where: { $0.minX <= (left + right) / 2 && $0.maxX >= (left + right) / 2 }),
                          span.width < rect.height * 1.12, span.width > rect.height * 0.44,
                          let color = samples.ink(in: first.box, background: ink?.background ?? .white),
                          color.saturationComponent > 0.42 else { continue }
                    icons.insert(match.range)
                    left = span.minX
                    right = span.maxX
                }
                if let start = spans.first(where: { $0.maxX > left + rect.height * 0.16 }),
                   abs(start.minX - left) < rect.height * 0.48 { left = start.minX }
                if let end = spans.last(where: { $0.minX < right - rect.height * 0.16 }),
                   abs(end.maxX - right) < rect.height * 0.48 { right = end.maxX }
                cuts.append((match.range, left, right))
            }
        }
        guard !cuts.isEmpty else { return [self] }
        var result: [Self] = []
        var start = 0, x = rect.minX
        func append(until end: Int, edge: CGFloat, preserve: Bool) {
            guard end > start, edge > x else { return }
            var part = slice(NSRange(location: start, length: end - start), left: x, right: edge)
            guard !part.text.isEmpty else { return }
            part.preserve = preserve || part.matches(Self.literal)
            if preserve {
                let range = NSRange(location: start, length: end - start)
                part.keyFrame = keys[range]
                part.symbol = icons.contains(range)
            }
            if !result.isEmpty { part.correction = nil }
            part.ink = samples.profile(part.rect, bounded: true)
            result.append(part)
        }
        for (range, left, right) in cuts.sorted(by: { $0.0.location < $1.0.location }) {
            guard range.location >= start, right > x, right > left else { continue }
            append(until: range.location, edge: left, preserve: false)
            start = range.location
            x = max(x, left)
            append(until: NSMaxRange(range), edge: right, preserve: true)
            start = NSMaxRange(range)
            x = right
        }
        append(until: string.length, edge: rect.maxX, preserve: false)
        // Repeated, overlapping or missing word boxes must never drop part of a sentence.
        let retained = result.map(\.text).joined().filter { !$0.isWhitespace }
        guard !result.isEmpty, retained == text.filter({ !$0.isWhitespace }) else { return [self] }
        if result.contains(where: \.symbol) {
            var cleaned = text
            for range in icons.sorted(by: { $0.location > $1.location }) {
                cleaned = (cleaned as NSString).replacingCharacters(in: range, with: "")
            }
            result[0].correction = (correction?.original ?? text, cleaned.replacingOccurrences(of: "  ", with: " "))
        }
        return result
    }
}

extension PreviewTextBlock {
    /// The OCR engine may normalize spaces, punctuation and paragraphs. Only patch unique whole matches.
    static func correctedText(_ original: String, blocks: [Self]) -> String {
        var result = original
        for change in blocks.flatMap(\.sources).compactMap(\.correction) {
            // OCR normalization may replace a bullet with a middle dot, or separate a fraction from its punctuation.
            let normalized = change.original.replacingOccurrences(of: "•", with: "·")
                .replacingOccurrences(of: #"(?<=\p{P})(?=\p{No})"#, with: " ", options: .regularExpression)
            let punctuation = change.original.replacingOccurrences(of: #"(?<=\p{P})(?=\p{P}|%|\p{No})"#,
                                                                  with: " ", options: .regularExpression)
            var keys = [change.original, normalized, punctuation]
            if change.original == "（＞" { keys.append("(＞") }
            if change.replacement.hasPrefix("."), !change.replacement.contains(" ") {
                let name = String(change.replacement.dropFirst())
                keys += ["。" + name, "。 " + name, ". " + name, change.replacement.replacingOccurrences(of: ".", with: ". ")]
            }
            if let suffix = change.replacement.last, change.replacement.hasSuffix(" " + String(suffix)),
               change.replacement.count >= 4, change.original.hasSuffix(change.replacement.dropLast(2)) {
                keys.append(String(change.replacement.dropLast(2)))
            }
            for key in keys where !key.isEmpty && key != change.replacement {
                guard let range = result.range(of: key, options: .literal) else { continue }
                let file = change.replacement.hasPrefix(".")
                let sentence = key.count > 12 && key.contains { !$0.isASCII }
                let tail = result[range.upperBound...]
                guard sentence || result[..<range.lowerBound].last?.isWhitespace != false ||
                    (file && key.hasPrefix(". ") && change.original.hasPrefix(".")),
                    sentence || tail.first?.isWhitespace != false || (file && tail.hasPrefix(". ")) else { continue }
                if let repeatRange = tail.range(of: key, options: .literal),
                   tail[repeatRange.upperBound...].first?.isWhitespace != false { continue }
                if change.replacement.hasPrefix("."), range.lowerBound > result.startIndex,
                   result[result.index(before: range.lowerBound)].isWhitespace == false {
                    result.replaceSubrange(range, with: " " + change.replacement)
                } else if change.replacement.isEmpty, range.lowerBound != result.startIndex,
                   result[result.index(before: range.lowerBound)] == " " {
                    result.removeSubrange(result.index(before: range.lowerBound)..<range.upperBound)
                } else {
                    result.replaceSubrange(range, with: change.replacement)
                }
                break
            }
        }
        return result
    }

    /// Short UI labels have ambiguous dictionary senses. Only resolve complete English controls.
    var simplifiedChineseLabel: String? {
        guard isControl, rows.count == 1, text.count <= 32 else { return nil }
        let key = text.lowercased()
        if let label = Self.labels[key] { return label }
        let tokens = key.split(separator: " ")
        if tokens.count == 2, tokens[0].first?.isNumber == true,
           tokens[0].allSatisfy({ $0.isNumber || $0 == "," || $0 == "." }),
           let noun = Self.counts[String(tokens[1])] {
            return "\(tokens[0]) \(noun)"
        }
        return nil
    }

    private static let counts = ["branches": "个分支", "tags": "个标签", "commits": "次提交", "files": "个文件", "items": "项"]
    private static let labels = [
        "refresh": "刷新", "actions": "操作", "agents": "智能体", "projects": "项目", "insights": "分析", "settings": "设置",
        "pin": "置顶", "unpin": "取消置顶", "watch": "关注", "unwatch": "取消关注", "public": "公开", "private": "私有",
        "sync": "同步", "sync fork": "同步分支", "contribute": "贡献", "add file": "添加文件", "go to file": "转到文件",
        "pull requests": "拉取请求", "code": "代码", "wiki": "维基", "forked from": "派生自", "about": "关于",
        "home": "首页", "cart": "购物车", "add to cart": "加入购物车", "new": "新", "filter": "筛选",
        "version": "版本", "upload": "上传", "search": "搜索", "search files": "搜索文件", "new folder": "新建文件夹",
        "last modified": "最后修改", "name": "名称", "stable": "稳定版", "save": "保存", "open": "打开",
        "close": "关闭", "share": "分享", "download": "下载", "edit": "编辑", "copy": "复制", "size": "尺寸",
    ]
}
