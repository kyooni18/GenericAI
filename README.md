# GenericAI

[한국어](README.ko.md)

GenericAI is a Swift 6 package for using different AI providers through one API.

```swift
import GenericAI

let ai = AIClient.openAI(apiKey: key)
let text = try await ai.generate(model: "gpt-5", prompt: "Hello")
```

Changing providers does not change the calling style:

```swift
let ai = AIClient.anthropic(apiKey: key)
let ai = AIClient.gemini(apiKey: key)
let ai = AIClient.ollama()
let ai = AIClient.openAICompatible(baseURL: serverURL, apiKey: key)
```

GenericAI has a small convenience API for common work and a typed lower-level API for tools, multimodal messages, structured output, usage, caching, token counting, batches, realtime sessions, provider resources, and provider-specific extensions.

## Requirements

- Swift 6
- macOS 13+
- iOS 16+
- tvOS 16+
- watchOS 9+
- visionOS 1+

GenericAI only depends on the Swift and Apple platform libraries. The built-in HTTP providers do not require a vendor SDK.

## Installation

For a local checkout:

```swift
dependencies: [
    .package(path: "../GenericAI")
]
```

Then add `GenericAI` to the target that uses it:

```swift
.target(
    name: "MyApp",
    dependencies: ["GenericAI"]
)
```

Import it in Swift:

```swift
import GenericAI
```

## Built-in providers

### OpenAI

```swift
let ai = AIClient.openAI(apiKey: openAIKey)
```

You can override the endpoint when necessary:

```swift
let ai = AIClient.openAI(
    apiKey: openAIKey,
    baseURL: URL(string: "https://api.openai.com/v1")!
)
```

### Anthropic

```swift
let ai = AIClient.anthropic(apiKey: anthropicKey)
```

### Gemini

```swift
let ai = AIClient.gemini(apiKey: geminiKey)
```

### Ollama

The default endpoint is `http://localhost:11434`.

```swift
let ai = AIClient.ollama()
```

For a remote Ollama server:

```swift
let ai = AIClient.ollama(
    baseURL: URL(string: "http://192.168.1.20:11434")!
)
```

### OpenAI-compatible APIs

Use this for services that expose compatible chat-completions, embeddings, and model endpoints.

```swift
let ai = AIClient.openAICompatible(
    baseURL: URL(string: "https://example.com/v1")!,
    apiKey: key
)
```

Custom headers are supported:

```swift
let ai = AIClient.openAICompatible(
    baseURL: endpoint,
    apiKey: key,
    headers: ["X-Project-ID": "my-project"]
)
```

## Text generation

The smallest API returns only the generated text:

```swift
let text = try await ai.generate(
    model: "model-id",
    prompt: "Explain event horizons in two paragraphs."
)
```

Add system/developer-style instructions separately from the user prompt:

```swift
let text = try await ai.generate(
    model: "model-id",
    prompt: "Explain event horizons.",
    instructions: "Be concise and technically precise."
)
```

Use `AIGenerationRequest` when you need full control:

```swift
let response = try await ai.generate(
    AIGenerationRequest(
        model: "model-id",
        messages: [
            AIMessage(role: .user, text: "Explain event horizons.")
        ],
        instructions: "Answer for a physics student.",
        options: AIGenerationOptions(
            temperature: 0.4,
            maxOutputTokens: 800
        )
    )
)

print(response.text)
print(response.usage?.totalTokens ?? 0)
```

## Streaming

For ordinary text streaming, GenericAI exposes a stream of `String` chunks:

```swift
let stream = try await ai.stream(
    model: "model-id",
    prompt: "Write a short story."
)

for try await text in stream {
    print(text, terminator: "")
}
```

Use the typed stream when you need tool calls, reasoning, usage events, or other event types:

```swift
let stream = try await ai.stream(
    AIGenerationRequest(
        model: "model-id",
        messages: [AIMessage(role: .user, text: "Solve this problem.")]
    )
)

for try await event in stream {
    switch event {
    case .textDelta(let text):
        print(text, terminator: "")

    case .reasoningDelta(let reasoning):
        print(reasoning)

    case .toolCallDelta(let call):
        print(call.name ?? "tool", call.argumentsFragment)

    case .usage(let usage):
        print("tokens:", usage.totalTokens)

    default:
        break
    }
}
```

## Embeddings

For one string:

```swift
let vector = try await ai.embed(
    model: "embedding-model",
    text: "GenericAI"
)
```

For multiple inputs or provider-specific embedding controls:

```swift
let response = try await ai.embed(
    AIEmbeddingRequest(
        model: "embedding-model",
        inputs: [
            .text("first document"),
            .text("second document")
        ],
        dimensions: 1024
    )
)

for embedding in response.embeddings {
    print(embedding.index, embedding.vector.count)
}
```

## Multimodal messages

