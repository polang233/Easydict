// Optional local extraction is independent of the translation model and the main OCR service.

import AppKit
import OpenAI

extension LMStudioService {
    enum Extraction {
        case text
        case table
        case formula
        case spotting

        func prompt(for model: String) -> String {
            if PaddleOCR.matches(model) {
                switch self {
                case .text: return "OCR:"
                case .table: return "Table Recognition:"
                case .formula: return "Formula Recognition:"
                case .spotting: return "Spotting:"
                }
            }
            switch self {
            case .text: return "Extract the text in the image."
            case .table: return "Extract the table as a Markdown table. Preserve every cell exactly."
            case .formula, .spotting: return ""
            }
        }

        func clean(_ response: String) throws -> String {
            var text = response.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("<md>"), text.hasSuffix("</md>") {
                text = String(text.dropFirst(4).dropLast(5)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !text.isEmpty else { throw QueryError(type: .noResult) }
            guard self == .table else { return text }
            var lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            if lines.count >= 2, lines.first?.hasPrefix("```") == true, lines.last == "```" {
                lines.removeFirst()
                lines.removeLast()
            }
            if lines.first?.hasPrefix("<fcel>") == true || lines.first?.hasPrefix("<ecel>") == true {
                return try PaddleOCR.markdown(lines.joined(separator: "\n"))
            }
            let divider = #"^\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?$"#
            guard lines.count >= 2, lines.allSatisfy({ $0.contains("|") }),
                  lines[1].range(of: divider, options: .regularExpression) != nil else {
                throw QueryError(type: .noResult, message: String(localized: "capture.extract.invalid_table"))
            }
            return lines.joined(separator: "\n")
        }
    }

    /// Metadata requests do not load models. Only offer models that advertise image input.
    func localVisionModels() async throws -> [String] {
        struct Catalog: Decodable {
            struct Model: Decodable {
                struct Capabilities: Decodable { let vision: Bool? }
                let key: String
                let capabilities: Capabilities?
            }
            let models: [Model]
        }
        let url = try localEndpoint().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("api/v1/models")
        var request = URLRequest(url: url, timeoutInterval: 4)
        if !apiKey.isEmpty { request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization") }
        let data = try await localData(request)
        let catalog = try JSONDecoder().decode(Catalog.self, from: data)
        return catalog.models.filter { $0.capabilities?.vision == true }.map(\.key).sorted()
    }

    /// Use a request-scoped model so choosing a vision model never changes the translator's defaults.
    @MainActor
    func extract(_ image: NSImage, with modelID: String, as mode: Extraction) async throws -> String {
        let url = try localEndpoint()
        let prompt = mode.prompt(for: modelID)
        guard !prompt.isEmpty else { throw QueryError(type: .unsupportedQueryType) }
        try Task.checkCancellation()
        let query = try imageQuery(ocrImageDataURL(image), prompt: prompt, extractionModel: modelID)
        let request = try makeNonStreamingChatRequest(query: query, url: url, apiKey: apiKey)
        let data = try await localData(request)
        let result = try JSONDecoder().decode(ChatResult.self, from: data)
        guard let choice = result.choices.first, let content = choice.message.content else {
            throw QueryError(type: .noResult)
        }
        guard choice.finishReason == "stop" else {
            throw QueryError(type: .api, message: String(localized: "capture.extract.incomplete"))
        }
        return try mode.clean(content)
    }

    var hasLocalEndpoint: Bool { (try? localEndpoint()) != nil }

    private func localEndpoint() throws -> URL {
        guard let url = URL(string: endpoint), ["http", "https"].contains(url.scheme?.lowercased()),
              ["127.0.0.1", "localhost", "[::1]"].contains(url.host?.lowercased()),
              url.path == "/v1/chat/completions", url.user == nil, url.password == nil else {
            throw QueryError(type: .parameter, message: String(localized: "capture.extract.local_only"))
        }
        return url
    }

    private func localData(_ request: URLRequest) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw QueryError(type: .api, message: String(localized: "capture.extract.failed"))
        }
        return data
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> ()
        ) {
            completionHandler(nil)
        }
    }
}
