import Defaults
import Foundation
import OpenAI

/// OpenAI-compatible translation and image OCR using a model selected from the user's LM Studio server.
/// Add another instance to run a vision model for OCR beside a translation model.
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

    private func imageQuery(_ imageURL: String, prompt: String) -> ChatQuery {
        let message: ChatQuery.ChatCompletionMessageParam = .user(.init(content: .contentParts([
            .text(.init(text: prompt)),
            .image(.init(imageUrl: .init(url: imageURL, detail: nil))),
        ])))
        return makeChatQuery(messages: [message])
    }
}
