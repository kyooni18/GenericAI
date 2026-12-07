import Foundation

/// Knobs for the many "OpenAI-compatible" Chat Completions endpoints.
public struct ChatCompletionsOptions: Sendable, Hashable {
    /// `max_completion_tokens` (OpenAI) vs `max_tokens` (most others).
    public var maxTokensField: String
    /// Send `stream_options: {include_usage: true}`.
    public var streamUsage: Bool
    /// How to send `ReasoningEffort`: `"reasoning_effort"`, `"reasoning"` (OpenRouter object), or `nil` to skip.
    public var reasoningField: String?
    /// Echo assistant reasoning back as `reasoning_content` (DeepSeek / Kimi thinking + tools).
    public var echoReasoning: Bool
    /// Path appended to the base URL.
    public var path: String
    /// Send `image_url.detail` (OpenAI-style). When false, images are downscaled client-side instead.
    public var imageDetail: Bool

    public init(maxTokensField: String = "max_tokens", streamUsage: Bool = true,
                reasoningField: String? = "reasoning_effort", echoReasoning: Bool = false,
                path: String = "chat/completions", imageDetail: Bool = true) {
        self.imageDetail = imageDetail
        self.maxTokensField = maxTokensField
        self.streamUsage = streamUsage
        self.reasoningField = reasoningField
        self.echoReasoning = echoReasoning
        self.path = path
    }
}

struct ChatCompletionsFormat: WireFormat {
    static let id = "openai-chat"
    var options: ChatCompletionsOptions
    var headers: [String: String] { [:] }
    var nativeImageDetail: Bool { options.imageDetail }

    func url(base: URL, model: String) -> URL { base.appendingPathComponent(options.path) }

    func body(_ r: ChatRequest) throws -> [String: JSON] {
        var b: [String: JSON] = ["model": .string(r.model), "stream": true, "messages": .array(messages(r.messages))]
        if options.streamUsage { b["stream_options"] = ["include_usage": true] }
        if let m = r.maxTokens { b[options.maxTokensField] = .number(Double(m)) }
        if let t = r.temperature { b["temperature"] = .number(t) }
        if let f = options.reasoningField {
            if f == "reasoning" {
                var o: [String: JSON] = [:]
                if let e = r.reasoning { o["effort"] = .string(e.rawValue) }
                if let n = r.reasoningBudget { o["max_tokens"] = .number(Double(n)) }
                if !o.isEmpty { b["reasoning"] = .object(o) }
            } else if let e = r.reasoning {
                b[f] = .string(e.rawValue)
            }
        }
        if !r.tools.isEmpty {
            b["tools"] = .array(r.tools.map { t in
                ["type": "function",
                 "function": ["name": .string(t.name), "description": .string(t.description), "parameters": t.parameters]]
            })
        }
        if let c = r.toolChoice {
            switch c {
            case .auto: b["tool_choice"] = "auto"
            case .none: b["tool_choice"] = "none"
            case .required: b["tool_choice"] = "required"
            case .tool(let n): b["tool_choice"] = ["type": "function", "function": ["name": .string(n)]]
            }
        }
        return b
    }

    func messages(_ msgs: [Message]) -> [JSON] {
        var out: [JSON] = []
        for m in msgs {
            switch m.role {
            case .system:
                out.append(["role": "system", "content": .string(m.text)])
            case .user:
                out.append(["role": "user", "content": content(m.parts)])
                // Tool results smuggled into a user message are still sent as tool messages.
                out += m.toolResults.map(toolMessage)
            case .tool:
                out += m.toolResults.map(toolMessage)
                let rest = m.parts.filter { if case .toolResult = $0 { false } else { true } }
                if !rest.isEmpty { out.append(["role": "user", "content": content(rest)]) }
            case .assistant:
                var o: [String: JSON] = ["role": "assistant"]
                let text = m.text
                o["content"] = text.isEmpty ? .null : .string(text)
                if options.echoReasoning {
                    let r = m.reasoning.map(\.text).joined()
                    if !r.isEmpty { o["reasoning_content"] = .string(r) }
                }
                let calls = m.toolCalls
                if !calls.isEmpty {
                    o["tool_calls"] = .array(calls.map { c in
                        ["id": .string(c.id), "type": "function",
                         "function": ["name": .string(c.name), "arguments": .string(c.arguments.jsonString)]]
                    })
                }
                out.append(.object(o))
            }
        }
        return out
    }

    private func toolMessage(_ r: ToolResult) -> JSON {
        ["role": "tool", "tool_call_id": .string(r.callID), "content": .string(r.text)]
    }

