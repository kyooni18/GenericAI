# GenericAI

[English](README.md)

GenericAI는 서로 다른 AI 제공자의 API를 하나의 Swift API로 사용할 수 있게 해 주는 Swift 6 패키지야.

```swift
import GenericAI

let ai = AIClient.openAI(apiKey: key)
let text = try await ai.generate(model: "gpt-5", prompt: "Hello")
```

제공자를 바꿔도 호출 방식은 그대로 유지돼.

```swift
let ai = AIClient.anthropic(apiKey: key)
let ai = AIClient.gemini(apiKey: key)
let ai = AIClient.ollama()
let ai = AIClient.openAICompatible(baseURL: serverURL, apiKey: key)
```

일반적인 작업에는 간단한 편의 API를 쓰고, 도구 호출, 멀티모달 입력, 구조화 출력, 사용량 추적, 캐싱, 토큰 계산, 배치, 실시간 세션, 제공자 리소스, 제공자 전용 기능이 필요할 때는 타입이 지정된 저수준 API를 사용할 수 있어.

## 요구 사항

- Swift 6
- macOS 13 이상
- iOS 16 이상
- tvOS 16 이상
- watchOS 9 이상
- visionOS 1 이상

GenericAI는 Swift와 Apple 플랫폼 기본 라이브러리만 사용해. 내장 HTTP 제공자를 사용하기 위해 별도의 벤더 SDK를 설치할 필요는 없어.

## 설치

로컬 체크아웃을 사용하는 경우 `Package.swift`에 다음과 같이 추가하면 돼.

```swift
dependencies: [
    .package(path: "../GenericAI")
]
```

사용할 타깃에도 `GenericAI`를 추가해.

```swift
.target(
    name: "MyApp",
    dependencies: ["GenericAI"]
)
```

Swift 코드에서는 그대로 import하면 돼.

```swift
import GenericAI
```

## 내장 제공자

### OpenAI

```swift
let ai = AIClient.openAI(apiKey: openAIKey)
```

필요하면 엔드포인트를 직접 바꿀 수도 있어.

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

기본 엔드포인트는 `http://localhost:11434`야.

```swift
let ai = AIClient.ollama()
```

원격 Ollama 서버를 사용할 수도 있어.

```swift
let ai = AIClient.ollama(
    baseURL: URL(string: "http://192.168.1.20:11434")!
)
```

### OpenAI 호환 API

OpenAI 호환 chat-completions, embeddings, models 엔드포인트를 제공하는 서버에 사용할 수 있어.

```swift
let ai = AIClient.openAICompatible(
    baseURL: URL(string: "https://example.com/v1")!,
    apiKey: key
)
```

추가 HTTP 헤더도 지정할 수 있어.

```swift
let ai = AIClient.openAICompatible(
    baseURL: endpoint,
    apiKey: key,
    headers: ["X-Project-ID": "my-project"]
)
```

## 텍스트 생성

가장 간단한 API는 생성된 문자열만 바로 반환해.

```swift
let text = try await ai.generate(
    model: "model-id",
    prompt: "사건의 지평선을 두 문단으로 설명해줘."
)
```

사용자 프롬프트와 별개로 시스템/개발자 성격의 지시를 넣을 수도 있어.

```swift
let text = try await ai.generate(
    model: "model-id",
    prompt: "사건의 지평선을 설명해줘.",
    instructions: "간결하고 기술적으로 정확하게 답해."
)
```

세부 옵션이 필요하면 `AIGenerationRequest`를 사용하면 돼.

```swift
let response = try await ai.generate(
    AIGenerationRequest(
        model: "model-id",
        messages: [
            AIMessage(role: .user, text: "사건의 지평선을 설명해줘.")
        ],
        instructions: "물리학을 공부하는 학생을 대상으로 답해.",
        options: AIGenerationOptions(
            temperature: 0.4,
            maxOutputTokens: 800
        )
    )
)

print(response.text)
print(response.usage?.totalTokens ?? 0)
```

## 스트리밍

일반적인 텍스트 스트리밍은 `String` 청크만 받도록 간단하게 사용할 수 있어.

```swift
let stream = try await ai.stream(
    model: "model-id",
    prompt: "짧은 이야기를 써줘."
)

for try await text in stream {
    print(text, terminator: "")
}
```

도구 호출, 추론, 사용량 같은 세부 이벤트까지 필요하면 타입이 지정된 스트림을 사용하면 돼.

