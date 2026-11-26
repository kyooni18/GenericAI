import Foundation

/// The single provider-neutral facade applications use.
public actor AIClient {
    public nonisolated let providerID: AIProviderID
    public nonisolated let capabilities: Set<AICapability>

    private let provider: AnyAIProvider
    private let usageLedger: AIUsageLedger?
    private let responseCache: (any AIResponseCache)?

    public init<P: AIProvider>(
        provider: P,
        usageLedger: AIUsageLedger? = nil,
        responseCache: (any AIResponseCache)? = nil
    ) {
        let erased = AnyAIProvider(provider)
        self.provider = erased
        providerID = erased.id
        capabilities = erased.capabilities
        self.usageLedger = usageLedger
        self.responseCache = responseCache
    }

    public init(
        provider: AnyAIProvider,
        usageLedger: AIUsageLedger? = nil,
        responseCache: (any AIResponseCache)? = nil
    ) {
        self.provider = provider
        providerID = provider.id
        capabilities = provider.capabilities
        self.usageLedger = usageLedger
        self.responseCache = responseCache
    }

    public nonisolated func supports(_ capability: AICapability) -> Bool {
        capabilities.contains(capability)
    }

    public func generate(
        model: AIModelID,
        prompt: String,
        instructions: String? = nil
    ) async throws -> String {
        try await generate(
            AIGenerationRequest(
                model: model,
                messages: [AIMessage(role: .user, text: prompt)],
                instructions: instructions
            )
        ).text
    }

    public func stream(
        model: AIModelID,
        prompt: String,
        instructions: String? = nil
    ) async throws -> AsyncThrowingStream<String, Error> {
        let source = try await stream(
            AIGenerationRequest(
                model: model,
                messages: [AIMessage(role: .user, text: prompt)],
                instructions: instructions
            )
        )

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in source {
                        if case .textDelta(let text) = event {
                            continuation.yield(text)
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func embed(model: AIModelID, text: String) async throws -> [Double] {
        let response = try await embed(
            AIEmbeddingRequest(model: model, inputs: [.text(text)])
        )
        guard let first = response.embeddings.first else {
            throw AIError.invalidRequest("Provider returned no embedding.")
        }
        return first.vector
    }

    public func perform(
        _ request: AIRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIResponse {
        if options.validateCapabilities {
            try require(request.requiredCapability)
        }

        let key = AIRequestCacheKey(
            provider: providerID,
            request: request,
            namespace: options.cacheNamespace
        )

        switch options.cachePolicy {
        case .bypass:
            break
        case .use:
            if let responseCache, let cached = await responseCache.value(for: key) {
                return cached
            }
        case .reload:
            break
        case .cacheOnly:
            guard let responseCache else { throw AIError.cacheUnavailable }
            guard let cached = await responseCache.value(for: key) else { throw AIError.cacheMiss }
            return cached
        }

        let response = try await provider.perform(request)

        if let usage = response.usage, let usageLedger {
            await usageLedger.record(provider: providerID, model: request.model, usage: usage)
        }

        switch options.cachePolicy {
        case .use(let ttl), .reload(let ttl):
            if let responseCache {
                await responseCache.insert(response, for: key, ttl: ttl)
            }
        case .bypass, .cacheOnly:
            break
        }

        return response
    }

    public func stream(
        _ request: AIRequest,
        validateCapabilities: Bool = true
    ) async throws -> AsyncThrowingStream<AIStreamEvent, Error> {
        if validateCapabilities {
            try require(request.requiredCapability)
            try require(.streaming)
        }

        let source = try await provider.stream(request)
        let ledger = usageLedger
        let providerID = providerID
        let model = request.model

        return AsyncThrowingStream { continuation in
            let task = Task {
                var latestUsage: AIUsage?
                do {
                    for try await event in source {
                        switch event {
                        case .usage(let usage):
                            latestUsage = usage
                        case .completed(let response):
                            latestUsage = response.usage ?? latestUsage
                        default:
                            break
                        }
                        continuation.yield(event)
                    }

                    if let latestUsage, let ledger {
                        await ledger.record(provider: providerID, model: model, usage: latestUsage)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func generate(
        _ request: AIGenerationRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIGenerationResponse {
        let response = try await perform(.generation(request), options: options)
        guard case .generation(let value) = response else {
            throw unexpected(expected: "generation", response: response)
        }
        return value
    }

    public func stream(
        _ request: AIGenerationRequest,
        validateCapabilities: Bool = true
    ) async throws -> AsyncThrowingStream<AIStreamEvent, Error> {
        try await stream(.generation(request), validateCapabilities: validateCapabilities)
    }

    public func embed(
        _ request: AIEmbeddingRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIEmbeddingResponse {
        let response = try await perform(.embeddings(request), options: options)
        guard case .embeddings(let value) = response else {
            throw unexpected(expected: "embeddings", response: response)
        }
        return value
    }

    public func image(
        _ request: AIImageRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIImageResponse {
        let response = try await perform(.image(request), options: options)
        guard case .image(let value) = response else {
            throw unexpected(expected: "image", response: response)
        }
        return value
    }

    public func audio(
        _ request: AIAudioRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIAudioResponse {
        let response = try await perform(.audio(request), options: options)
        guard case .audio(let value) = response else {
            throw unexpected(expected: "audio", response: response)
        }
        return value
    }

    public func files(
        _ request: AIFileRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIFileResponse {
        let response = try await perform(.file(request), options: options)
        guard case .file(let value) = response else {
            throw unexpected(expected: "file", response: response)
        }
        return value
    }

    public func countTokens(
        _ request: AITokenCountRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AITokenCountResponse {
        let response = try await perform(.tokenCount(request), options: options)
        guard case .tokenCount(let value) = response else {
            throw unexpected(expected: "token-count", response: response)
        }
        return value
    }

    public func promptCache(
        _ request: AIPromptCacheRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIPromptCacheResponse {
        let response = try await perform(.promptCache(request), options: options)
        guard case .promptCache(let value) = response else {
            throw unexpected(expected: "prompt-cache", response: response)
        }
        return value
    }

    public func moderate(
        _ request: AIModerationRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIModerationResponse {
        let response = try await perform(.moderation(request), options: options)
        guard case .moderation(let value) = response else {
            throw unexpected(expected: "moderation", response: response)
        }
        return value
    }

    public func rerank(
        _ request: AIRerankRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIRerankResponse {
        let response = try await perform(.rerank(request), options: options)
        guard case .rerank(let value) = response else {
            throw unexpected(expected: "rerank", response: response)
        }
        return value
    }

    public func resource(
        _ request: AIResourceRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIResourceResponse {
        let response = try await perform(.resource(request), options: options)
        guard case .resource(let value) = response else {
            throw unexpected(expected: "resource", response: response)
        }
        return value
    }

    public func batch(
        _ request: AIBatchRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIBatchResponse {
        let response = try await perform(.batch(request), options: options)
        guard case .batch(let value) = response else {
            throw unexpected(expected: "batch", response: response)
        }
        return value
    }

    public func models(
        _ request: AIModelRequest = .init(),
        options: AIExecutionOptions = .init()
    ) async throws -> AIModelResponse {
        let response = try await perform(.models(request), options: options)
        guard case .models(let value) = response else {
            throw unexpected(expected: "models", response: response)
        }
        return value
    }

    public func invoke(
        _ request: AIExtensionRequest,
        options: AIExecutionOptions = .init()
    ) async throws -> AIExtensionResponse {
        let response = try await perform(.extension(request), options: options)
        guard case .extension(let value) = response else {
            throw unexpected(expected: "extension", response: response)
        }
        return value
    }

    public func openLiveSession(_ request: AILiveSessionRequest) async throws -> AnyAILiveSession {
        try require(.realtime)

        let source = try await provider.openLiveSession(request)
        let ledger = usageLedger
        let providerID = providerID
        let model = request.model

        return AnyAILiveSession(
            send: { event in try await source.send(event) },
            events: {
                let events = source.events
                return AsyncThrowingStream { continuation in
                    let task = Task {
                        var latestUsage: AIUsage?
                        do {
                            for try await event in events {
                                if case .usage(let usage) = event {
                                    latestUsage = usage
                                }
                                continuation.yield(event)
                            }
                            if let latestUsage, let ledger {
                                await ledger.record(provider: providerID, model: model, usage: latestUsage)
                            }
                            continuation.finish()
                        } catch {
                            continuation.finish(throwing: error)
                        }
                    }
                    continuation.onTermination = { _ in task.cancel() }
                }
            },
            close: { await source.close() }
        )
    }

    private func require(_ capability: AICapability) throws {
        guard capabilities.contains(capability) else {
            throw AIError.unsupportedCapability(capability, provider: providerID)
        }
    }

    private func unexpected(expected: String, response: AIResponse) -> AIError {
        AIError.unexpectedResponse(expected: expected, actual: response.kindName)
    }
}

private extension AIResponse {
    var kindName: String {
        switch self {
        case .generation: "generation"
        case .embeddings: "embeddings"
        case .image: "image"
        case .audio: "audio"
        case .file: "file"
        case .tokenCount: "token-count"
        case .promptCache: "prompt-cache"
        case .moderation: "moderation"
        case .rerank: "rerank"
        case .resource: "resource"
        case .batch: "batch"
        case .models: "models"
        case .extension: "extension"
        }
    }
}
