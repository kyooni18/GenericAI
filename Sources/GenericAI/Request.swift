import Foundation

public enum ToolChoice: Sendable, Hashable {
    case auto
    case none
    /// Model must call some tool (not supported by every model).
    case required
    case tool(String)
}

/// How hard the model should think. Open-ended: providers add levels (Codex has `ultra`),
/// so any string works; the common ones are predefined.
public struct ReasoningEffort: RawRepresentable, Sendable, Hashable, Comparable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public init(_ value: String) { self.rawValue = value }

    /// Thinking off (where the model allows it).
    public static let none: ReasoningEffort = "none"
    public static let minimal: ReasoningEffort = "minimal"
    public static let low: ReasoningEffort = "low"
    public static let medium: ReasoningEffort = "medium"
    public static let high: ReasoningEffort = "high"
    public static let xhigh: ReasoningEffort = "xhigh"
    public static let max: ReasoningEffort = "max"
    public static let ultra: ReasoningEffort = "ultra"

    static let ladder: [ReasoningEffort] = [.none, .minimal, .low, .medium, .high, .xhigh, .max, .ultra]

    /// Position on the standard ladder (unknown levels sort after `high`).
    public var rank: Int { Self.ladder.firstIndex(of: self) ?? 5 }
    public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
    public var description: String { rawValue }

    /// The closest level in `supported` (ties go to the lower level). Returns self if `supported` is empty.
    public func clamped(to supported: [ReasoningEffort]) -> ReasoningEffort {
        if supported.isEmpty || supported.contains(self) { return self }
        return supported.min { a, b in
            let da = abs(a.rank - rank), db = abs(b.rank - rank)
            return da != db ? da < db : a.rank < b.rank
        }!
    }
}

/// Image fidelity. Sent natively where the API supports it (OpenAI `detail`,
/// Gemini `mediaResolution`); elsewhere images are downscaled client-side.
public enum ImageDetail: String, Sendable, Hashable, CaseIterable {
    case low, medium, high, auto

    /// OpenAI `detail` value (`medium` has no OpenAI equivalent → `auto`).
    var openAIValue: String { self == .medium ? "auto" : rawValue }
    var order: Int { switch self { case .low: 0; case .medium: 1; case .auto: 1; case .high: 2 } }

    /// Longest edge used for client-side downscaling when the API has no native control.
    public var fallbackMaxDimension: Int? {
        switch self {
        case .low: 512
        case .medium: 1024
        case .high, .auto: nil
        }
    }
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
    /// Token budget for budget-based thinking (Gemini 2.5 `thinkingBudget`, legacy Claude
    /// `budget_tokens`, OpenRouter `reasoning.max_tokens`). Usually leave nil and use `reasoning`.
    public var reasoningBudget: Int?
    /// Default fidelity for images that don't set `Media.detail`.
    public var imageDetail: ImageDetail?
    /// Downscale data images so their longest edge is at most this many pixels (any provider).
    public var maxImageDimension: Int?
    /// Extra top-level body fields, deep-merged into the provider JSON last.
    /// Escape hatch for any provider feature not modelled here.
    public var extra: [String: JSON]

    public init(model: String, messages: [Message], tools: [Tool] = [], toolChoice: ToolChoice? = nil,
                maxTokens: Int? = nil, temperature: Double? = nil, reasoning: ReasoningEffort? = nil,
                reasoningBudget: Int? = nil, imageDetail: ImageDetail? = nil, maxImageDimension: Int? = nil,
                extra: [String: JSON] = [:]) {
        self.reasoningBudget = reasoningBudget
        self.imageDetail = imageDetail
        self.maxImageDimension = maxImageDimension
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

/// Token accounting, normalized across providers.
/// - `inputTokens` is the *total* prompt size, including cached and cache-write tokens.
/// - `outputTokens` includes `reasoningTokens`.
public struct Usage: Sendable, Hashable {
    public var inputTokens = 0
    public var outputTokens = 0
    /// Prompt tokens served from the provider's cache (cheap).
    public var cachedInputTokens = 0
    /// Prompt tokens written to the cache this call (Anthropic / OpenRouter report this).
    public var cacheWriteTokens = 0
    /// Thinking tokens (part of `outputTokens`).
    public var reasoningTokens = 0
    /// Number of model calls aggregated into this value.
    public var requests = 0

    public init(inputTokens: Int = 0, outputTokens: Int = 0, cachedInputTokens: Int = 0,
                cacheWriteTokens: Int = 0, reasoningTokens: Int = 0, requests: Int = 1) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
        self.cacheWriteTokens = cacheWriteTokens
        self.reasoningTokens = reasoningTokens
        self.requests = requests
    }

    public static let zero = Usage(requests: 0)

    public var totalTokens: Int { inputTokens + outputTokens }
    /// Prompt tokens billed at the full rate.
    public var uncachedInputTokens: Int { max(0, inputTokens - cachedInputTokens - cacheWriteTokens) }
    /// Visible answer tokens (output minus thinking).
    public var answerTokens: Int { max(0, outputTokens - reasoningTokens) }
    /// Share of prompt tokens read from cache, 0...1.
    public var cacheHitRate: Double { inputTokens == 0 ? 0 : Double(cachedInputTokens) / Double(inputTokens) }
    /// Share of output spent thinking, 0...1.
    public var reasoningRatio: Double { outputTokens == 0 ? 0 : Double(reasoningTokens) / Double(outputTokens) }

    public static func + (a: Usage, b: Usage) -> Usage {
        Usage(inputTokens: a.inputTokens + b.inputTokens, outputTokens: a.outputTokens + b.outputTokens,
              cachedInputTokens: a.cachedInputTokens + b.cachedInputTokens,
              cacheWriteTokens: a.cacheWriteTokens + b.cacheWriteTokens,
              reasoningTokens: a.reasoningTokens + b.reasoningTokens, requests: a.requests + b.requests)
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
    /// Reasoning effort the call ran with (reported by the API when available, else the requested one).
    public var reasoningEffort: ReasoningEffort?

    public init(message: Message, finishReason: FinishReason, usage: Usage = Usage(), model: String? = nil, id: String? = nil,
                reasoningEffort: ReasoningEffort? = nil) {
        self.reasoningEffort = reasoningEffort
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
    case unsupported(String)

    public var description: String {
        switch self {
        case .missingAPIKey(let p): "Missing API key for \(p)"
        case .http(let s, let b): "HTTP \(s): \(b)"
        case .provider(let m): "Provider error: \(m)"
        case .invalidResponse(let m): "Invalid response: \(m)"
        case .noResponse: "Stream ended without a response"
        case .unsupported(let m): "Unsupported: \(m)"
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
    var reasoningEffort: ReasoningEffort?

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
        return ChatResponse(message: msg, finishReason: reason, usage: usage, model: model, id: id, reasoningEffort: reasoningEffort)
    }
}

/// Arguments arrive as a JSON string in most APIs.
func parseArguments(_ s: String) -> JSON {
    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty { return [:] }
    return JSON(parsing: trimmed) ?? .string(trimmed)
}
