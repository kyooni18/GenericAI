import Foundation

struct GeminiFormat: WireFormat {
    static let id = "gemini"
    var headers: [String: String] { [:] }
    var nativeImageDetail: Bool { true }

    func url(base: URL, model: String) -> URL {
        let path = model.hasPrefix("models/") || model.hasPrefix("tunedModels/") ? model : "models/\(model)"
        var c = URLComponents(url: base.appendingPathComponent("\(path):streamGenerateContent"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        return c.url!
    }

    func body(_ r: ChatRequest) throws -> [String: JSON] {
        var b: [String: JSON] = ["contents": .array(contents(r.messages))]
        if let s = r.messages.systemText { b["systemInstruction"] = ["parts": [["text": .string(s)]]] }
        var gen: [String: JSON] = [:]
        if let m = r.maxTokens { gen["maxOutputTokens"] = .number(Double(m)) }
        if let t = r.temperature { gen["temperature"] = .number(t) }
        if let budget = r.reasoningBudget {
            gen["thinkingConfig"] = ["thinkingBudget": .number(Double(budget)), "includeThoughts": .bool(budget != 0)]
        } else if let e = r.reasoning {
            let level = switch e { case .none, .minimal: "minimal"; case .low: "low"; case .medium: "medium"; default: "high" }
            gen["thinkingConfig"] = ["thinkingLevel": .string(level), "includeThoughts": .bool(e != .none)]
        }
        // Gemini's resolution knob is per request: use the highest detail asked for.
        let details = r.messages.flatMap(\.media).compactMap(\.detail).filter { $0 != .auto }
        if let top = details.max(by: { $0.order < $1.order }) {
            gen["mediaResolution"] = .string("MEDIA_RESOLUTION_\(top.rawValue.uppercased())")
        }
        if !gen.isEmpty { b["generationConfig"] = .object(gen) }
        if !r.tools.isEmpty {
            b["tools"] = [["functionDeclarations": .array(r.tools.map { t in
                ["name": .string(t.name), "description": .string(t.description), "parametersJsonSchema": t.parameters]
            })]]
        }
        if let c = r.toolChoice {
            let cfg: JSON = switch c {
            case .auto: ["mode": "AUTO"]
            case .none: ["mode": "NONE"]
            case .required: ["mode": "ANY"]
            case .tool(let n): ["mode": "ANY", "allowedFunctionNames": [.string(n)]]
            }
            b["toolConfig"] = ["functionCallingConfig": cfg]
        }
        return b
    }

    func contents(_ msgs: [Message]) -> [JSON] {
        let names = msgs.toolNamesByID
        var out: [(role: String, parts: [JSON])] = []
        for m in msgs where m.role != .system {
            let role = m.role == .assistant ? "model" : "user"
            var parts: [JSON] = []
            for p in m.parts {
                switch p {
                case .text(let t) where !t.isEmpty:
                    parts.append(["text": .string(t)])
                case .media(let md):
                    parts.append(media(md))
                case .toolCall(let c):
                    var o: [String: JSON] = ["functionCall": ["name": .string(c.name), "args": c.arguments.object != nil ? c.arguments : [:]]]
                    if let s = c.signature { o["thoughtSignature"] = .string(s) }
                    parts.append(.object(o))
                case .toolResult(let r):
                    let name = r.name ?? names[r.callID] ?? "tool"
                    let key = r.isError ? "error" : "result"
                    parts.append(["functionResponse": ["name": .string(name), "response": [key: .string(r.text)]]])
                    for case .media(let md) in r.content { parts.append(media(md)) }
                case .reasoning(let r) where m.role == .assistant && r.format == Self.id && r.signature != nil:
                    parts.append(["text": .string(r.text), "thought": true, "thoughtSignature": .string(r.signature!)])
                default: break
                }
            }
            guard !parts.isEmpty else { continue }
            if let last = out.last, last.role == role { out[out.count - 1].parts += parts } else { out.append((role, parts)) }
        }
        return out.map { ["role": .string($0.role), "parts": .array($0.parts)] }
    }

    private func media(_ m: Media) -> JSON {
        switch m.source {
        case .data(let d): ["inlineData": ["mimeType": .string(m.mimeType), "data": .string(d.base64EncodedString())]]
        case .url(let u): ["fileData": ["mimeType": .string(m.mimeType), "fileUri": .string(u.absoluteString)]]
        }
    }

    func makeParser() -> any StreamParser { Parser() }

    struct Parser: StreamParser {
        var callCount = 0

        mutating func handle(event: String?, data: String, _ b: inout ResponseBuilder, emit: (StreamEvent) -> Void) throws {
            guard let j = JSON(parsing: data) else { return }
            if let err = j["error"] { throw GenericAIError.provider(err["message"]?.string ?? err.jsonString) }
            if let m = j["modelVersion"]?.string { b.model = m }
            if let id = j["responseId"]?.string { b.id = id }
            if let u = j["usageMetadata"] {
                let thoughts = u["thoughtsTokenCount"]?.int ?? 0
                b.usage = Usage(inputTokens: u["promptTokenCount"]?.int ?? 0,
                                outputTokens: (u["candidatesTokenCount"]?.int ?? 0) + thoughts,
                                cachedInputTokens: u["cachedContentTokenCount"]?.int ?? 0,
                                reasoningTokens: thoughts)
            }
            if let reason = j["promptFeedback"]?["blockReason"]?.string { b.finish = .other(reason) }
            guard let cand = j["candidates"]?[0] else { return }
            for p in cand["content"]?["parts"]?.array ?? [] {
                let sig = p["thoughtSignature"]?.string
                if let fc = p["functionCall"] {
                    callCount += 1
                    let call = ToolCall(id: fc["id"]?.string ?? "call_\(callCount)", name: fc["name"]?.string ?? "",
                                        arguments: fc["args"] ?? [:], signature: sig)
                    b.toolCall(call)
                    emit(.toolCall(call))
                } else if let t = p["text"]?.string {
                    if p["thought"]?.bool == true {
                        b.reasoning(t, format: GeminiFormat.id)
                        emit(.reasoning(t))
                        if let sig { b.reasoningSignature(sig, format: GeminiFormat.id) }
                    } else {
                        b.text(t)
                        emit(.text(t))
                        // A signature on a text part must be preserved too.
                        if let sig, !t.isEmpty { b.parts.append(.reasoning(Reasoning("", signature: sig, format: GeminiFormat.id))) }
                    }
                } else if let sig {
                    b.reasoningSignature(sig, format: GeminiFormat.id)
                }
            }
            if let reason = cand["finishReason"]?.string {
                b.finish = switch reason {
                case "STOP": .stop
                case "MAX_TOKENS": .length
                case "SAFETY", "RECITATION", "BLOCKLIST", "PROHIBITED_CONTENT", "SPII": .contentFilter
                default: .other(reason)
                }
            }
        }
    }
}
