import Foundation

public struct AnthropicOptions: Sendable, Hashable {
    public var version: String
    /// Default `max_tokens` (required by the API) when the request doesn't set one.
    public var defaultMaxTokens: Int
    /// Ask for readable thinking summaries when reasoning is enabled.
    public var showThinking: Bool
    /// Add a prompt-cache breakpoint on the conversation (`cache_control` top-level auto caching).
    public var autoCache: Bool

    public init(version: String = "2023-06-01", defaultMaxTokens: Int = 32_000, showThinking: Bool = true, autoCache: Bool = true) {
        self.version = version
        self.defaultMaxTokens = defaultMaxTokens
        self.showThinking = showThinking
        self.autoCache = autoCache
    }
}

struct AnthropicFormat: WireFormat {
    static let id = "anthropic"
    /// Enables `thinking.block_binding`, which lets the API drop thinking blocks whose prefix changed.
    static let bindingBeta = "thinking-binding-controls-2026-08-01"
    var options: AnthropicOptions
    var headers: [String: String] { ["anthropic-version": options.version, "anthropic-beta": Self.bindingBeta] }
    var nativeImageDetail: Bool { false }

    func url(base: URL, model: String) -> URL { base.appendingPathComponent("messages") }

    func body(_ r: ChatRequest) throws -> [String: JSON] {
        var b: [String: JSON] = [
            "model": .string(r.model), "stream": true,
            "max_tokens": .number(Double(r.maxTokens ?? options.defaultMaxTokens)),
        ]
        // Leading system messages → top-level `system`; later ones stay inline.
        let leading = r.messages.prefix { $0.role == .system }
        if !leading.isEmpty { b["system"] = .string(leading.map(\.text).joined(separator: "\n\n")) }
        b["messages"] = .array(messages(Array(r.messages.dropFirst(leading.count))))
        if options.autoCache { b["cache_control"] = ["type": "ephemeral"] }
        if let t = r.temperature { b["temperature"] = .number(t) }
        if let budget = r.reasoningBudget {
            // Legacy budget-based thinking (e.g. Haiku 4.5 and older models).
            b["thinking"] = ["type": "enabled", "budget_tokens": .number(Double(budget))]
        } else if let e = r.reasoning {
            if e != .none {
                // Compaction and other history rewrites change the prefix that thinking signatures are bound to. Such
                // blocks are dropped instead of failing the request with HTTP 400.
                let binding: JSON = ["prefix_mismatch_behavior": "drop_block"]
                b["thinking"] = options.showThinking
                    ? ["type": "adaptive", "display": "summarized", "block_binding": binding]
                    : ["type": "adaptive", "block_binding": binding]
            }
            let effort: ReasoningEffort = switch e {
            case .none, .minimal: .low
            case .ultra: .max
            default: e
            }
            b["output_config"] = ["effort": .string(effort.rawValue)]
        }
        if !r.tools.isEmpty {
            b["tools"] = .array(r.tools.map { t in
                ["name": .string(t.name), "description": .string(t.description), "input_schema": t.parameters]
            })
        }
        if let c = r.toolChoice {
            switch c {
            case .auto: b["tool_choice"] = ["type": "auto"]
            case .none: b["tool_choice"] = ["type": "none"]
            case .required: b["tool_choice"] = ["type": "any"]
            case .tool(let n): b["tool_choice"] = ["type": "tool", "name": .string(n)]
            }
        }
        return b
    }

    func messages(_ msgs: [Message]) -> [JSON] {
        // A thinking signature is bound to the exact prefix it was produced under. Replaying a finished turn's
        // thinking after its history has changed (compaction, edits, resumed sessions) is rejected with HTTP 400.
        // Only the current tool-use chain, the assistant output after the latest user message, must keep its
        // thinking, so earlier turns are sent without it.
        let chainStart = msgs.lastIndex { $0.role == .user } ?? -1
        var out: [(role: String, content: [JSON])] = []
        for (i, m) in msgs.enumerated() {
            let role: String = switch m.role {
            case .assistant: "assistant"
            case .system: "system"
            case .user, .tool: "user"
            }
            let blocks = m.parts.compactMap { block($0, role: m.role, replayThinking: i > chainStart) }
            guard !blocks.isEmpty else { continue }
            if role == "system" {
                out.append((role, [["type": "text", "text": .string(m.text)]]))
                continue
            }
            // Merge consecutive same-role messages (e.g. tool results + user text).
            if let last = out.last, last.role == role {
                out[out.count - 1].content += blocks
            } else {
                out.append((role, blocks))
            }
        }
        return out.map { m in
            m.role == "system"
                ? ["role": "system", "content": .string(m.content.first?["text"]?.string ?? "")]
                : ["role": .string(m.role), "content": .array(m.content)]
        }
    }

