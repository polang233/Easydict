import Foundation

/// PaddleOCR-VL returns task-specific tokens instead of a general chat response.
enum PaddleOCR {
    static func matches(_ model: String) -> Bool {
        model.lowercased().filter(\.isLetter).contains("paddleocrvl")
    }

    /// One cell marker per column, including the empty continuations of merged cells.
    /// Markdown has no spans, so keep the value at the top left without shifting later columns.
    static func markdown(_ source: String) throws -> String {
        let malformed = QueryError(type: .noResult, message: String(localized: "capture.extract.invalid_table"))
        let cell = try NSRegularExpression(pattern: #"<([felux])cel>"#)
        var rows: [[String]] = []
        for fragment in source.components(separatedBy: "<nl>") {
            let line = fragment.trimmingCharacters(in: .whitespacesAndNewlines) as NSString
            guard line.length > 0 else { continue }
            let markers = cell.matches(in: line as String, range: NSRange(location: 0, length: line.length))
            guard markers.first?.range.location == 0 else { throw malformed }
            var row: [String] = []
            for (index, marker) in markers.enumerated() {
                let start = NSMaxRange(marker.range)
                let end = index + 1 == markers.count ? line.length : markers[index + 1].range.location
                let value = line.substring(with: NSRange(location: start, length: end - start))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "|", with: "\\|")
                    .replacingOccurrences(of: "\n", with: "<br>")
                let kind = line.substring(with: marker.range(at: 1))
                guard kind == "f" || value.isEmpty else { throw malformed }
                if (kind == "l" || kind == "x") && index == 0 { throw malformed }
                if (kind == "u" || kind == "x") && rows.isEmpty { throw malformed }
                row.append(value)
            }
            guard rows.isEmpty || row.count == rows.first?.count else { throw malformed }
            rows.append(row)
        }
        guard let first = rows.first, rows.count >= 2 else { throw malformed }
        rows.insert(Array(repeating: "---", count: first.count), at: 1)
        return rows.map { "| " + $0.joined(separator: " | ") + " |" }.joined(separator: "\n")
    }

    /// Each line ends in four (x, y) pairs on a 0...1000 grid with a top-left origin.
    /// Reject partial records to avoid covering unrelated pixels or copying location tokens.
    static func observations(_ source: String) throws -> [EZRecognizedTextObservation] {
        let invalid = QueryError(type: .noResult, message: String(localized: "capture.paddle.no_positions"))
        let marker = try NSRegularExpression(pattern: #"<\|LOC_([0-9]{1,4})\|>"#)
        let input = source as NSString
        let tokens = marker.matches(in: source, range: NSRange(location: 0, length: input.length))
        guard !tokens.isEmpty, tokens.count.isMultiple(of: 8) else { throw invalid }
        var output: [EZRecognizedTextObservation] = []
        var offset = 0
        for base in stride(from: 0, to: tokens.count, by: 8) {
            let label = input.substring(with: NSRange(location: offset, length: tokens[base].range.location - offset))
                .replacingOccurrences(of: "<|TEXT_START|>", with: "")
                .replacingOccurrences(of: "<|TEXT_END|>", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty, !label.contains("<|LOC_") else { throw invalid }
            var xMin: CGFloat = 1, yMin: CGFloat = 1, xMax: CGFloat = 0, yMax: CGFloat = 0
            for index in base ..< base + 8 {
                let token = tokens[index]
                if index > base {
                    let gap = input.substring(with: NSRange(location: offset, length: token.range.location - offset))
                    guard gap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid }
                }
                guard let value = Int(input.substring(with: token.range(at: 1))), value <= 1000 else { throw invalid }
                let position = CGFloat(value) / 1000
                if index.isMultiple(of: 2) {
                    xMin = min(xMin, position)
                    xMax = max(xMax, position)
                } else {
                    yMin = min(yMin, 1 - position)
                    yMax = max(yMax, 1 - position)
                }
                offset = NSMaxRange(token.range)
            }
            guard xMax > xMin, yMax > yMin else { throw invalid }
            output.append(EZRecognizedTextObservation(
                topLeft: CGPoint(x: xMin, y: yMax), topRight: CGPoint(x: xMax, y: yMax),
                bottomRight: CGPoint(x: xMax, y: yMin), bottomLeft: CGPoint(x: xMin, y: yMin),
                uuid: UUID(), confidence: 0, topCandidates: [EZRecognizedText(string: label, confidence: 0)]
            ))
        }
        guard input.substring(from: offset).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid }
        return output
    }
}
