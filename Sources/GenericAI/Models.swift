import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// What a provider says about one model.
public struct ModelInfo: Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String?
    public var contextWindow: Int?
    public var maxOutputTokens: Int?
    /// Reasoning levels the model accepts. `nil` = the provider doesn't say; `[]` = no reasoning.
    public var reasoningEfforts: [ReasoningEffort]?
    public var defaultReasoningEffort: ReasoningEffort?
    public var supportsImages: Bool?
    /// The provider's raw entry, for anything not normalized here.
    public var raw: JSON

    public init(id: String, displayName: String? = nil, contextWindow: Int? = nil, maxOutputTokens: Int? = nil,
                reasoningEfforts: [ReasoningEffort]? = nil, defaultReasoningEffort: ReasoningEffort? = nil,
                supportsImages: Bool? = nil, raw: JSON = .null) {
        self.id = id
        self.displayName = displayName
        self.contextWindow = contextWindow
        self.maxOutputTokens = maxOutputTokens
        self.reasoningEfforts = reasoningEfforts
        self.defaultReasoningEffort = defaultReasoningEffort
        self.supportsImages = supportsImages
        self.raw = raw
    }

    public var supportsReasoning: Bool? { reasoningEfforts.map { !$0.isEmpty } }
}

/// Result of counting prompt tokens.
public struct TokenCount: Sendable, Hashable {
    public var inputTokens: Int
    /// `true` when computed locally (the API has no count endpoint).
    public var isEstimate: Bool

    public init(inputTokens: Int, isEstimate: Bool) {
        self.inputTokens = inputTokens
        self.isEstimate = isEstimate
    }
}

public extension Provider {
    /// Lists available models. Default: unsupported.
    func models() async throws -> [ModelInfo] { throw GenericAIError.unsupported("model listing") }
    /// Counts prompt tokens. Default: local estimate.
    func countTokens(_ request: ChatRequest) async throws -> TokenCount { TokenEstimator.count(request) }
}

// MARK: - HTTPProvider implementation

extension HTTPProvider {
    public func models() async throws -> [ModelInfo] {
        let wire = format.wire
        var out: [ModelInfo] = []
        var page: URLQueryItem?
        var seen = Set<String>()
        repeat {
            var c = URLComponents(url: wire.modelsURL(base: baseURL), resolvingAgainstBaseURL: false)!
            if let page { c.queryItems = (c.queryItems ?? []) + [page] }
            let json = try await get(c.url!)
            let (models, next) = wire.parseModels(json)
            for m in models where seen.insert(m.id).inserted { out.append(m) }
            page = next == page ? nil : next
        } while page != nil
        return out
    }

    public func countTokens(_ request: ChatRequest) async throws -> TokenCount {
        let wire = format.wire
        let prepared = request.preparingImages(nativeDetail: wire.nativeImageDetail)
        guard let url = wire.countTokensURL(base: baseURL, model: request.model) else {
            return TokenEstimator.count(prepared)
        }
        let body = wire.countTokensBody(try wire.body(prepared), model: request.model)
        let json = try await post(url, body: body)
        guard let n = wire.parseTokenCount(json) else { throw GenericAIError.invalidResponse(json.jsonString) }
        return TokenCount(inputTokens: n, isEstimate: false)
    }

    private func authorized(_ url: URL) async throws -> URLRequest {
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        for (k, v) in format.wire.headers { req.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        for (k, v) in try await auth.headers(provider: name) { req.setValue(v, forHTTPHeaderField: k) }
        return req
    }

    private func get(_ url: URL) async throws -> JSON { try await send(try await authorized(url)) }

    private func post(_ url: URL, body: [String: JSON]) async throws -> JSON {
        var req = try await authorized(url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSON.object(body).data()
        return try await send(req)
    }

    private func send(_ req: URLRequest) async throws -> JSON {
        let (data, resp) = try await session.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw GenericAIError.http(status: status, body: String(decoding: data, as: UTF8.self)) }
        guard let j = try? JSONDecoder().decode(JSON.self, from: data) else {
            throw GenericAIError.invalidResponse(String(decoding: data.prefix(500), as: UTF8.self))
        }
        return j
    }
}

// MARK: - Per-format catalog / counting

extension WireFormat {
    func modelsURL(base: URL) -> URL { base.appendingPathComponent("models") }
    func countTokensURL(base: URL, model: String) -> URL? { nil }
    func countTokensBody(_ body: [String: JSON], model: String) -> [String: JSON] { body }
    func parseTokenCount(_ json: JSON) -> Int? { json["input_tokens"]?.int }

