import Foundation

public struct AnthropicProvider: AIProvider {
    public let id: AIProviderID = "anthropic"
    public let capabilities: Set<AICapability> = [.generation, .streaming, .vision, .tools, .structuredOutput, .tokenCounting, .usage]
    public let baseURL: URL
    public let apiKey: String
    public let version: String

    public init(apiKey: String, baseURL: URL = URL(string: "https://api.anthropic.com")!, version: String = "2023-06-01") {
        self.apiKey = apiKey
        self.baseURL = baseURL
        self.version = version
    }

    public func perform(_ request: AIRequest) async throws -> AIResponse {
        switch request {
        case .generation(let request): .generation(try await generate(request))
        case .tokenCount(let request): .tokenCount(try await countTokens(request))
        default: throw AIError.unsupportedCapability(request.requiredCapability, provider: id)
        }
    }

    public func stream(_ request: AIRequest) async throws -> AsyncThrowingStream<AIStreamEvent, Error> {
        guard case .generation(let request) = request else {
            throw AIError.unsupportedCapability(.streaming, provider: id)
        }
        var payload = messagePayload(request)
        payload["stream"] = true
        let http = try AIHTTP.request(url: baseURL.appendingAPIPath("v1/messages"), headers: authHeaders, json: payload)
        let lines = try await AIHTTP.lineStream(http)

        return AsyncThrowingStream { continuation in
            let task = Task {
                var usage = AIUsage()
                do {
                    for try await line in lines {
                        guard line.hasPrefix("data:") else { continue }
                        let raw = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard let data = raw.data(using: .utf8),
                              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        let type = object["type"] as? String
                        if type == "message_start", let message = object["message"] as? [String: Any], let u = message["usage"] as? [String: Any] {
                            usage.inputTokens = int64(u, "input_tokens")
                            usage.cachedInputTokens = int64(u, "cache_read_input_tokens")
                            usage.cacheWriteInputTokens = int64(u, "cache_creation_input_tokens")
                            continuation.yield(.usage(usage))
                        } else if type == "content_block_delta", let delta = object["delta"] as? [String: Any] {
                            switch delta["type"] as? String {
                            case "text_delta": if let text = delta["text"] as? String { continuation.yield(.textDelta(text)) }
                            case "thinking_delta": if let text = delta["thinking"] as? String { continuation.yield(.reasoningDelta(text)) }
                            case "input_json_delta": continuation.yield(.toolCallDelta(.init(argumentsFragment: delta["partial_json"] as? String ?? "")))
                            default: break
                            }
                        } else if type == "message_delta", let u = object["usage"] as? [String: Any] {
                            usage.outputTokens = int64(u, "output_tokens")
                            continuation.yield(.usage(usage))
                        }
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private var authHeaders: [String: String] {
        ["x-api-key": apiKey, "anthropic-version": version]
    }

    private func generate(_ request: AIGenerationRequest) async throws -> AIGenerationResponse {
        let http = try AIHTTP.request(url: baseURL.appendingAPIPath("v1/messages"), headers: authHeaders, json: messagePayload(request))
        let object = try await AIHTTP.json(http)
        var content: [AIContentPart] = []
        for block in object["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "text": if let text = block["text"] as? String { content.append(.text(text)) }
            case "thinking": if let text = block["thinking"] as? String { content.append(.reasoning(text)) }
            case "tool_use":
                content.append(.toolCall(.init(
                    id: block["id"] as? String ?? UUID().uuidString,
                    name: block["name"] as? String ?? "",
                    arguments: AIValue(jsonObject: block["input"] ?? [:])
                )))
            default: content.append(.custom(type: block["type"] as? String ?? "unknown", payload: AIValue(jsonObject: block)))
            }
        }
        let u = object["usage"] as? [String: Any] ?? [:]
        return AIGenerationResponse(
            id: object["id"] as? String,
            model: (object["model"] as? String).map { AIModelID(rawValue: $0) },
            content: content,
            finishReason: object["stop_reason"] as? String,
            usage: AIUsage(
                inputTokens: int64(u, "input_tokens"),
                outputTokens: int64(u, "output_tokens"),
                cachedInputTokens: int64(u, "cache_read_input_tokens"),
                cacheWriteInputTokens: int64(u, "cache_creation_input_tokens")
            ),
            raw: AIValue(jsonObject: object)
        )
    }

    private func countTokens(_ request: AITokenCountRequest) async throws -> AITokenCountResponse {
        let generation = AIGenerationRequest(model: request.model, messages: request.messages, tools: request.tools)
        var payload = messagePayload(generation)
        payload.removeValue(forKey: "max_tokens")
        let http = try AIHTTP.request(url: baseURL.appendingAPIPath("v1/messages/count_tokens"), headers: authHeaders, json: payload)
        let object = try await AIHTTP.json(http)
        return AITokenCountResponse(inputTokens: int64(object, "input_tokens"), raw: AIValue(jsonObject: object))
    }

    private func messagePayload(_ request: AIGenerationRequest) -> [String: Any] {
        var systemParts: [String] = []
        if let instructions = request.instructions { systemParts.append(instructions) }
        var messages: [[String: Any]] = []
        for message in request.messages {
            if message.role == .system || message.role == .developer {
                systemParts.append(contentsOf: message.content.compactMap { if case .text(let text) = $0 { return text }; return nil })
                continue
            }
            var blocks: [[String: Any]] = []
            for part in message.content {
                switch part {
                case .text(let text): blocks.append(["type": "text", "text": text])
                case .image(let resource):
                    if case .data(let data) = resource.location {
                        blocks.append(["type": "image", "source": ["type": "base64", "media_type": resource.mediaType ?? "image/png", "data": data.base64EncodedString()]])
                    } else if case .url(let url) = resource.location {
                        blocks.append(["type": "image", "source": ["type": "url", "url": url.absoluteString]])
                    }
                case .toolResult(let result): blocks.append(["type": "tool_result", "tool_use_id": result.callID, "content": String(describing: result.value.jsonObject), "is_error": result.isError])
                case .toolCall(let call): blocks.append(["type": "tool_use", "id": call.id, "name": call.name, "input": call.arguments.jsonObject])
                default: break
                }
            }
            messages.append(["role": message.role == .assistant ? "assistant" : "user", "content": blocks])
        }
        var payload: [String: Any] = [
            "model": request.model.rawValue,
            "messages": messages,
            "max_tokens": request.options.maxOutputTokens ?? 4096,
        ]
        if !systemParts.isEmpty { payload["system"] = systemParts.joined(separator: "\n\n") }
        if !request.tools.isEmpty {
            payload["tools"] = request.tools.map { ["name": $0.name, "description": $0.description ?? "", "input_schema": $0.inputSchema.jsonObject] }
        }
        if let choice = request.toolChoice {
            switch choice {
            case .auto: payload["tool_choice"] = ["type": "auto"]
            case .none: payload["tool_choice"] = ["type": "none"]
            case .required: payload["tool_choice"] = ["type": "any"]
            case .named(let name): payload["tool_choice"] = ["type": "tool", "name": name]
            case .custom(let value): payload["tool_choice"] = value.jsonObject
            }
        }
        if let value = request.options.temperature { payload["temperature"] = value }
        if let value = request.options.topP { payload["top_p"] = value }
        if let value = request.options.topK { payload["top_k"] = value }
        if !request.options.stop.isEmpty { payload["stop_sequences"] = request.options.stop }
        if let effort = request.options.reasoningEffort { payload["output_config"] = ["effort": effort] }
        for (key, value) in request.options.providerOptions { payload[key] = value.jsonObject }
        return payload
    }
}
