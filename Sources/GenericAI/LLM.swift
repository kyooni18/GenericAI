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
    public var reasoning: ReasoningEffort?
    public var extra: [String: JSON]

    public init(_ provider: some Provider, model: String, maxTokens: Int? = nil, temperature: Double? = nil,
                reasoning: ReasoningEffort? = nil, extra: [String: JSON] = [:]) {
        self.provider = provider
        self.model = model
        self.maxTokens = maxTokens
        self.temperature = temperature
        self.reasoning = reasoning
        self.extra = extra
    }

    public func request(_ messages: [Message], tools: [Tool] = [], toolChoice: ToolChoice? = nil) -> ChatRequest {
        ChatRequest(model: model, messages: messages, tools: tools, toolChoice: toolChoice, maxTokens: maxTokens,
                    temperature: temperature, reasoning: reasoning, extra: extra)
    }

    /// One-shot text in, text out.
    public func ask(_ prompt: any PartConvertible..., system: String? = nil) async throws -> String {
        var msgs: [Message] = []
        if let system { msgs.append(.system(system)) }
        msgs.append(Message(.user, parts: prompt.flatMap(\.parts)))
        return try await respond(to: msgs).text
    }

    /// One model call (no tool execution).
    public func respond(to messages: [Message], tools: [Tool] = [], toolChoice: ToolChoice? = nil) async throws -> ChatResponse {
        try await provider.complete(request(messages, tools: tools, toolChoice: toolChoice))
    }

    /// One streamed model call (no tool execution).
    public func stream(_ messages: [Message], tools: [Tool] = [], toolChoice: ToolChoice? = nil) -> AsyncThrowingStream<StreamEvent, Error> {
        provider.stream(request(messages, tools: tools, toolChoice: toolChoice))
    }

    /// Calls the model, runs any requested tools, feeds results back, and repeats
    /// until the model stops calling tools (or `maxSteps` is reached).
    /// New messages (assistant turns + tool results) are appended to `messages`.
    ///
    /// This is a convenience, not a harness: for approvals, custom scheduling, or
    /// persistence, write your own loop with `respond` + `Toolbox.run`.
    @discardableResult
    public func run(_ messages: inout [Message], tools: [Tool], maxSteps: Int = 20,
                    onEvent: (@Sendable (StreamEvent) -> Void)? = nil) async throws -> ChatResponse {
        let box = Toolbox(tools)
        var total = Usage()
        for _ in 0..<maxSteps {
            var last: ChatResponse?
            for try await e in stream(messages, tools: tools) {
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
}
