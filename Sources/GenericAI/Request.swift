import Foundation

public enum ToolChoice: Sendable, Hashable {
    case auto
    case none
    /// Model must call some tool (not supported by every model).
    case required
    case tool(String)
}

public enum ReasoningEffort: String, Sendable, Hashable {
    case minimal, low, medium, high, xhigh, max
}

/// Everything needed for one model call. Provider-neutral.
public struct ChatRequest: Sendable {
    public var model: String
    public var messages: [Message]
    public var tools: [Tool]
    public var toolChoice: ToolChoice?
    public var maxTokens: Int?
    public var temperature: Double?
    public var reasoning: ReasoningEffort?
    /// Extra top-level body fields, deep-merged into the provider JSON last.
    /// Escape hatch for any provider feature not modelled here.
    public var extra: [String: JSON]

    public init(model: String, messages: [Message], tools: [Tool] = [], toolChoice: ToolChoice? = nil,
                maxTokens: Int? = nil, temperature: Double? = nil, reasoning: ReasoningEffort? = nil,
                extra: [String: JSON] = [:]) {
        self.model = model
        self.messages = messages
        self.tools = tools
        self.toolChoice = toolChoice
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.reasoning = reasoning
        self.extra = extra
    }
}

public enum FinishReason: Sendable, Hashable {
    case stop, length, toolCalls, contentFilter
    case other(String)
}

public struct Usage: Sendable, Hashable {
    public var inputTokens = 0
    public var outputTokens = 0
    public var cachedInputTokens = 0
    public var reasoningTokens = 0

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cachedInputTokens: Int = 0, reasoningTokens: Int = 0) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
        self.reasoningTokens = reasoningTokens
    }

    public var totalTokens: Int { inputTokens + outputTokens }

    public static func + (a: Usage, b: Usage) -> Usage {
        Usage(inputTokens: a.inputTokens + b.inputTokens, outputTokens: a.outputTokens + b.outputTokens,
              cachedInputTokens: a.cachedInputTokens + b.cachedInputTokens,
              reasoningTokens: a.reasoningTokens + b.reasoningTokens)
    }
    public static func += (a: inout Usage, b: Usage) { a = a + b }
}

public struct ChatResponse: Sendable {
    /// The assistant message — append it to your history as-is.
    public var message: Message
    public var finishReason: FinishReason
    public var usage: Usage
    public var model: String?
    public var id: String?

    public init(message: Message, finishReason: FinishReason, usage: Usage = Usage(), model: String? = nil, id: String? = nil) {
        self.message = message
        self.finishReason = finishReason
        self.usage = usage
        self.model = model
        self.id = id
    }

    public var text: String { message.text }
    public var toolCalls: [ToolCall] { message.toolCalls }
    public var reasoningText: String { message.reasoning.map(\.text).joined() }
}

public enum StreamEvent: Sendable {
    case text(String)
    case reasoning(String)
    /// A complete tool call (emitted once its arguments are fully received).
    case toolCall(ToolCall)
    /// Final aggregated response. Always the last event.
    case done(ChatResponse)
}

public enum GenericAIError: Error, CustomStringConvertible {
    case missingAPIKey(String)
    case http(status: Int, body: String)
    case provider(String)
    case invalidResponse(String)
    case noResponse

    public var description: String {
        switch self {
        case .missingAPIKey(let p): "Missing API key for \(p)"
        case .http(let s, let b): "HTTP \(s): \(b)"
        case .provider(let m): "Provider error: \(m)"
        case .invalidResponse(let m): "Invalid response: \(m)"
        case .noResponse: "Stream ended without a response"
        }
    }
}

/// Accumulates streamed pieces into a final `ChatResponse`.
struct ResponseBuilder {
    var parts: [Part] = []
    var finish: FinishReason?
    var usage = Usage()
    var model: String?
    var id: String?

    mutating func text(_ s: String) {
        guard !s.isEmpty else { return }
        if case .text(let t)? = parts.last { parts[parts.count - 1] = .text(t + s) } else { parts.append(.text(s)) }
    }

    mutating func reasoning(_ s: String, format: String) {
        guard !s.isEmpty else { return }
        if case .reasoning(var r)? = parts.last, r.signature == nil {
            r.text += s
            parts[parts.count - 1] = .reasoning(r)
        } else {
            parts.append(.reasoning(Reasoning(s, format: format)))
        }
    }

    /// Attaches a signature to the trailing reasoning part (or creates an empty one).
    mutating func reasoningSignature(_ sig: String, format: String, id: String? = nil) {
        if case .reasoning(var r)? = parts.last, r.signature == nil {
            r.signature = sig
            r.id = id ?? r.id
            parts[parts.count - 1] = .reasoning(r)
        } else {
            parts.append(.reasoning(Reasoning("", signature: sig, format: format, id: id)))
        }
    }

    mutating func toolCall(_ c: ToolCall) { parts.append(.toolCall(c)) }

    func build() -> ChatResponse {
        let msg = Message(.assistant, parts: parts)
        var reason = finish ?? .stop
        if !msg.toolCalls.isEmpty, reason == .stop { reason = .toolCalls }
        return ChatResponse(message: msg, finishReason: reason, usage: usage, model: model, id: id)
    }
}

/// Arguments arrive as a JSON string in most APIs.
func parseArguments(_ s: String) -> JSON {
    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return [:] }
    return JSON(parsing: trimmed) ?? .string(trimmed)
}
