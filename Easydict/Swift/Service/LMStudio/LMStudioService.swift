import AppKit
import Defaults
import Foundation
import OpenAI

/// OpenAI-compatible translation and image OCR using a model selected from the user's LM Studio server.
/// The local OCR model is independent of the translator, including on duplicated services.
final class LMStudioService: BaseOpenAIService {
    override func name() -> String {
        let serviceName = Defaults[super.nameKey]
        return serviceName.isEmpty ? "LM Studio" : serviceName
    }

    override func serviceType() -> ServiceType { .lmStudio }
    override func apiKeyRequirement() -> ServiceAPIKeyRequirement { .none }
    override func supportsOCR() -> Bool { true }
    override var defaultEndpoint: String { "http://127.0.0.1:1234/v1/chat/completions" }
    override var defaultModels: [String] { [] }
    override var modelIdleTTL: Int? { 1 }
    override var supportsStreamingToggle: Bool { true }

    override func serviceTypeWithUniqueIdentifier() -> String {
        uuid.isEmpty ? ServiceType.lmStudio.rawValue : "\(ServiceType.lmStudio.rawValue)#\(uuid)"
    }

    override func isDuplicatable() -> Bool { true }

    override func isDeletable(_ type: EZWindowType) -> Bool { !uuid.isEmpty }

    override func validateChatStreamRequest() throws -> URL {
        guard !model.isEmpty else {
            throw QueryError(type: .parameter, message: NSLocalizedString("capture.lm.select", comment: ""))
        }
        return try super.validateChatStreamRequest()
    }

    /// DetectManager creates a fresh instance for each OCR request.
    var requestsLinePositions = false

    @nonobjc
    override func ocr(
        _ image: NSImage, from: Language, to: Language, onDelta: @escaping @Sendable (String) -> ()
    ) async throws -> EZOCRResult? {
        guard hasLocalEndpoint else {
            return try await super.ocr(image, from: from, to: to, onDelta: onDelta)
        }
        let selected = try await selectedOCRModel()
        let result = EZOCRResult()
        if requestsLinePositions, PaddleOCR.matches(selected) {
            let raw = try await extract(image, with: selected, as: .spotting)
            try Task.checkCancellation()
            if let lines = try? PaddleOCR.observations(raw) {
                result.raw = lines
                result.texts = lines.recognizedTexts
                result.mergedText = lines.simpleMergedText
            } else {
                // A malformed coordinate stream cannot be copied as body text.
                result.mergedText = try await extract(image, with: selected, as: .text)
            }
        } else {
            result.mergedText = try await extract(image, with: selected, as: .text)
        }
        try Task.checkCancellation()
        result.from = from == .auto ? AppleLanguageDetector().detectLanguage(text: result.mergedText) : from
        return result
    }

    private func selectedOCRModel() async throws -> String {
        let preference = Defaults[.lmStudioOCRModels][serviceTypeWithUniqueIdentifier()]
        let selected = preference ?? Defaults[modelKey]
        guard !selected.isEmpty, try await localVisionModels().contains(selected) else {
            throw QueryError(type: .parameter, message: String(localized: "capture.ocr.missing"))
        }
        return selected
    }

    override func recognizeImage(_ imageURL: String, prompt: String) async throws -> String {
        let endpoint = try validateChatStreamRequest()
        return try await requestChatText(query: imageQuery(imageURL, prompt: prompt), url: endpoint, apiKey: apiKey)
    }

    override func recognizeImage(
        _ imageURL: String, prompt: String, onDelta: @escaping @Sendable (String) -> ()
    ) async throws
        -> String {
        let endpoint = try validateChatStreamRequest()
        let transport = OpenAIStreamTransport(idleTTL: modelIdleTTL)
        let request = try transport.makeRequest(query: imageQuery(imageURL, prompt: prompt), url: endpoint, apiKey: apiKey)
        return try await transport.stream(request: request) { result in
            if let delta = result.choices.first?.delta.content { onDelta(delta) }
        }
    }

    override func configurationListItems() -> Any {
        StreamConfigurationView(service: self, showCustomNameSection: true, showStreamingToggle: true)
    }

    func imageQuery(_ imageURL: String, prompt: String, extractionModel: String? = nil) -> ChatQuery {
        typealias Part = ChatQuery.ChatCompletionMessageParam.UserMessageParam.Content.ContentPart
        let text = Part.text(.init(text: prompt))
        let image = Part.image(.init(imageUrl: .init(url: imageURL, detail: nil)))
        let imageFirst = PaddleOCR.matches(extractionModel ?? model)
        let message: ChatQuery.ChatCompletionMessageParam = .user(.init(content: .contentParts(
            imageFirst ? [image, text] : [text, image]
        )))
        if let extractionModel {
            return ChatQuery(messages: [message], model: extractionModel, maxCompletionTokens: imageFirst ? 4096 : nil, temperature: 0)
        }
        return makeChatQuery(messages: [message])
    }
}
