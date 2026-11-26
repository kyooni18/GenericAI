import Foundation
import Testing
@testable import GenericAI

private actor CallCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

@Test func generationUsesSingleFacadeAndTracksUsage() async throws {
    let ledger = AIUsageLedger()
    let provider = AnyAIProvider(
        id: "mock",
        capabilities: [.generation, .usage],
        perform: { request in
            guard case .generation(let generation) = request else {
                throw AIError.invalidRequest("expected generation")
            }
            return .generation(
                AIGenerationResponse(
                    model: generation.model,
                    content: [.text("hello")],
                    usage: AIUsage(inputTokens: 4, outputTokens: 2)
                )
            )
        }
    )

    let client = AIClient(provider: provider, usageLedger: ledger)
    let response = try await client.generate(
        AIGenerationRequest(
            model: "test-model",
            messages: [AIMessage(role: .user, text: "hi")]
        )
    )

    #expect(response.text == "hello")
    let snapshot = await ledger.snapshot()
    #expect(snapshot.total.inputTokens == 4)
    #expect(snapshot.total.outputTokens == 2)
    #expect(snapshot.byProviderAndModel[AIUsageBucket(provider: "mock", model: "test-model")]?.totalTokens == 6)
}

@Test func simpleGenerateReturnsJustText() async throws {
    let provider = AnyAIProvider(
        id: "simple",
        capabilities: [.generation],
        perform: { _ in .generation(AIGenerationResponse(content: [.text("tiny API")])) }
    )
    let client = AIClient(provider: provider)

    let text = try await client.generate(model: "model", prompt: "hello")

    #expect(text == "tiny API")
}

@Test func builtInProviderFactoriesExposeExpectedProviderIDs() {
    #expect(AIClient.openAI(apiKey: "test").providerID == "openai")
    #expect(AIClient.anthropic(apiKey: "test").providerID == "anthropic")
    #expect(AIClient.gemini(apiKey: "test").providerID == "gemini")
    #expect(AIClient.ollama().providerID == "ollama")
}

@Test func explicitResultCacheAvoidsSecondProviderCall() async throws {
    let counter = CallCounter()
    let cache = AIMemoryResponseCache()
    let provider = AnyAIProvider(
        id: "cache-provider",
        capabilities: [.generation],
        perform: { _ in
            await counter.increment()
            return .generation(AIGenerationResponse(content: [.text("cached")]))
        }
    )
    let client = AIClient(provider: provider, responseCache: cache)
    let request = AIGenerationRequest(
        model: "test-model",
        messages: [AIMessage(role: .user, text: "same")]
    )
    let options = AIExecutionOptions(cachePolicy: .use(ttl: 60))

    _ = try await client.generate(request, options: options)
    _ = try await client.generate(request, options: options)

    #expect(await counter.value == 1)
}

@Test func unsupportedCapabilityFailsBeforeProviderCall() async throws {
    let counter = CallCounter()
    let provider = AnyAIProvider(
        id: "text-only",
        capabilities: [.generation],
        perform: { _ in
            await counter.increment()
            return .embeddings(AIEmbeddingResponse(embeddings: []))
        }
    )
    let client = AIClient(provider: provider)

    await #expect(throws: AIError.self) {
        _ = try await client.embed(
            AIEmbeddingRequest(model: "embed-model", inputs: [.text("hello")])
        )
    }
    #expect(await counter.value == 0)
}

@Test func streamingTracksFinalUsageOnce() async throws {
    let ledger = AIUsageLedger()
    let provider = AnyAIProvider(
        id: "stream-provider",
        capabilities: [.generation, .streaming, .usage],
        perform: { _ in .generation(AIGenerationResponse(content: [])) },
        stream: { _ in
            AsyncThrowingStream { continuation in
                continuation.yield(.textDelta("hel"))
                continuation.yield(.textDelta("lo"))
                continuation.yield(.usage(AIUsage(inputTokens: 3, outputTokens: 2)))
                continuation.finish()
            }
        }
    )
    let client = AIClient(provider: provider, usageLedger: ledger)
    let request = AIGenerationRequest(
        model: "stream-model",
        messages: [AIMessage(role: .user, text: "hi")]
    )

    var text = ""
    let stream = try await client.stream(request)
    for try await event in stream {
        if case .textDelta(let delta) = event { text += delta }
    }

    #expect(text == "hello")
    let snapshot = await ledger.snapshot()
    #expect(snapshot.records.count == 1)
    #expect(snapshot.total.totalTokens == 5)
}

@Test func extensionRequestAllowsUnknownFutureCapability() async throws {
    let provider = AnyAIProvider(
        id: "future-provider",
        capabilities: ["quantum-reroute"],
        perform: { request in
            guard case .extension(let request) = request else {
                throw AIError.invalidRequest("expected extension")
            }
            return .extension(AIExtensionResponse(payload: request.payload))
        }
    )
    let client = AIClient(provider: provider)
    let response = try await client.invoke(
        AIExtensionRequest(
            capability: "quantum-reroute",
            operation: "route",
            payload: ["enabled": true]
        )
    )

    #expect(response.payload == ["enabled": true])
}

@Test func batchCanContainHeterogeneousRequests() {
    let batch = AIBatchRequest(
        action: .submit,
        items: [
            AIBatchItem(
                id: "generation",
                request: .generation(
                    AIGenerationRequest(
                        model: "text-model",
                        messages: [AIMessage(role: .user, text: "hello")]
                    )
                )
            ),
            AIBatchItem(
                id: "embedding",
                request: .embeddings(
                    AIEmbeddingRequest(model: "embed-model", inputs: [.text("hello")])
                )
            ),
        ]
    )

    #expect(batch.items.count == 2)
    #expect(batch.items[0].request.requiredCapability == .generation)
    #expect(batch.items[1].request.requiredCapability == .embeddings)
}