Messages are made from `AIContentPart` values, so the same request model can carry text, images, audio, video, files, tool calls, and tool results.

```swift
let image = AIResource(
    location: .fileURL(URL(fileURLWithPath: "/tmp/photo.png")),
    mediaType: "image/png",
    filename: "photo.png"
)

let response = try await ai.generate(
    AIGenerationRequest(
        model: "vision-model",
        messages: [
            AIMessage(
                role: .user,
                content: [
                    .text("What is in this image?"),
                    .image(image)
                ]
            )
        ]
    )
)
```

`AIResource` can refer to in-memory data, a URL, a local file URL, or a provider-owned resource ID:

```swift
.data(data)
.url(remoteURL)
.fileURL(localURL)
.providerID("file_123")
```

Exact media support depends on the selected provider and model.

## Tools

Define tools once with a provider-neutral JSON schema:

```swift
let weather = AITool(
    name: "get_weather",
    description: "Get the current weather for a city.",
    inputSchema: [
        "type": "object",
        "properties": [
            "city": ["type": "string"]
        ],
        "required": ["city"]
    ]
)

let response = try await ai.generate(
    AIGenerationRequest(
        model: "model-id",
        messages: [
            AIMessage(role: .user, text: "What is the weather in Seoul?")
        ],
        tools: [weather],
        toolChoice: .auto
    )
)

for call in response.toolCalls {
    print(call.name)
    print(call.arguments)
}
```

GenericAI normalizes tool requests and tool results, but your application remains responsible for executing local function tools unless the provider itself owns that tool.

Return a tool result as content in a following message:

```swift
let result = AIToolResult(
    callID: call.id,
    value: ["temperature": 24, "condition": "clear"]
)

let message = AIMessage(
    role: .tool,
    content: [.toolResult(result)]
)
```

## Structured output

```swift
let response = try await ai.generate(
    AIGenerationRequest(
        model: "model-id",
        messages: [
            AIMessage(role: .user, text: "Extract the person.")
        ],
        responseFormat: .jsonSchema(
            name: "person",
            schema: [
                "type": "object",
                "properties": [
                    "name": ["type": "string"],
                    "age": ["type": "integer"]
                ],
                "required": ["name", "age"]
            ],
            strict: true
        )
    )
)
```

Structured-output behavior still depends on the provider and model.

## Token counting

Providers that expose a token-counting endpoint can use the common request type:

```swift
let count = try await ai.countTokens(
    AITokenCountRequest(
        model: "model-id",
        messages: [
            AIMessage(role: .user, text: "Hello")
        ]
    )
)

print(count.inputTokens)
```

Check support before using an optional capability:

```swift
if ai.supports(.tokenCounting) {
    // Safe to call the token-counting API exposed by this adapter.
}
```

## Usage tracking

Attach one `AIUsageLedger` to a client:

```swift
let ledger = AIUsageLedger()
let ai = AIClient.openAI(apiKey: key, usageLedger: ledger)

_ = try await ai.generate(model: "model-id", prompt: "Hello")

let usage = await ledger.snapshot()
print(usage.total.inputTokens)
print(usage.total.outputTokens)
print(usage.total.cachedInputTokens)
print(usage.total.reasoningTokens)
```

The ledger tracks normalized totals and also groups usage by provider and model. Provider-specific counters are preserved in `AIUsage.providerDetails`.

## Client-side response caching

GenericAI separates local response caching from provider-side prompt/context caching.

```swift
let cache = AIMemoryResponseCache()
let ai = AIClient.openAI(apiKey: key, responseCache: cache)

let request = AIGenerationRequest(
    model: "model-id",
    messages: [AIMessage(role: .user, text: "Explain Swift actors.")]
)

let response = try await ai.generate(
    request,
    options: AIExecutionOptions(
        cachePolicy: .use(ttl: 300)
    )
)
```

The default is `.bypass`. GenericAI does not silently cache generative responses.

Available policies are:

- `.bypass`
- `.use(ttl:)`
- `.reload(ttl:)`
- `.cacheOnly`

Implement `AIResponseCache` to use a database, filesystem cache, Redis-backed bridge, or another cache implementation.

## Model discovery

Providers that expose model listing can use:

```swift
let response = try await ai.models()

for model in response.models {
    print(model.id)
}
```

## Realtime/live sessions

The core API models bidirectional realtime sessions independently of WebSocket, WebRTC, gRPC, or another transport:

```swift
let session = try await ai.openLiveSession(
    AILiveSessionRequest(
        model: "realtime-model",
        modalities: [.text, .audio]
    )
)

try await session.send(
    .message(AIMessage(role: .user, text: "Hello"))
)

for try await event in session.events {
    if case .textDelta(let text) = event {
        print(text, terminator: "")
    }
}

await session.close()
```

The realtime abstraction is implemented in the GenericAI core, but the current built-in providers do not yet provide a realtime transport adapter.

## Batch operations

