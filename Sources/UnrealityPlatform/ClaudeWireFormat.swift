import Foundation
import UnrealityCore

// Claude Messages API request and response bodies (#34). Internal: only
// `ClaudeAIClient` builds and reads them.
//
// Text only: every content block the request can encode is
// `{"type": "text", "text": ...}`. There is no image, document or base64
// field, so a screenshot cannot be encoded even by mistake.

struct ClaudeRequestBody: Encodable, Equatable {
    struct Message: Encodable, Equatable {
        let role: String
        let content: [TextBlock]
    }

    struct TextBlock: Encodable, Equatable {
        let type = "text"
        let text: String
    }

    let model: String
    let maxTokens: Int
    let system: String?
    let messages: [Message]
    /// `output_config.effort`, when the request sets one.
    let effort: String?

    init(model: String, request: AIRequest) {
        self.model = model
        maxTokens = request.maxTokens
        system = request.system
        effort = request.effort?.rawValue
        messages = request.messages.map {
            Message(role: $0.role.rawValue, content: [TextBlock(text: $0.text)])
        }
    }

    enum CodingKeys: String, CodingKey {
        case model, system, messages
        case maxTokens = "max_tokens"
        case outputConfig = "output_config"
    }

    private enum OutputConfigKeys: String, CodingKey {
        case effort
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(model, forKey: .model)
        try container.encode(maxTokens, forKey: .maxTokens)
        try container.encodeIfPresent(system, forKey: .system)
        try container.encode(messages, forKey: .messages)
        if let effort {
            var output = container.nestedContainer(keyedBy: OutputConfigKeys.self, forKey: .outputConfig)
            try output.encode(effort, forKey: .effort)
        }
    }
}

struct ClaudeResponseBody: Decodable {
    struct Block: Decodable {
        let type: String
        let text: String?
    }

    struct Usage: Decodable {
        let inputTokens: Int
        let outputTokens: Int
    }

    let model: String
    let content: [Block]
    let stopReason: String?
    let usage: Usage

    /// Response and error bodies use snake_case keys.
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}

/// `{"type": "error", "error": {"type": ..., "message": ...}}`. Only the
/// error type and the spend-limit code are read; the message can quote the
/// request, so it is never decoded.
struct ClaudeErrorBody: Decodable {
    struct Details: Decodable {
        let errorCode: String?
    }

    struct APIError: Decodable {
        let type: String?
        let details: Details?
    }

    let error: APIError?
}