    /// OpenAI-style `{data: [{id, ...}]}` with OpenRouter / models.dev extensions when present.
    func parseModels(_ json: JSON) -> ([ModelInfo], URLQueryItem?) {
        let entries = json["data"]?.array ?? json["models"]?.array ?? []
        return (entries.compactMap { e in
            guard let id = e["id"]?.string else { return nil }
            var m = ModelInfo(id: id, displayName: e["name"]?.string, raw: e)
            m.contextWindow = e["context_length"]?.int ?? e["context_window"]?.int
            m.maxOutputTokens = e["top_provider"]?["max_completion_tokens"]?.int ?? e["max_output_tokens"]?.int
            if let params = e["supported_parameters"]?.array?.compactMap(\.string) {
                // OpenRouter normalizes these effort levels for every reasoning model.
                m.reasoningEfforts = params.contains("reasoning") ? [.none, .minimal, .low, .medium, .high, .xhigh] : []
            }
            if let mods = e["architecture"]?["input_modalities"]?.array?.compactMap(\.string) {
                m.supportsImages = mods.contains("image")
            }
            return m
        }, nil)
    }
}

extension ResponsesFormat {
    func modelsURL(base: URL) -> URL {
        guard options.codex else { return base.appendingPathComponent("models") }
        var c = URLComponents(url: base.appendingPathComponent("models"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "client_version", value: options.codexClientVersion)]
        return c.url!
    }

    func countTokensURL(base: URL, model: String) -> URL? {
        options.codex ? nil : base.appendingPathComponent("\(options.path)/input_tokens")
    }

    func countTokensBody(_ body: [String: JSON], model: String) -> [String: JSON] {
        body.filter { ["model", "input", "instructions", "tools", "tool_choice", "reasoning", "text"].contains($0.key) }
    }

    func parseModels(_ json: JSON) -> ([ModelInfo], URLQueryItem?) {
        var out: [ModelInfo] = []
        if !options.codex {
            for e in json["data"]?.array ?? [] {
                if let id = e["id"]?.string { out.append(ModelInfo(id: id, raw: e)) }
            }
            return (out, nil)
        }
        for e in json["models"]?.array ?? [] {
            guard let id = e["slug"]?.string else { continue }
            var m = ModelInfo(id: id, displayName: e["display_name"]?.string, raw: e)
            m.contextWindow = e["context_window"]?.int
            let levels: [JSON] = e["supported_reasoning_levels"]?.array ?? []
            m.reasoningEfforts = levels.compactMap { (l: JSON) -> ReasoningEffort? in l["effort"]?.string.map { ReasoningEffort($0) } }
            m.defaultReasoningEffort = e["default_reasoning_level"]?.string.map { ReasoningEffort($0) }
            if let mods = e["input_modalities"]?.array { m.supportsImages = mods.contains(.string("image")) }
            out.append(m)
        }
        return (out, nil)
    }
}

extension AnthropicFormat {
    func modelsURL(base: URL) -> URL {
        var c = URLComponents(url: base.appendingPathComponent("models"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "limit", value: "1000")]
        return c.url!
    }

    func countTokensURL(base: URL, model: String) -> URL? { base.appendingPathComponent("messages/count_tokens") }

    func countTokensBody(_ body: [String: JSON], model: String) -> [String: JSON] {
        body.filter { ["model", "messages", "system", "tools", "tool_choice", "thinking"].contains($0.key) }
    }

