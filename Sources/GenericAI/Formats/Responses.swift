import Foundation

public struct ResponsesOptions: Sendable, Hashable {
    /// `store: false` + request encrypted reasoning so multi-turn reasoning works statelessly.
    public var stateless: Bool
    /// Codex (ChatGPT subscription) endpoint mode: drops unsupported params, always sends `instructions`.
    public var codex: Bool
    /// Ask for reasoning summaries (`reasoning.summary = "auto"`).
    public var reasoningSummary: Bool
    public var path: String
    /// Codex CLI version reported to the ChatGPT models endpoint.
    public var codexClientVersion: String

    public init(stateless: Bool = true, codex: Bool = false, reasoningSummary: Bool = true, path: String = "responses",
                codexClientVersion: String = "0.167.1") {
        self.codexClientVersion = codexClientVersion
        self.stateless = stateless
        self.codex = codex
        self.reasoningSummary = reasoningSummary
        self.path = path
    }
}

struct ResponsesFormat: WireFormat {
    static let id = "openai-responses"
    var options: ResponsesOptions
    var headers: [String: String] { [:] }
    var nativeImageDetail: Bool { true }

    func url(base: URL, model: String) -> URL { base.appendingPathComponent(options.path) }

    func body(_ r: ChatRequest) throws -> [String: JSON] {
        var b: [String: JSON] = ["model": .string(r.model), "stream": true, "input": .array(input(r.messages))]
        if let s = r.messages.systemText { b["instructions"] = .string(s) }
        if options.stateless {
            b["store"] = false
            b["include"] = ["reasoning.encrypted_content"]
        }
        if let m = r.maxTokens { b["max_output_tokens"] = .number(Double(m)) }
        if let t = r.temperature { b["temperature"] = .number(t) }
        if let e = r.reasoning {
            var o: [String: JSON] = ["effort": .string(e.rawValue)]
            if options.reasoningSummary { o["summary"] = "auto" }
            b["reasoning"] = .object(o)
        }
        if !r.tools.isEmpty {
            b["tools"] = .array(r.tools.map { t in
                ["type": "function", "name": .string(t.name), "description": .string(t.description),
                 "parameters": t.parameters, "strict": false]
            })
        }
        if let c = r.toolChoice {
            switch c {
            case .auto: b["tool_choice"] = "auto"
            case .none: b["tool_choice"] = "none"
            case .required: b["tool_choice"] = "required"
            case .tool(let n): b["tool_choice"] = ["type": "function", "name": .string(n)]
            }
        }
        if options.codex {
            b["store"] = false
            b["instructions"] = b["instructions"] ?? ""
            for k in ["temperature", "max_output_tokens", "top_p", "metadata", "service_tier"] { b[k] = nil }
        }
        return b
    }

    func input(_ msgs: [Message]) -> [JSON] {
        var out: [JSON] = []
        for m in msgs where m.role != .system {
            switch m.role {
            case .user, .tool:
                var content: [JSON] = []
                for p in m.parts {
                    switch p {
                    case .text(let t): content.append(["type": "input_text", "text": .string(t)])
                    case .media(let md) where md.isImage:
                        content.append(image(md))
                    case .media(let md):
                        content.append(["type": "input_file", "filename": .string(md.filename ?? "file"),
                                        "file_data": .string(md.urlString)])
                    case .toolResult(let r):
                        out.append(["type": "function_call_output", "call_id": .string(r.callID), "output": output(r)])
                    default: break
                    }
                }
                if !content.isEmpty { out.append(["role": "user", "content": .array(content)]) }
            case .assistant:
                var text = ""
                func flushText() {
                    guard !text.isEmpty else { return }
                    out.append(["type": "message", "role": "assistant",
                                "content": [["type": "output_text", "text": .string(text)]]])
                    text = ""
                }
                for p in m.parts {
                    switch p {
                    case .text(let t): text += t
                    case .reasoning(let r) where r.format == Self.id && r.signature != nil:
                        flushText()
                        var o: [String: JSON] = ["type": "reasoning", "encrypted_content": .string(r.signature!),
                                                 "summary": r.text.isEmpty ? [] : [["type": "summary_text", "text": .string(r.text)]]]
                        if let id = r.id, !options.stateless { o["id"] = .string(id) }
                        out.append(.object(o))
                    case .toolCall(let c):
                        flushText()
                        out.append(["type": "function_call", "call_id": .string(c.id), "name": .string(c.name),
                                    "arguments": .string(c.arguments.jsonString)])
                    default: break
                    }
                }
                flushText()
            case .system: break
            }
        }
        return out
    }

