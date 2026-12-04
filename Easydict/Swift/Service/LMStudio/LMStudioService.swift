import Foundation

/// OpenAI-compatible translation using a model selected from the user's LM Studio server.
final class LMStudioService: BaseOpenAIService {
    override func name() -> String { "LM Studio" }
    override func serviceType() -> ServiceType { .lmStudio }
    override func apiKeyRequirement() -> ServiceAPIKeyRequirement { .none }
    override var defaultEndpoint: String { "http://127.0.0.1:1234/v1/chat/completions" }
    override var defaultModels: [String] { [] }
    override var modelIdleTTL: Int? { 1 }
    override var supportsStreamingToggle: Bool { true }

    override func validateChatStreamRequest() throws -> URL {
        guard !model.isEmpty else {
            throw QueryError(type: .parameter, message: NSLocalizedString("capture.lm.select", comment: ""))
        }
        return try super.validateChatStreamRequest()
    }

    override func configurationListItems() -> Any {
        StreamConfigurationView(service: self, showStreamingToggle: true)
    }
}