    private func block(_ p: Part, role: Role, replayThinking: Bool) -> JSON? {
        switch p {
        case .text(let t):
            return t.isEmpty ? nil : ["type": "text", "text": .string(t)]
        case .media(let m):
            return media(m)
        case .toolCall(let c):
            let input: JSON = c.arguments.object != nil ? c.arguments : [:]
            return ["type": "tool_use", "id": .string(c.id), "name": .string(c.name), "input": input]
        case .toolResult(let r):
            var o: [String: JSON] = ["type": "tool_result", "tool_use_id": .string(r.callID),
                                     "content": .array(r.content.compactMap { block($0, role: .user, replayThinking: false) })]
            if r.isError { o["is_error"] = true }
            return .object(o)
        case .reasoning(let r):
            guard replayThinking, role == .assistant, r.format == Self.id, let sig = r.signature else { return nil }
            if r.id == "redacted" { return ["type": "redacted_thinking", "data": .string(sig)] }
            return ["type": "thinking", "thinking": .string(r.text), "signature": .string(sig)]
        }
    }

    private func media(_ m: Media) -> JSON {
        let type = m.isImage ? "image" : "document"
        let source: JSON = switch m.source {
        case .url(let u): ["type": "url", "url": .string(u.absoluteString)]
        case .data(let d):
            m.mimeType == "text/plain"
                ? ["type": "text", "media_type": "text/plain", "data": .string(String(decoding: d, as: UTF8.self))]
                : ["type": "base64", "media_type": .string(m.mimeType), "data": .string(d.base64EncodedString())]
        }
        return ["type": .string(type), "source": source]
    }

    func makeParser() -> any StreamParser { Parser() }

    struct Parser: StreamParser {
        enum Block { case text, thinking, tool(id: String, name: String, json: String), other }
        var blocks: [Int: Block] = [:]

        mutating func handle(event: String?, data: String, _ b: inout ResponseBuilder, emit: (StreamEvent) -> Void) throws {
            guard let j = JSON(parsing: data) else { return }
            switch j["type"]?.string ?? event ?? "" {
            case "message_start":
                let m = j["message"] ?? [:]
                b.id = m["id"]?.string
                b.model = m["model"]?.string
                usage(m["usage"], &b)
            case "content_block_start":
                let idx = j["index"]?.int ?? 0
                let cb = j["content_block"] ?? [:]
                switch cb["type"]?.string {
                case "text": blocks[idx] = .text
                case "thinking": blocks[idx] = .thinking
                    b.parts.append(.reasoning(Reasoning("", format: AnthropicFormat.id)))
                case "redacted_thinking":
                    blocks[idx] = .other
                    b.parts.append(.reasoning(Reasoning("", signature: cb["data"]?.string, format: AnthropicFormat.id, id: "redacted")))
                case "tool_use":
                    blocks[idx] = .tool(id: cb["id"]?.string ?? "", name: cb["name"]?.string ?? "", json: "")
                default: blocks[idx] = .other
                }
            case "content_block_delta":
                let idx = j["index"]?.int ?? 0
                let d = j["delta"] ?? [:]
                switch d["type"]?.string {
                case "text_delta":
                    if let t = d["text"]?.string { b.text(t); emit(.text(t)) }
                case "thinking_delta":
                    if let t = d["thinking"]?.string { appendThinking(t, &b); emit(.reasoning(t)) }
                case "signature_delta":
                    if let s = d["signature"]?.string { b.reasoningSignature(s, format: AnthropicFormat.id) }
                case "input_json_delta":
                    if case .tool(let id, let name, let json)? = blocks[idx] {
                        blocks[idx] = .tool(id: id, name: name, json: json + (d["partial_json"]?.string ?? ""))
                    }
                default: break
                }
            case "content_block_stop":
                let idx = j["index"]?.int ?? 0
                if case .tool(let id, let name, let json)? = blocks[idx] {
                    let call = ToolCall(id: id, name: name, arguments: parseArguments(json))
                    b.toolCall(call)
                    emit(.toolCall(call))
                }
                blocks[idx] = nil
            case "message_delta":
                if let reason = j["delta"]?["stop_reason"]?.string {
                    b.finish = switch reason {
                    case "end_turn", "stop_sequence", "pause_turn": .stop
                    case "max_tokens": .length
                    case "tool_use": .toolCalls
                    case "refusal": .contentFilter
                    default: .other(reason)
                    }
                }
                usage(j["usage"], &b)
            case "error":
                throw GenericAIError.provider(j["error"]?["message"]?.string ?? data)
            default: break
            }
        }

        private func appendThinking(_ t: String, _ b: inout ResponseBuilder) {
            if case .reasoning(var r)? = b.parts.last {
                r.text += t
                b.parts[b.parts.count - 1] = .reasoning(r)
            } else {
                b.reasoning(t, format: AnthropicFormat.id)
            }
        }

        private func usage(_ u: JSON?, _ b: inout ResponseBuilder) {
            guard let u, !u.isNull else { return }
            if let i = u["input_tokens"]?.int {
                let cacheRead = u["cache_read_input_tokens"]?.int ?? 0
                let cacheWrite = u["cache_creation_input_tokens"]?.int ?? 0
                b.usage.inputTokens = i + cacheRead + cacheWrite
                b.usage.cachedInputTokens = cacheRead
                b.usage.cacheWriteTokens = cacheWrite
            }
            if let o = u["output_tokens"]?.int { b.usage.outputTokens = o }
        }
    }
}