    private func output(_ r: ToolResult) -> JSON {
        let hasMedia = r.content.contains { if case .media = $0 { true } else { false } }
        guard hasMedia else { return .string(r.text) }
        return .array(r.content.compactMap { p -> JSON? in
            switch p {
            case .text(let t): ["type": "input_text", "text": .string(t)]
            case .media(let m) where m.isImage: image(m)
            default: nil
            }
        })
    }

    private func image(_ m: Media) -> JSON {
        var o: [String: JSON] = ["type": "input_image", "image_url": .string(m.urlString)]
        if let d = m.detail { o["detail"] = .string(d.openAIValue) }
        return .object(o)
    }

    func makeParser() -> any StreamParser { Parser() }

    struct Parser: StreamParser {
        mutating func handle(event: String?, data: String, _ b: inout ResponseBuilder, emit: (StreamEvent) -> Void) throws {
            guard let j = JSON(parsing: data) else { return }
            switch j["type"]?.string ?? event ?? "" {
            case "response.output_text.delta":
                if let d = j["delta"]?.string { b.text(d); emit(.text(d)) }
            case "response.reasoning_summary_text.delta", "response.reasoning_text.delta":
                if let d = j["delta"]?.string { b.reasoning(d, format: ResponsesFormat.id); emit(.reasoning(d)) }
            case "response.reasoning_summary_part.done":
                b.reasoning("\n\n", format: ResponsesFormat.id)
            case "response.output_item.done":
                guard let item = j["item"] else { return }
                switch item["type"]?.string {
                case "function_call":
                    let call = ToolCall(id: item["call_id"]?.string ?? item["id"]?.string ?? UUID().uuidString,
                                        name: item["name"]?.string ?? "",
                                        arguments: parseArguments(item["arguments"]?.string ?? ""))
                    b.toolCall(call)
                    emit(.toolCall(call))
                case "reasoning":
                    if let enc = item["encrypted_content"]?.string {
                        b.reasoningSignature(enc, format: ResponsesFormat.id, id: item["id"]?.string)
                    }
                default: break
                }
            case "response.completed", "response.incomplete", "response.done":
                let r = j["response"] ?? [:]
                b.id = r["id"]?.string
                b.model = r["model"]?.string
                if let e = r["reasoning"]?["effort"]?.string { b.reasoningEffort = ReasoningEffort(e) }
                if let u = r["usage"], !u.isNull {
                    b.usage = Usage(inputTokens: u["input_tokens"]?.int ?? 0, outputTokens: u["output_tokens"]?.int ?? 0,
                                    cachedInputTokens: u["input_tokens_details"]?["cached_tokens"]?.int ?? 0,
                                    reasoningTokens: u["output_tokens_details"]?["reasoning_tokens"]?.int ?? 0)
                }
                if r["status"]?.string == "incomplete" {
                    let why = r["incomplete_details"]?["reason"]?.string ?? "incomplete"
                    b.finish = why == "max_output_tokens" ? .length : why == "content_filter" ? .contentFilter : .other(why)
                }
            case "response.failed":
                throw GenericAIError.provider(j["response"]?["error"]?["message"]?.string ?? data)
            case "error":
                throw GenericAIError.provider(j["message"]?.string ?? j["error"]?["message"]?.string ?? data)
            default: break
            }
        }
    }
}