Batch requests can contain heterogeneous GenericAI requests:

```swift
let batch = AIBatchRequest(
    action: .submit,
    items: [
        AIBatchItem(
            id: "generate-1",
            request: .generation(
                AIGenerationRequest(
                    model: "model-id",
                    messages: [AIMessage(role: .user, text: "Hello")]
                )
            )
        ),
        AIBatchItem(
            id: "embed-1",
            request: .embeddings(
                AIEmbeddingRequest(
                    model: "embedding-model",
                    inputs: [.text("Hello")]
                )
            )
        )
    ]
)
```

`AIClient.batch(_:)` is available for providers that implement the `.batch` capability. The current built-in adapters do not yet implement provider batch endpoints.

## Provider-managed resources

`AIResourceRequest` is a common CRUD/action envelope for resources whose exact shape differs heavily between providers, including vector stores, fine-tuning jobs, conversations, agents, webhooks, and corpora.

```swift
let response = try await ai.resource(
    AIResourceRequest(
        capability: .vectorStores,
        resourceType: "vector-store",
        action: .create,
        payload: ["name": "docs"]
    )
)
```

An adapter decides how that resource maps to the provider's API.

## Provider-specific features

GenericAI deliberately has an escape hatch so the abstraction never becomes a lowest-common-denominator API.

```swift
let result = try await ai.invoke(
    AIExtensionRequest(
        capability: "provider-special-feature",
        operation: "run",
        model: "model-id",
        payload: [
            "special_option": true
        ]
    )
)
```

Capabilities are extensible strings, so a custom provider can advertise a feature without waiting for a GenericAI release:

```swift
let capability: AICapability = "my-new-capability"
```

## Creating a provider adapter

For a reusable adapter, implement `AIProvider`:

```swift
struct MyProvider: AIProvider {
    let id: AIProviderID = "my-provider"
    let capabilities: Set<AICapability> = [
        .generation,
        .streaming
    ]

    func perform(_ request: AIRequest) async throws -> AIResponse {
        // Convert AIRequest to the provider API,
        // execute the request, then normalize its response.
        fatalError("implement me")
    }

    func stream(
        _ request: AIRequest
    ) async throws -> AsyncThrowingStream<AIStreamEvent, Error> {
        fatalError("implement me")
    }
}

let ai = AIClient(provider: MyProvider())
```

For small integrations, use `AnyAIProvider` directly:

```swift
let provider = AnyAIProvider(
    id: "internal-ai",
    capabilities: [.generation],
    perform: { request in
        // Bridge to an internal service or SDK.
        fatalError("implement me")
    }
)

let ai = AIClient(provider: provider)
```

The provider protocol has only three transport-neutral operations:

```swift
perform(_:)
stream(_:)
openLiveSession(_:)
```

Everything else is represented by `AIRequest`, `AIResponse`, and capabilities. This keeps REST, SSE, WebSocket, WebRTC, gRPC, vendor SDKs, and local inference runtimes behind the same facade.

## Built-in adapter support

The GenericAI type system is intentionally broader than the operations currently wired into its built-in adapters.

| Feature | OpenAI | Anthropic | Gemini | Ollama | OpenAI-compatible |
| --- | --- | --- | --- | --- | --- |
| Generation | Yes | Yes | Yes | Yes | Yes |
| Streaming | Yes | Yes | Yes | Yes | Yes |
| Vision through generation | Yes | Yes | Yes | Yes | Yes* |
| Tools through generation | Yes | Yes | Yes | Yes | Yes* |
| Structured output | Yes | Yes | Yes | Yes | Yes* |
| Embeddings | Yes | No | Yes | Yes | Yes* |
| Token counting endpoint | No | Yes | Yes | No | No |
| Usage normalization | Yes | Yes | Yes | Yes | Yes* |
| Model listing | Yes | No | Yes | Yes | Yes* |
| Realtime transport | Not yet | Not yet | Not yet | Not yet | Not yet |
| Batch endpoint | Not yet | Not yet | Not yet | Not yet | Not yet |

`*` depends on what the compatible server actually implements.

Image generation/editing, speech/transcription, files, prompt-cache management, moderation, reranking, fine-tuning, vector stores, realtime, batch jobs, and similar commercial API features already have provider-neutral core request/response types or extensible resource operations, but not all of them have concrete built-in HTTP adapters yet.

## Architecture

Applications normally only keep an `AIClient`:

```text
Application
    |
    v
 AIClient
    |
    v
 AIProvider
    |
    +-- OpenAI
    +-- Anthropic
    +-- Gemini
    +-- Ollama
    +-- OpenAI-compatible server
    +-- custom provider
```

The shared layer normalizes request content, streaming events, tool calls, usage, errors, and capabilities. Provider-specific data can remain available in `providerOptions`, `metadata`, `raw`, and `AIExtensionRequest`, so unification does not require throwing provider features away.