    /// Plain string when text-only (maximally compatible), array otherwise.
    private func content(_ parts: [Part]) -> JSON {
        let usable = parts.filter { switch $0 { case .text, .media: true; default: false } }
        if usable.allSatisfy({ if case .text = $0 { true } else { false } }) {
            return .string(usable.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined())
        }
        return .array(usable.compactMap { p -> JSON? in
            switch p {
            case .text(let t): return ["type": "text", "text": .string(t)]
            case .media(let m) where m.isImage:
                var img: [String: JSON] = ["url": .string(m.urlString)]
                if options.imageDetail, let d = m.detail { img["detail"] = .string(d.openAIValue) }
                return ["type": "image_url", "image_url": .object(img)]
            case .media(let m):
                return ["type": "file", "file": ["filename": .string(m.filename ?? "file"), "file_data": .string(m.urlString)]]
            default: return nil
            }
        })
    }

    func makeParser() -> any StreamParser { Parser() }

    struct Parser: StreamParser {
        struct Pending { var id = ""; var name = ""; var args = "" }
        var pending: [Int: Pending] = [:]

        mutating func handle(event: String?, data: String, _ b: inout ResponseBuilder, emit: (StreamEvent) -> Void) throws {
            guard let j = JSON(parsing: data) else { return }
            if let err = j["error"], !err.isNull {
                throw GenericAIError.provider(err["message"]?.string ?? err.jsonString)
            }
            if let id = j["id"]?.string { b.id = id }
            if let m = j["model"]?.string { b.model = m }
            if let u = j["usage"], !u.isNull {
                b.usage = Usage(inputTokens: u["prompt_tokens"]?.int ?? 0,
                                outputTokens: u["completion_tokens"]?.int ?? 0,
                                cachedInputTokens: u["prompt_tokens_details"]?["cached_tokens"]?.int
                                    ?? u["prompt_cache_hit_tokens"]?.int ?? 0,
                                cacheWriteTokens: u["prompt_tokens_details"]?["cache_write_tokens"]?.int ?? 0,
                                reasoningTokens: u["completion_tokens_details"]?["reasoning_tokens"]?.int ?? 0)
            }
            guard let choice = j["choices"]?[0] else { return }
            let delta = choice["delta"] ?? choice["message"] ?? [:]
            let reasoning = Self.flatText(delta["reasoning_content"]) + Self.flatText(delta["reasoning"])
            if !reasoning.isEmpty {
                b.reasoning(reasoning, format: ChatCompletionsFormat.id)
                emit(.reasoning(reasoning))
            }
            let t = Self.flatText(delta["content"])
            if !t.isEmpty {
                b.text(t)
                emit(.text(t))
            }
            for tc in delta["tool_calls"]?.array ?? [] {
                let idx = tc["index"]?.int ?? pending.count
                var p = pending[idx] ?? Pending()
                if let id = tc["id"]?.string, !id.isEmpty { p.id = id }
                if let n = tc["function"]?["name"]?.string { p.name += n }
                if let a = tc["function"]?["arguments"]?.string { p.args += a }
                pending[idx] = p
            }
            if let reason = choice["finish_reason"]?.string {
                flush(&b, emit: emit)
                b.finish = switch reason {
                case "stop": .stop
                case "length": .length
                case "tool_calls", "function_call": .toolCalls
                case "content_filter": .contentFilter
                default: .other(reason)
                }
            }
        }

        /// Text from a chat `content`/`reasoning` value. Most providers send a plain string, but some (and the
        /// non-stream `message` shape) send an array of content parts `[{"type":"text","text":"…"}]`; reading only
        /// `.string` there dropped the whole reply, surfacing as an empty turn. Strings and string parts are joined.
        static func flatText(_ j: JSON?) -> String {
            guard let j else { return "" }
            if let s = j.string { return s }
            if let arr = j.array {
                return arr.compactMap { $0["text"]?.string ?? $0.string }.joined()
            }
            return ""
        }

        mutating func finish(_ b: inout ResponseBuilder, emit: (StreamEvent) -> Void) throws { flush(&b, emit: emit) }

        mutating func flush(_ b: inout ResponseBuilder, emit: (StreamEvent) -> Void) {
            for idx in pending.keys.sorted() {
                let p = pending[idx]!
                let call = ToolCall(id: p.id.isEmpty ? "call_\(UUID().uuidString.prefix(8))" : p.id,
                                    name: p.name, arguments: parseArguments(p.args))
                b.toolCall(call)
                emit(.toolCall(call))
            }
            pending = [:]
        }
    }
}