```swift
let stream = try await ai.stream(
    AIGenerationRequest(
        model: "model-id",
        messages: [AIMessage(role: .user, text: "이 문제를 풀어줘.")]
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

## 임베딩

문자열 하나만 임베딩할 때는 간단하게 벡터를 바로 받을 수 있어.

```swift
let vector = try await ai.embed(
    model: "embedding-model",
    text: "GenericAI"
)
```

여러 입력이나 세부 옵션이 필요하면 `AIEmbeddingRequest`를 사용해.

```swift
let response = try await ai.embed(
    AIEmbeddingRequest(
        model: "embedding-model",
        inputs: [
            .text("첫 번째 문서"),
            .text("두 번째 문서")
        ],
        dimensions: 1024
    )
)

for embedding in response.embeddings {
    print(embedding.index, embedding.vector.count)
}
```

## 멀티모달 메시지

메시지는 `AIContentPart`의 배열로 구성돼. 같은 요청 모델 안에서 텍스트, 이미지, 오디오, 비디오, 파일, 도구 호출, 도구 결과를 함께 표현할 수 있어.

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
                    .text("이 이미지에 무엇이 있어?"),
                    .image(image)
                ]
            )
        ]
    )
)
```

`AIResource`는 메모리의 데이터, 원격 URL, 로컬 파일 URL, 제공자가 관리하는 리소스 ID를 가리킬 수 있어.

```swift
.data(data)
.url(remoteURL)
.fileURL(localURL)
.providerID("file_123")
```

실제로 사용할 수 있는 미디어 종류는 제공자와 모델에 따라 달라져.

## 도구 호출

JSON Schema를 사용해 제공자와 무관한 형태로 도구를 정의할 수 있어.

