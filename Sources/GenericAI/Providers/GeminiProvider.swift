import Foundation

public struct GeminiProvider: AIProvider {
    public let id: AIProviderID = "gemini"
    public let capabilities: Set<AICapability> = [.generation, .streaming, .vision, .audioInput, .video, .files, .tools, .structuredOutput, .embeddings, .tokenCounting, .usage, .models]
    public let apiKey: String
    public let baseURL: URL

    public init(apiKey: String, baseURL: URL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!) {
        self.apiKey = apiKey
        self.baseURL = baseURL
    }

    public func perform(_ request: AIRequest) async throws -> AIResponse {
        switch request {
        case .generation(let request): .generation(try await generate(request))
        case .embeddings(let request): .embeddings(try await embed(request))
        case .tokenCount(let request): .tokenCount(try await countTokens(request))
        case .models(let request): .models(try await models(request))
        default: throw AIError.unsupportedCapability(request.requiredCapability, provider: id)
        }
    }

    public func stream(_ request: AIRequest) async throws -> AsyncThrowingStream<AIStreamEvent, Error> {
        guard case .generation(let request) = request else { throw AIError.unsupportedCapability(.streaming, provider: id) }
        let model = normalizedModel(request.model)
        var components = URLComponents(url: baseURL.appendingAPIPath("models/\(model):streamGenerateContent"), resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "alt", value: "sse")]
        let http = try AIHTTP.request(url: components.url!, headers: headers, json: generationPayload(request))
        let lines = try await AIHTTP.lineStream(http)
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in lines {
                        guard line.hasPrefix("data:") else { continue }
                        let raw = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard let data = raw.data(using: .utf8), let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        emitChunk(object, to: continuation)
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private var headers: [String: String] { ["x-goog-api-key": apiKey] }
    private func normalizedModel(_ model: AIModelID) -> String { model.rawValue.replacingOccurrences(of: "models/", with: "") }

    private func generate(_ request: AIGenerationRequest) async throws -> AIGenerationResponse {
        let url = baseURL.appendingAPIPath("models/\(normalizedModel(request.model)):generateContent")
        let object = try await AIHTTP.json(AIHTTP.request(url: url, headers: headers, json: generationPayload(request)))
        return parseGeneration(object, model: request.model)
    }

    private func embed(_ request: AIEmbeddingRequest) async throws -> AIEmbeddingResponse {
        var embeddings: [AIEmbedding] = []
        for (index, input) in request.inputs.enumerated() {
            let text: String
            switch input {
            case .text(let value): text = value
            case .tokens(let values): text = values.map(String.init).joined(separator: " ")
            case .content(let parts): text = parts.compactMap { if case .text(let value) = $0 { return value }; return nil }.joined()
            }
            var payload: [String: Any] = ["content": ["parts": [["text": text]]]]
            if let task = request.task { payload["taskType"] = task }
            if let dimensions = request.dimensions { payload["outputDimensionality"] = dimensions }
            let url = baseURL.appendingAPIPath("models/\(normalizedModel(request.model)):embedContent")
            let object = try await AIHTTP.json(AIHTTP.request(url: url, headers: headers, json: payload))
            let values = ((object["embedding"] as? [String: Any])?["values"] as? [NSNumber] ?? []).map(\.doubleValue)
            embeddings.append(AIEmbedding(index: index, vector: values))
        }
        return AIEmbeddingResponse(model: request.model, embeddings: embeddings)
    }

    private func countTokens(_ request: AITokenCountRequest) async throws -> AITokenCountResponse {
        let generation = AIGenerationRequest(model: request.model, messages: request.messages, tools: request.tools)
        let payload = ["contents": generationPayload(generation)["contents"] ?? []]
        let url = baseURL.appendingAPIPath("models/\(normalizedModel(request.model)):countTokens")
        let object = try await AIHTTP.json(AIHTTP.request(url: url, headers: headers, json: payload))
        return AITokenCountResponse(inputTokens: int64(object, "totalTokens"), raw: AIValue(jsonObject: object))
    }

    private func models(_ request: AIModelRequest) async throws -> AIModelResponse {
        let url = request.id.map { baseURL.appendingAPIPath("models/\(normalizedModel($0))") } ?? baseURL.appendingAPIPath("models")
        let object = try await AIHTTP.json(AIHTTP.request(url: url, method: "GET", headers: headers))
        let rows = request.id == nil ? (object["models"] as? [[String: Any]] ?? []) : [object]
        return AIModelResponse(models: rows.compactMap {
            guard let name = $0["name"] as? String else { return nil }
            return AIModelInfo(id: AIModelID(rawValue: name.replacingOccurrences(of: "models/", with: "")), name: $0["displayName"] as? String, contextWindow: $0["inputTokenLimit"] as? Int, maxOutputTokens: $0["outputTokenLimit"] as? Int, metadata: $0.mapValues(AIValue.init(jsonObject:)))
        }, raw: AIValue(jsonObject: object))
    }

    private func generationPayload(_ request: AIGenerationRequest) -> [String: Any] {
        var system = request.instructions.map { [$0] } ?? []
        var contents: [[String: Any]] = []
        for message in request.messages {
            if message.role == .system || message.role == .developer {
                system.append(contentsOf: message.content.compactMap { if case .text(let text) = $0 { return text }; return nil })
                continue
            }
            var parts: [[String: Any]] = []
            for part in message.content {
                switch part {
                case .text(let text): parts.append(["text": text])
                case .image(let resource), .audio(let resource), .video(let resource), .file(let resource):
                    switch resource.location {
                    case .data(let data): parts.append(["inlineData": ["mimeType": resource.mediaType ?? "application/octet-stream", "data": data.base64EncodedString()]])
                    case .url(let url), .fileURL(let url): parts.append(["fileData": ["mimeType": resource.mediaType ?? "application/octet-stream", "fileUri": url.absoluteString]])
                    case .providerID(let id): parts.append(["fileData": ["mimeType": resource.mediaType ?? "application/octet-stream", "fileUri": id]])
                    }
                case .toolResult(let result): parts.append(["functionResponse": ["name": result.callID, "response": result.value.jsonObject]])
                case .toolCall(let call): parts.append(["functionCall": ["name": call.name, "args": call.arguments.jsonObject]])
                default: break
                }
            }
            contents.append(["role": message.role == .assistant ? "model" : "user", "parts": parts])
        }
        var payload: [String: Any] = ["contents": contents]
        if !system.isEmpty { payload["systemInstruction"] = ["parts": [["text": system.joined(separator: "\n\n")]]] }
        if !request.tools.isEmpty { payload["tools"] = [["functionDeclarations": request.tools.map { ["name": $0.name, "description": $0.description ?? "", "parametersJsonSchema": $0.inputSchema.jsonObject] }]] }
        var config: [String: Any] = [:]
        if let value = request.options.temperature { config["temperature"] = value }
        if let value = request.options.topP { config["topP"] = value }
        if let value = request.options.topK { config["topK"] = value }
        if let value = request.options.maxOutputTokens { config["maxOutputTokens"] = value }
        if !request.options.stop.isEmpty { config["stopSequences"] = request.options.stop }
        if case .jsonObject? = request.responseFormat { config["responseMimeType"] = "application/json" }
        if case .jsonSchema(_, let schema, _)? = request.responseFormat { config["responseMimeType"] = "application/json"; config["responseJsonSchema"] = schema.jsonObject }
        if !config.isEmpty { payload["generationConfig"] = config }
        for (key, value) in request.options.providerOptions { payload[key] = value.jsonObject }
        return payload
    }

    private func parseGeneration(_ object: [String: Any], model: AIModelID) -> AIGenerationResponse {
        let candidate = (object["candidates"] as? [[String: Any]])?.first ?? [:]
        let contentObject = candidate["content"] as? [String: Any] ?? [:]
        var content: [AIContentPart] = []
        for part in contentObject["parts"] as? [[String: Any]] ?? [] {
            if let text = part["text"] as? String { content.append(.text(text)) }
            if let call = part["functionCall"] as? [String: Any] { content.append(.toolCall(.init(id: UUID().uuidString, name: call["name"] as? String ?? "", arguments: AIValue(jsonObject: call["args"] ?? [:])))) }
        }
        let usageObject = object["usageMetadata"] as? [String: Any] ?? [:]
        let usage = AIUsage(inputTokens: int64(usageObject, "promptTokenCount"), outputTokens: int64(usageObject, "candidatesTokenCount"), cachedInputTokens: int64(usageObject, "cachedContentTokenCount"), reasoningTokens: int64(usageObject, "thoughtsTokenCount"))
        return AIGenerationResponse(model: model, content: content, finishReason: candidate["finishReason"] as? String, usage: usage, raw: AIValue(jsonObject: object))
    }

    private func emitChunk(_ object: [String: Any], to continuation: AsyncThrowingStream<AIStreamEvent, Error>.Continuation) {
        let candidate = (object["candidates"] as? [[String: Any]])?.first ?? [:]
        let content = candidate["content"] as? [String: Any] ?? [:]
        for part in content["parts"] as? [[String: Any]] ?? [] {
            if let text = part["text"] as? String { continuation.yield(.textDelta(text)) }
        }
        if let usageObject = object["usageMetadata"] as? [String: Any] {
            continuation.yield(.usage(AIUsage(inputTokens: int64(usageObject, "promptTokenCount"), outputTokens: int64(usageObject, "candidatesTokenCount"), cachedInputTokens: int64(usageObject, "cachedContentTokenCount"), reasoningTokens: int64(usageObject, "thoughtsTokenCount"))))
        }
    }
}
