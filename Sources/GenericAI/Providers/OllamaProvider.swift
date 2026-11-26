import Foundation

public struct OllamaProvider: AIProvider {
    public let id: AIProviderID = "ollama"
    public let capabilities: Set<AICapability> = [.generation, .streaming, .vision, .tools, .structuredOutput, .embeddings, .usage, .models]
    public let baseURL: URL
    public let apiKey: String?

    public init(baseURL: URL = URL(string: "http://localhost:11434")!, apiKey: String? = nil) {
        self.baseURL = baseURL
        self.apiKey = apiKey
    }

    public func perform(_ request: AIRequest) async throws -> AIResponse {
        switch request {
        case .generation(let request): .generation(try await generate(request))
        case .embeddings(let request): .embeddings(try await embed(request))
        case .models(let request): .models(try await models(request))
        default: throw AIError.unsupportedCapability(request.requiredCapability, provider: id)
        }
    }

    public func stream(_ request: AIRequest) async throws -> AsyncThrowingStream<AIStreamEvent, Error> {
        guard case .generation(let request) = request else { throw AIError.unsupportedCapability(.streaming, provider: id) }
        var payload = chatPayload(request)
        payload["stream"] = true
        let lines = try await AIHTTP.lineStream(AIHTTP.request(url: baseURL.appendingAPIPath("api/chat"), headers: headers, json: payload))
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in lines where !line.isEmpty {
                        guard let data = line.data(using: .utf8), let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        let message = object["message"] as? [String: Any] ?? [:]
                        if let text = message["content"] as? String, !text.isEmpty { continuation.yield(.textDelta(text)) }
                        if let thinking = message["thinking"] as? String, !thinking.isEmpty { continuation.yield(.reasoningDelta(thinking)) }
                        if object["done"] as? Bool == true { continuation.yield(.usage(AIUsage(inputTokens: int64(object, "prompt_eval_count"), outputTokens: int64(object, "eval_count")))) }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private var headers: [String: String] { apiKey.map { ["Authorization": "Bearer \($0)"] } ?? [:] }

    private func generate(_ request: AIGenerationRequest) async throws -> AIGenerationResponse {
        var payload = chatPayload(request)
        payload["stream"] = false
        let object = try await AIHTTP.json(AIHTTP.request(url: baseURL.appendingAPIPath("api/chat"), headers: headers, json: payload))
        let message = object["message"] as? [String: Any] ?? [:]
        var content: [AIContentPart] = []
        if let text = message["content"] as? String { content.append(.text(text)) }
        if let thinking = message["thinking"] as? String, !thinking.isEmpty { content.append(.reasoning(thinking)) }
        for item in message["tool_calls"] as? [[String: Any]] ?? [] {
            let function = item["function"] as? [String: Any] ?? [:]
            content.append(.toolCall(.init(id: UUID().uuidString, name: function["name"] as? String ?? "", arguments: AIValue(jsonObject: function["arguments"] ?? [:]))))
        }
        return AIGenerationResponse(model: request.model, content: content, finishReason: object["done_reason"] as? String, usage: AIUsage(inputTokens: int64(object, "prompt_eval_count"), outputTokens: int64(object, "eval_count")), raw: AIValue(jsonObject: object))
    }

    private func embed(_ request: AIEmbeddingRequest) async throws -> AIEmbeddingResponse {
        let inputs: [String] = request.inputs.map {
            switch $0 {
            case .text(let text): text
            case .tokens(let tokens): tokens.map(String.init).joined(separator: " ")
            case .content(let parts): parts.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined()
            }
        }
        let payload: [String: Any] = ["model": request.model.rawValue, "input": inputs]
        let object = try await AIHTTP.json(AIHTTP.request(url: baseURL.appendingAPIPath("api/embed"), headers: headers, json: payload))
        let vectors = object["embeddings"] as? [[NSNumber]] ?? []
        return AIEmbeddingResponse(model: request.model, embeddings: vectors.enumerated().map { AIEmbedding(index: $0.offset, vector: $0.element.map(\.doubleValue)) }, usage: AIUsage(inputTokens: int64(object, "prompt_eval_count")), raw: AIValue(jsonObject: object))
    }

    private func models(_ request: AIModelRequest) async throws -> AIModelResponse {
        let object = try await AIHTTP.json(AIHTTP.request(url: baseURL.appendingAPIPath("api/tags"), method: "GET", headers: headers))
        let rows = object["models"] as? [[String: Any]] ?? []
        let models = rows.compactMap { row -> AIModelInfo? in
            guard let name = row["name"] as? String else { return nil }
            if let requested = request.id, requested.rawValue != name { return nil }
            return AIModelInfo(id: AIModelID(rawValue: name), metadata: row.mapValues(AIValue.init(jsonObject:)))
        }
        return AIModelResponse(models: models, raw: AIValue(jsonObject: object))
    }

    private func chatPayload(_ request: AIGenerationRequest) -> [String: Any] {
        var messages: [[String: Any]] = []
        if let instructions = request.instructions { messages.append(["role": "system", "content": instructions]) }
        for message in request.messages {
            var row: [String: Any] = ["role": message.role == .developer ? "system" : message.role.rawValue]
            row["content"] = message.content.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined()
            let images = message.content.compactMap { part -> String? in
                guard case .image(let resource) = part else { return nil }
                switch resource.location {
                case .data(let data): return data.base64EncodedString()
                case .fileURL(let url): return (try? Data(contentsOf: url))?.base64EncodedString()
                default: return nil
                }
            }
            if !images.isEmpty { row["images"] = images }
            messages.append(row)
        }
        var payload: [String: Any] = ["model": request.model.rawValue, "messages": messages]
        if !request.tools.isEmpty { payload["tools"] = request.tools.map { ["type": "function", "function": ["name": $0.name, "description": $0.description ?? "", "parameters": $0.inputSchema.jsonObject]] } }
        if case .jsonObject? = request.responseFormat { payload["format"] = "json" }
        if case .jsonSchema(_, let schema, _)? = request.responseFormat { payload["format"] = schema.jsonObject }
        var options: [String: Any] = [:]
        if let value = request.options.temperature { options["temperature"] = value }
        if let value = request.options.topP { options["top_p"] = value }
        if let value = request.options.topK { options["top_k"] = value }
        if let value = request.options.seed { options["seed"] = value }
        if !request.options.stop.isEmpty { options["stop"] = request.options.stop }
        if let value = request.options.maxOutputTokens { options["num_predict"] = value }
        if !options.isEmpty { payload["options"] = options }
        if let effort = request.options.reasoningEffort { payload["think"] = effort }
        for (key, value) in request.options.providerOptions { payload[key] = value.jsonObject }
        return payload
    }
}