```swift
let weather = AITool(
    name: "get_weather",
    description: "도시의 현재 날씨를 가져온다.",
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
            AIMessage(role: .user, text: "서울 날씨가 어때?")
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

GenericAI는 도구 요청과 결과 형식을 통일하지만, 제공자가 직접 실행하는 서버 도구가 아니라면 실제 로컬 함수 실행은 애플리케이션이 담당해.

실행 결과는 다음 메시지의 도구 결과로 전달할 수 있어.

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

## 구조화 출력

```swift
let response = try await ai.generate(
    AIGenerationRequest(
        model: "model-id",
        messages: [
            AIMessage(role: .user, text: "사람 정보를 추출해줘.")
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

구조화 출력의 실제 동작 범위는 제공자와 모델에 따라 달라질 수 있어.

## 토큰 계산

별도의 토큰 계산 엔드포인트를 제공하는 어댑터에서는 공통 요청 형식을 사용할 수 있어.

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

선택적 기능을 사용하기 전에는 capability를 확인할 수 있어.

```swift
if ai.supports(.tokenCounting) {
    // 이 어댑터가 제공하는 토큰 계산 API를 사용할 수 있어.
}
```

## 사용량 추적

`AIUsageLedger`를 클라이언트에 연결하면 돼.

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

ledger는 전체 사용량뿐 아니라 제공자와 모델별 사용량도 기록해. 제공자 고유 카운터는 `AIUsage.providerDetails`에 남겨 둘 수 있어.

## 클라이언트 응답 캐시

GenericAI에서는 로컬 응답 캐시와 제공자 측 프롬프트/컨텍스트 캐시를 서로 다른 기능으로 다뤄.

```swift
let cache = AIMemoryResponseCache()
let ai = AIClient.openAI(apiKey: key, responseCache: cache)

let request = AIGenerationRequest(
    model: "model-id",
    messages: [AIMessage(role: .user, text: "Swift actor를 설명해줘.")]
)

let response = try await ai.generate(
    request,
    options: AIExecutionOptions(
        cachePolicy: .use(ttl: 300)
    )
)
```

기본값은 `.bypass`야. 생성형 응답을 GenericAI가 임의로 캐시하지는 않아.

사용할 수 있는 정책은 다음과 같아.

- `.bypass`
- `.use(ttl:)`
- `.reload(ttl:)`
- `.cacheOnly`

`AIResponseCache`를 구현하면 데이터베이스, 파일 시스템, Redis 브리지 같은 다른 캐시도 붙일 수 있어.

## 모델 목록

모델 목록 엔드포인트가 있는 제공자에서는 다음과 같이 사용할 수 있어.

```swift
let response = try await ai.models()

for model in response.models {
    print(model.id)
}
```

## 실시간 세션

코어 API에서는 WebSocket, WebRTC, gRPC 같은 실제 전송 방식과 분리해서 양방향 실시간 세션을 표현해.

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

실시간 추상화 자체는 GenericAI 코어에 구현되어 있지만, 현재 내장 제공자에는 아직 실제 realtime 전송 어댑터가 연결되어 있지 않아.

## 배치 작업

하나의 배치에 서로 다른 종류의 GenericAI 요청을 함께 넣을 수 있어.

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

`.batch` capability를 구현한 제공자에서는 `AIClient.batch(_:)`로 실행할 수 있어. 현재 내장 어댑터에는 각 제공자의 batch 엔드포인트가 아직 연결되어 있지 않아.

## 제공자가 관리하는 리소스

`AIResourceRequest`는 제공자마다 형태가 크게 다른 리소스를 공통 CRUD/action 형식으로 감싸는 타입이야. 벡터 스토어, 파인튜닝 작업, 대화, 에이전트, 웹훅, 코퍼스 같은 기능에 사용할 수 있어.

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

실제 제공자 API의 어떤 엔드포인트와 필드에 대응되는지는 어댑터가 결정해.

## 제공자 전용 기능

GenericAI는 모든 기능을 억지로 최소 공통분모에 맞추지 않도록 별도의 확장 경로를 제공해.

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

capability 자체도 확장 가능한 문자열이라서 GenericAI 릴리스를 기다리지 않고 새로운 제공자 기능을 표현할 수 있어.

```swift
let capability: AICapability = "my-new-capability"
```

## 새 제공자 어댑터 만들기

재사용 가능한 어댑터는 `AIProvider`를 구현하면 돼.

```swift
struct MyProvider: AIProvider {
    let id: AIProviderID = "my-provider"
    let capabilities: Set<AICapability> = [
        .generation,
        .streaming
    ]

    func perform(_ request: AIRequest) async throws -> AIResponse {
        // AIRequest를 제공자 API 형식으로 변환하고,
        // 요청을 실행한 뒤 응답을 다시 GenericAI 형식으로 변환해.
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

작은 연동이라면 `AnyAIProvider`를 직접 만들 수도 있어.

```swift
let provider = AnyAIProvider(
    id: "internal-ai",
    capabilities: [.generation],
    perform: { request in
        // 내부 서비스나 SDK와 연결해.
        fatalError("implement me")
    }
)

let ai = AIClient(provider: provider)
```

제공자 프로토콜의 전송 독립적인 진입점은 세 개뿐이야.

```swift
perform(_:)
stream(_:)
openLiveSession(_:)
```

그 외 기능은 `AIRequest`, `AIResponse`, capability로 표현해. 덕분에 REST, SSE, WebSocket, WebRTC, gRPC, 벤더 SDK, 로컬 추론 런타임을 같은 facade 뒤에 둘 수 있어.

## 내장 어댑터 지원 현황

GenericAI의 타입 시스템은 현재 내장 어댑터에서 직접 연결한 엔드포인트보다 의도적으로 더 넓어.

| 기능 | OpenAI | Anthropic | Gemini | Ollama | OpenAI 호환 |
| --- | --- | --- | --- | --- | --- |
| 텍스트 생성 | 지원 | 지원 | 지원 | 지원 | 지원 |
| 스트리밍 | 지원 | 지원 | 지원 | 지원 | 지원 |
| 생성 요청 내 이미지 입력 | 지원 | 지원 | 지원 | 지원 | 서버에 따라 다름* |
| 생성 요청 내 도구 호출 | 지원 | 지원 | 지원 | 지원 | 서버에 따라 다름* |
| 구조화 출력 | 지원 | 지원 | 지원 | 지원 | 서버에 따라 다름* |
| 임베딩 | 지원 | 미지원 | 지원 | 지원 | 서버에 따라 다름* |
| 별도 토큰 계산 엔드포인트 | 미지원 | 지원 | 지원 | 미지원 | 미지원 |
| 사용량 정규화 | 지원 | 지원 | 지원 | 지원 | 서버에 따라 다름* |
| 모델 목록 | 지원 | 미지원 | 지원 | 지원 | 서버에 따라 다름* |
| 실시간 전송 | 아직 미지원 | 아직 미지원 | 아직 미지원 | 아직 미지원 | 아직 미지원 |
| 배치 엔드포인트 | 아직 미지원 | 아직 미지원 | 아직 미지원 | 아직 미지원 | 아직 미지원 |

`*` 실제 OpenAI 호환 서버가 해당 기능을 구현했는지에 따라 달라져.

이미지 생성/편집, 음성 생성/전사, 파일, 프롬프트 캐시 관리, moderation, reranking, 파인튜닝, 벡터 스토어, realtime, batch 같은 상용 AI API 기능은 제공자 중립적인 코어 요청/응답 타입이나 확장 가능한 리소스 연산으로 표현할 수 있지만, 아직 모든 기능에 대해 내장 HTTP 어댑터가 구현된 것은 아니야.

## 구조

애플리케이션에서는 보통 `AIClient` 하나만 들고 있으면 돼.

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

공통 계층은 요청 콘텐츠, 스트리밍 이벤트, 도구 호출, 사용량, 오류, capability를 정규화해. 제공자 고유 데이터는 `providerOptions`, `metadata`, `raw`, `AIExtensionRequest`에 남길 수 있어서, API를 통일하면서도 제공자 고유 기능을 버릴 필요는 없어.