    func parseModels(_ json: JSON) -> ([ModelInfo], URLQueryItem?) {
        let models = (json["data"]?.array ?? []).compactMap { e -> ModelInfo? in
            guard let id = e["id"]?.string else { return nil }
            let caps = e["capabilities"]
            var efforts: [ReasoningEffort]?
            if let effort = caps?["effort"]?.object {
                efforts = ReasoningEffort.ladder.filter { effort[$0.rawValue]?["supported"]?.bool == true }
            } else if caps?["thinking"] != nil {
                efforts = []   // no effort levels (older models: use `reasoningBudget`)
            }
            return ModelInfo(id: id, displayName: e["display_name"]?.string,
                             contextWindow: e["max_input_tokens"]?.int, maxOutputTokens: e["max_tokens"]?.int,
                             reasoningEfforts: efforts,
                             supportsImages: caps?["image_input"]?["supported"]?.bool, raw: e)
        }
        let next = json["has_more"]?.bool == true ? json["last_id"]?.string.map { URLQueryItem(name: "after_id", value: $0) } : nil
        return (models, next)
    }
}

extension GeminiFormat {
    func modelsURL(base: URL) -> URL {
        var c = URLComponents(url: base.appendingPathComponent("models"), resolvingAgainstBaseURL: false)!
        c.queryItems = [URLQueryItem(name: "pageSize", value: "1000")]
        return c.url!
    }

    func countTokensURL(base: URL, model: String) -> URL? {
        let path = model.hasPrefix("models/") ? model : "models/\(model)"
        return base.appendingPathComponent("\(path):countTokens")
    }

    func countTokensBody(_ body: [String: JSON], model: String) -> [String: JSON] {
        var inner = body.filter { ["contents", "systemInstruction", "tools", "toolConfig"].contains($0.key) }
        inner["model"] = .string(model.hasPrefix("models/") ? model : "models/\(model)")
        return ["generateContentRequest": .object(inner)]
    }

    func parseTokenCount(_ json: JSON) -> Int? { json["totalTokens"]?.int }

    func parseModels(_ json: JSON) -> ([ModelInfo], URLQueryItem?) {
        let models = (json["models"]?.array ?? []).compactMap { e -> ModelInfo? in
            guard let name = e["name"]?.string else { return nil }
            if let methods = e["supportedGenerationMethods"]?.array?.compactMap(\.string),
               !methods.contains("generateContent") { return nil }
            let id = name.hasPrefix("models/") ? String(name.dropFirst(7)) : name
            var efforts: [ReasoningEffort]?
            if let thinking = e["thinking"]?.bool {
                // Gemini reports only a boolean; these are the documented `thinkingLevel`s.
                efforts = !thinking ? [] : id.contains("flash") ? [.minimal, .low, .medium, .high] : [.low, .high]
            }
            return ModelInfo(id: id, displayName: e["displayName"]?.string,
                             contextWindow: e["inputTokenLimit"]?.int, maxOutputTokens: e["outputTokenLimit"]?.int,
                             reasoningEfforts: efforts, raw: e)
        }
        return (models, json["nextPageToken"]?.string.map { URLQueryItem(name: "pageToken", value: $0) })
    }
}


// MARK: - Local estimate

/// Rough, provider-agnostic token estimate (~4 chars/token for Latin text,
/// ~1 token per CJK character, images by pixel area).
public enum TokenEstimator {
    public static func count(_ request: ChatRequest) -> TokenCount {
        var n = 0
        for m in request.messages {
            n += 4
            for p in m.parts { n += count(p, defaultDetail: request.imageDetail) }
        }
        for t in request.tools { n += count(text: t.name + t.description + t.parameters.jsonString) + 8 }
        return TokenCount(inputTokens: n, isEstimate: true)
    }

    public static func count(text: String) -> Int {
        var latin = 0, cjk = 0
        for s in text.unicodeScalars { if s.value >= 0x2E80 { cjk += 1 } else { latin += 1 } }
        return cjk + (latin + 3) / 4
    }

    static func count(_ p: Part, defaultDetail: ImageDetail?) -> Int {
        switch p {
        case .text(let t): return count(text: t)
        case .reasoning(let r): return count(text: r.text)
        case .toolCall(let c): return count(text: c.name + c.arguments.jsonString) + 4
        case .toolResult(let r): return r.content.reduce(4) { $0 + count($1, defaultDetail: defaultDetail) }
        case .media(let m):
            guard m.isImage else { return (m.base64?.count ?? 4000) / 4 }
            if (m.detail ?? defaultDetail) == .low { return 85 }
            guard let s = m.pixelSize else { return 1_000 }
            return Swift.min(Swift.max(s.width * s.height / 750, 85), 6_000)
        }
    }
}
