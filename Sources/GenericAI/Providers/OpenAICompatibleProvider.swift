import Foundation

public struct OpenAICompatibleProvider: AIProvider {
    public let id: AIProviderID
    public let capabilities: Set<AICapability>
    public let baseURL: URL
    public let apiKey: String?
    public let headers: [String: String]

    public init(
        id: AIProviderID = "openai-compatible",
        baseURL: URL,
        apiKey: String? = nil,
        headers: [String: String] = [:]
    ) {
        self.id = id
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.headers = headers
        capabilities = [.generation, .streaming, .vision, .tools, .structuredOutput, .embeddings, .usage, .models]
    }

    public func perform(_ request: AIRequest) async throws -> AIResponse {
        switch request {
        case .generation(let request):
            return .generation(try await generate(request))
        case .embeddings(let request):
            return .embeddings(try await embed(request))
        case .models(let request):
            return .models(try await models(request))
        default:
            throw AIError.unsupportedCapability(request.requiredCapability, provider: id)
        }
    }

    public func stream(_ request: AIRequest) async throws -> AsyncThrowingStream<AIStreamEvent, Error> {
        guard case .generation(let request) = request else {
            throw AIError.unsupportedCapability(.streaming, provider: id)
        }
        var payload = chatPayload(request)
        payload["stream"] = true
        payload["stream_options"] = ["include_usage": true]
        let http = try AIHTTP.request(url: baseURL.appendingAPIPath("chat/completions"), headers: authHeaders, json: payload)
        let lines = try await AIHTTP.lineStream(http)

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in lines {
                        guard line.hasPrefix("data:") else { continue }
                        let raw = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if raw == "[DONE]" { break }
                        guard let data = raw.data(using: .utf8),
                              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        if let usage = parseUsage(object["usage"] as? [String: Any]) {
                            continuation.yield(.usage(usage))
                        }
                        guard let choice = (object["choices"] as? [[String: Any]])?.first,
                              let delta = choice["delta"] as? [String: Any] else { continue }
                        if let text = delta["content"] as? String, !text.isEmpty { continuation.yield(.textDelta(text)) }
                        if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty { continuation.yield(.reasoningDelta(reasoning)) }
                        for call in delta["tool_calls"] as? [[String: Any]] ?? [] {
                            let function = call["function"] as? [String: Any] ?? [:]
                            continuation.yield(.toolCallDelta(.init(
                                id: call["id"] as? String,
                                name: function["name"] as? String,
                                argumentsFragment: function["arguments"] as? String ?? "",
                                index: call["index"] as? Int
                            )))
                        }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private var authHeaders: [String: String] {
        var result = headers
        if let apiKey { result["Authorization"] = "Bearer \(apiKey)" }
        return result
    }

    private func generate(_ request: AIGenerationRequest) async throws -> AIGenerationResponse {
        var payload = chatPayload(request)
        payload["stream"] = false
        let http = try AIHTTP.request(url: baseURL.appendingAPIPath("chat/completions"), headers: authHeaders, json: payload)
        let object = try await AIHTTP.json(http)
        let choice = (object["choices"] as? [[String: Any]])?.first ?? [:]
        let message = choice["message"] as? [String: Any] ?? [:]
        var content: [AIContentPart] = []
        if let text = message["content"] as? String { content.append(.text(text)) }
        if let reasoning = message["reasoning_content"] as? String { content.append(.reasoning(reasoning)) }
        for item in message["tool_calls"] as? [[String: Any]] ?? [] {
            let function = item["function"] as? [String: Any] ?? [:]
            let argsString = function["arguments"] as? String ?? "{}"
            let args = (try? JSONSerialization.jsonObject(with: Data(argsString.utf8))).map(AIValue.init(jsonObject:)) ?? .string(argsString)
            content.append(.toolCall(.init(id: item["id"] as? String ?? UUID().uuidString, name: function["name"] as? String ?? "", arguments: args)))
        }
        return AIGenerationResponse(
            id: object["id"] as? String,
            model: (object["model"] as? String).map { AIModelID(rawValue: $0) },
            content: content,
            finishReason: choice["finish_reason"] as? String,
            usage: parseUsage(object["usage"] as? [String: Any]),
            raw: AIValue(jsonObject: object)
        )
    }

    private func embed(_ request: AIEmbeddingRequest) async throws -> AIEmbeddingResponse {
        let input: [Any] = request.inputs.map {
            switch $0 {
            case .text(let text): return text
            case .tokens(let tokens): return tokens
            case .content(let parts): return parts.compactMap { if case .text(let text) = $0 { return text }; return nil }.joined()
            }
        }
        var payload: [String: Any] = ["model": request.model.rawValue, "input": input]
        if let dimensions = request.dimensions { payload["dimensions"] = dimensions }
        let http = try AIHTTP.request(url: baseURL.appendingAPIPath("embeddings"), headers: authHeaders, json: payload)
        let object = try await AIHTTP.json(http)
        let embeddings = (object["data"] as? [[String: Any]] ?? []).map {
            AIEmbedding(index: $0["index"] as? Int ?? 0, vector: ($0["embedding"] as? [NSNumber] ?? []).map(\.doubleValue))
        }
        return AIEmbeddingResponse(model: request.model, embeddings: embeddings, usage: parseUsage(object["usage"] as? [String: Any]), raw: AIValue(jsonObject: object))
    }

    private func models(_ request: AIModelRequest) async throws -> AIModelResponse {
        let url = request.id.map { baseURL.appendingAPIPath("models/\($0.rawValue)") } ?? baseURL.appendingAPIPath("models")
        let http = try AIHTTP.request(url: url, method: "GET", headers: authHeaders)
        let object = try await AIHTTP.json(http)
        let rows: [[String: Any]] = request.id == nil ? (object["data"] as? [[String: Any]] ?? []) : [object]
        return AIModelResponse(models: rows.compactMap { row in
            guard let id = row["id"] as? String else { return nil }
            return AIModelInfo(id: AIModelID(rawValue: id), metadata: row.mapValues(AIValue.init(jsonObject:)))
        }, raw: AIValue(jsonObject: object))
    }

    private func chatPayload(_ request: AIGenerationRequest) -> [String: Any] {
        var messages: [[String: Any]] = []
        if let instructions = request.instructions { messages.append(["role": "developer", "content": instructions]) }
        for message in request.messages {
            var row: [String: Any] = ["role": message.role.rawValue]
            let textParts = message.content.compactMap { if case .text(let text) = $0 { return text }; return nil }
            let rich = message.content.compactMap { part -> [String: Any]? in
                switch part {
                case .text(let text): return ["type": "text", "text": text]
                case .image(let resource): return resourceDataURL(resource).map { ["type": "image_url", "image_url": ["url": $0]] }
                default: return nil
                }
            }
            row["content"] = rich.count == message.content.count && rich.count > 1 ? rich : textParts.joined()
            messages.append(row)
        }
        var payload: [String: Any] = ["model": request.model.rawValue, "messages": messages]
        if !request.tools.isEmpty {
            payload["tools"] = request.tools.map { tool in
                ["type": tool.kind, "function": ["name": tool.name, "description": tool.description as Any, "parameters": tool.inputSchema.jsonObject]]
            }
        }
        if let toolChoice = request.toolChoice {
            switch toolChoice {
            case .auto: payload["tool_choice"] = "auto"
            case .none: payload["tool_choice"] = "none"
            case .required: payload["tool_choice"] = "required"
            case .named(let name): payload["tool_choice"] = ["type": "function", "function": ["name": name]]
            case .custom(let value): payload["tool_choice"] = value.jsonObject
            }
        }
        switch request.responseFormat {
        case .jsonObject?: payload["response_format"] = ["type": "json_object"]
        case .jsonSchema(let name, let schema, let strict)?: payload["response_format"] = ["type": "json_schema", "json_schema": ["name": name, "schema": schema.jsonObject, "strict": strict]]
        case .custom(let value)?: payload["response_format"] = value.jsonObject
        default: break
        }
        let options = request.options
        if let value = options.temperature { payload["temperature"] = value }
        if let value = options.topP { payload["top_p"] = value }
        if let value = options.maxOutputTokens { payload["max_tokens"] = value }
        if let value = options.seed { payload["seed"] = value }
        if !options.stop.isEmpty { payload["stop"] = options.stop }
        if let value = options.frequencyPenalty { payload["frequency_penalty"] = value }
        if let value = options.presencePenalty { payload["presence_penalty"] = value }
        if let value = options.reasoningEffort { payload["reasoning_effort"] = value }
        for (key, value) in options.providerOptions { payload[key] = value.jsonObject }
        return payload
    }

    private func parseUsage(_ object: [String: Any]?) -> AIUsage? {
        guard let object else { return nil }
        let prompt = int64(object, "prompt_tokens")
        let completion = int64(object, "completion_tokens")
        let promptDetails = object["prompt_tokens_details"] as? [String: Any] ?? [:]
        let completionDetails = object["completion_tokens_details"] as? [String: Any] ?? [:]
        return AIUsage(inputTokens: prompt, outputTokens: completion, cachedInputTokens: int64(promptDetails, "cached_tokens"), reasoningTokens: int64(completionDetails, "reasoning_tokens"))
    }
}

public struct OpenAIProvider: AIProvider {
    private let base: OpenAICompatibleProvider
    public var id: AIProviderID { "openai" }
    public var capabilities: Set<AICapability> { base.capabilities }

    public init(apiKey: String, baseURL: URL = URL(string: "https://api.openai.com/v1")!) {
        base = OpenAICompatibleProvider(id: "openai", baseURL: baseURL, apiKey: apiKey)
    }

    public func perform(_ request: AIRequest) async throws -> AIResponse { try await base.perform(request) }
    public func stream(_ request: AIRequest) async throws -> AsyncThrowingStream<AIStreamEvent, Error> { try await base.stream(request) }
}
