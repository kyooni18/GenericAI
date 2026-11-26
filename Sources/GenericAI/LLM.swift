import Foundation

/// A provider + model + defaults. The main entry point.
///
/// ```swift
/// let llm = LLM(.anthropic(), model: "claude-opus-5-5")
/// let answer = try await llm.ask("Hi!")
///
/// var history: [Message] = [.system("Be brief."), "What's 2+2?"]
/// let reply = try await llm.respond(to: history)
/// history.append(reply.message)
/// ```
public struct LLM: Sendable {
    public var provider: any Provider
    public var model: String
    public var maxTokens: Int?
    public var temperature: Double?
    /// Default reasoning effort for every call (override per call with `reasoning:`).
    public var reasoning: ReasoningEffort?
    /// Thinking token budget for budget-based models (Gemini 2.5, older Claude).
    public var reasoningBudget: Int?
    /// Default image fidelity.
    public var imageDetail: ImageDetail?
    /// Downscale images to this longest edge before sending.
    public var maxImageDimension: Int?
    public var extra: [String: JSON]
    /// When set, every call's usage is recorded here.
    public var tracker: UsageTracker?

    public init(_ provider: some Provider, model: String, maxTokens: Int? = nil, temperature: Double? = nil,
                reasoning: ReasoningEffort? = nil, reasoningBudget: Int? = nil,
                imageDetail: ImageDetail? = nil, maxImageDimension: Int? = nil,
                extra: [String: JSON] = [:], tracker: UsageTracker? = nil) {
        self.provider = provider
        self.model = model
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.reasoning = reasoning
        self.reasoningBudget = reasoningBudget
        self.imageDetail = imageDetail
        self.maxImageDimension = maxImageDimension
        self.extra = extra
        self.tracker = tracker
    }

    // MARK: Configuration helpers

    /// Copy with a different reasoning effort: `llm.reasoning(.high)`.
    public func reasoning(_ effort: ReasoningEffort?) -> LLM {
        var c = self; c.reasoning = effort; return c
    }

    /// Copy using a different model on the same provider.
    public func model(_ id: String) -> LLM {
        var c = self; c.model = id; return c
    }

    public func request(_ messages: [Message], tools: [Tool] = [], toolChoice: ToolChoice? = nil,
                        reasoning: ReasoningEffort? = nil) -> ChatRequest {
        ChatRequest(model: model, messages: messages, tools: tools, toolChoice: toolChoice, maxTokens: maxTokens,
                    temperature: temperature, reasoning: reasoning ?? self.reasoning, reasoningBudget: reasoningBudget,
                    imageDetail: imageDetail, maxImageDimension: maxImageDimension, extra: extra)
    }

    // MARK: Calling

    /// One-shot text in, text out.
    public func ask(_ prompt: any PartConvertible..., system: String? = nil, reasoning: ReasoningEffort? = nil) async throws -> String {
        var msgs: [Message] = []
        if let system { msgs.append(.system(system)) }
        msgs.append(Message(.user, parts: prompt.flatMap(\.parts)))
        return try await respond(to: msgs, reasoning: reasoning).text
    }

    /// One model call (no tool execution).
    public func respond(to messages: [Message], tools: [Tool] = [], toolChoice: ToolChoice? = nil,
                        reasoning: ReasoningEffort? = nil) async throws -> ChatResponse {
        for try await e in stream(messages, tools: tools, toolChoice: toolChoice, reasoning: reasoning) {
            if case .done(let r) = e { return r }
        }
        throw GenericAIError.noResponse
    }

    /// One streamed model call (no tool execution).
    public func stream(_ messages: [Message], tools: [Tool] = [], toolChoice: ToolChoice? = nil,
                       reasoning: ReasoningEffort? = nil) -> AsyncThrowingStream<StreamEvent, Error> {
        let upstream = provider.stream(request(messages, tools: tools, toolChoice: toolChoice, reasoning: reasoning))
        guard let tracker else { return upstream }
        let model = self.model
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await e in upstream {
                        if case .done(let r) = e { await tracker.record(r, model: model) }
                        continuation.yield(e)
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Calls the model, runs any requested tools, feeds results back, and repeats
    /// until the model stops calling tools (or `maxSteps` is reached).
    /// New messages (assistant turns + tool results) are appended to `messages`.
    /// The returned response's `usage` is the total over all steps.
    ///
    /// This is a convenience, not a harness: for approvals, custom scheduling, or
    /// persistence, write your own loop with `respond` + `Toolbox.run`.
    @discardableResult
    public func run(_ messages: inout [Message], tools: [Tool], maxSteps: Int = 20, reasoning: ReasoningEffort? = nil,
                    onEvent: (@Sendable (StreamEvent) -> Void)? = nil) async throws -> ChatResponse {
        let box = Toolbox(tools)
        var total = Usage.zero
        for _ in 0..<maxSteps {
            var last: ChatResponse?
            for try await e in stream(messages, tools: tools, reasoning: reasoning) {
                onEvent?(e)
                if case .done(let r) = e { last = r }
            }
            guard var response = last else { throw GenericAIError.noResponse }
            total += response.usage
            messages.append(response.message)
            let calls = response.toolCalls
            if calls.isEmpty {
                response.usage = total
                return response
            }
            messages.append(await box.run(calls))
        }
        throw GenericAIError.provider("Tool loop exceeded \(maxSteps) steps")
    }

    // MARK: Tokens

    /// Counts prompt tokens for these messages (exact on Anthropic, Gemini and OpenAI Responses; estimated elsewhere).
    public func countTokens(_ messages: [Message], tools: [Tool] = []) async throws -> TokenCount {
        try await provider.countTokens(request(messages, tools: tools))
    }

    // MARK: Models & reasoning discovery

    /// All models the provider offers.
    public func models() async throws -> [ModelInfo] { try await provider.models() }

    /// Info for this LLM's model, or nil if the provider doesn't list it.
    public func modelInfo() async throws -> ModelInfo? {
        let all = try await provider.models()
        return all.first { $0.id == model } ?? all.first { $0.id.hasSuffix("/\(model)") || model.hasSuffix("/\($0.id)") }
    }

    /// Reasoning levels this model accepts. `nil` = the provider doesn't report them.
    public func supportedReasoningEfforts() async throws -> [ReasoningEffort]? {
        try await modelInfo()?.reasoningEfforts
    }

    /// The model's default reasoning level, when the provider reports one.
    public func defaultReasoningEffort() async throws -> ReasoningEffort? {
        try await modelInfo()?.defaultReasoningEffort
    }

    /// Copy whose effort is snapped to the nearest level the model supports
    /// (e.g. `.xhigh` → `.high` on a model that tops out at high).
    public func reasoningClamped(_ effort: ReasoningEffort) async throws -> LLM {
        let supported = try await supportedReasoningEfforts() ?? []
        return reasoning(effort.clamped(to: supported))
    }
}
