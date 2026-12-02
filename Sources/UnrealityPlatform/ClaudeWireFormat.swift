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
    /// Server-side refusal fallback: if the model declines, the API reruns
    /// the request on another Claude model it chooses.
    let fallbacks = "default"

    init(model: String, request: AIRequest) {
        self.model = model
        maxTokens = request.maxTokens
        system = request.system
        messages = request.messages.map {
            Message(role: $0.role.rawValue, content: [TextBlock(text: $0.text)])
        }
    }

    enum CodingKeys: String, CodingKey {
        case model, system, messages, fallbacks
        case maxTokens = "max_tokens"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(model, forKey: .model)
        try container.encode(maxTokens, forKey: .maxTokens)
        try container.encodeIfPresent(system, forKey: .system)
        try container.encode(messages, forKey: .messages)
        try container.encode(fallbacks, forKey: .fallbacks)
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

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case outputTokens = "output_tokens"
        }
    }

    let model: String
    let content: [Block]
    let stopReason: String?
    let usage: Usage

    enum CodingKeys: String, CodingKey {
        case model, content, usage
        case stopReason = "stop_reason"
    }
}

/// `{"type": "error", "error": {"type": ..., "message": ...}}`. Only the
/// error type and the spend-limit code are read; the message can quote the
/// request, so it is never decoded.
struct ClaudeErrorBody: Decodable {
    struct Details: Decodable {
        let errorCode: String?

        enum CodingKeys: String, CodingKey {
            case errorCode = "error_code"
        }
    }

    struct APIError: Decodable {
        let type: String?
        let details: Details?
    }

    let error: APIError?
}
