import Foundation

public struct AIProviderID: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
}

public struct AIModelID: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }
}

/// Extensible feature identifier. Providers can advertise custom capabilities without waiting for a library release.
public struct AICapability: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public var description: String { rawValue }

    public static let generation: Self = "generation"
    public static let streaming: Self = "streaming"
    public static let vision: Self = "vision"
    public static let imageGeneration: Self = "image-generation"
    public static let imageEditing: Self = "image-editing"
    public static let audioInput: Self = "audio-input"
    public static let speech: Self = "speech"
    public static let transcription: Self = "transcription"
    public static let video: Self = "video"
    public static let files: Self = "files"
    public static let tools: Self = "tools"
    public static let structuredOutput: Self = "structured-output"
    public static let realtime: Self = "realtime"
    public static let embeddings: Self = "embeddings"
    public static let tokenCounting: Self = "token-counting"
    public static let usage: Self = "usage"
    public static let promptCaching: Self = "prompt-caching"
    public static let batch: Self = "batch"
    public static let moderation: Self = "moderation"
    public static let reranking: Self = "reranking"
    public static let fineTuning: Self = "fine-tuning"
    public static let vectorStores: Self = "vector-stores"
    public static let webSearch: Self = "web-search"
    public static let fileSearch: Self = "file-search"
    public static let codeExecution: Self = "code-execution"
    public static let computerUse: Self = "computer-use"
    public static let background: Self = "background"
    public static let webhooks: Self = "webhooks"
    public static let conversations: Self = "conversations"
    public static let agents: Self = "agents"
    public static let models: Self = "models"
}

public struct AIRole: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public static let system: Self = "system"
    public static let developer: Self = "developer"
    public static let user: Self = "user"
    public static let assistant: Self = "assistant"
    public static let tool: Self = "tool"
}

public struct AIModality: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public static let text: Self = "text"
    public static let image: Self = "image"
    public static let audio: Self = "audio"
    public static let video: Self = "video"
}

public enum AIResourceLocation: Sendable, Hashable {
    case data(Data)
    case url(URL)
    case fileURL(URL)
    case providerID(String)
}

public struct AIResource: Sendable, Hashable {
    public var location: AIResourceLocation
    public var mediaType: String?
    public var filename: String?
    public var metadata: [String: AIValue]

    public init(
        location: AIResourceLocation,
        mediaType: String? = nil,
        filename: String? = nil,
        metadata: [String: AIValue] = [:]
    ) {
        self.location = location
        self.mediaType = mediaType
        self.filename = filename
        self.metadata = metadata
    }
}

public struct AITool: Sendable, Hashable {
    public var kind: String
    public var name: String
    public var description: String?
    public var inputSchema: AIValue
    public var strict: Bool?
    public var configuration: [String: AIValue]

    public init(
        kind: String = "function",
        name: String,
        description: String? = nil,
        inputSchema: AIValue = .object([:]),
        strict: Bool? = nil,
        configuration: [String: AIValue] = [:]
    ) {
        self.kind = kind
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.strict = strict
        self.configuration = configuration
    }
}

public enum AIToolChoice: Sendable, Hashable {
    case auto
    case none
    case required
    case named(String)
    case custom(AIValue)
}

public struct AIToolCall: Sendable, Hashable {
    public var id: String
    public var name: String
    public var arguments: AIValue
    public var kind: String

    public init(id: String, name: String, arguments: AIValue, kind: String = "function") {
        self.id = id
        self.name = name
        self.arguments = arguments
        self.kind = kind
    }
}

public struct AIToolResult: Sendable, Hashable {
    public var callID: String
    public var value: AIValue
    public var isError: Bool

    public init(callID: String, value: AIValue, isError: Bool = false) {
        self.callID = callID
        self.value = value
        self.isError = isError
    }
}

public enum AIContentPart: Sendable, Hashable {
    case text(String)
    case image(AIResource)
    case audio(AIResource)
    case video(AIResource)
    case file(AIResource)
    case toolCall(AIToolCall)
    case toolResult(AIToolResult)
    case reasoning(String)
    case refusal(String)
    case json(AIValue)
    case custom(type: String, payload: AIValue)
}

public struct AIMessage: Sendable, Hashable {
    public var role: AIRole
    public var content: [AIContentPart]
    public var name: String?
    public var metadata: [String: AIValue]

    public init(
        role: AIRole,
        content: [AIContentPart],
        name: String? = nil,
        metadata: [String: AIValue] = [:]
    ) {
        self.role = role
        self.content = content
        self.name = name
        self.metadata = metadata
    }

    public init(role: AIRole, text: String) {
        self.init(role: role, content: [.text(text)])
    }
}

public enum AIResponseFormat: Sendable, Hashable {
    case text
    case jsonObject
    case jsonSchema(name: String, schema: AIValue, strict: Bool)
    case custom(AIValue)
}

public struct AIGenerationOptions: Sendable, Hashable {
    public var temperature: Double?
    public var topP: Double?
    public var topK: Int?
    public var maxOutputTokens: Int?
    public var seed: Int?
    public var stop: [String]
    public var frequencyPenalty: Double?
    public var presencePenalty: Double?
    public var reasoningEffort: String?
    public var candidateCount: Int?
    public var parallelToolCalls: Bool?
    public var background: Bool?
    public var store: Bool?
    public var serviceTier: String?
    public var user: String?
    public var providerOptions: [String: AIValue]

    public init(
        temperature: Double? = nil,
        topP: Double? = nil,
        topK: Int? = nil,
        maxOutputTokens: Int? = nil,
        seed: Int? = nil,
        stop: [String] = [],
        frequencyPenalty: Double? = nil,
        presencePenalty: Double? = nil,
        reasoningEffort: String? = nil,
        candidateCount: Int? = nil,
        parallelToolCalls: Bool? = nil,
        background: Bool? = nil,
        store: Bool? = nil,
        serviceTier: String? = nil,
        user: String? = nil,
        providerOptions: [String: AIValue] = [:]
    ) {
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.maxOutputTokens = maxOutputTokens
        self.seed = seed
        self.stop = stop
        self.frequencyPenalty = frequencyPenalty
        self.presencePenalty = presencePenalty
        self.reasoningEffort = reasoningEffort
        self.candidateCount = candidateCount
        self.parallelToolCalls = parallelToolCalls
        self.background = background
        self.store = store
        self.serviceTier = serviceTier
        self.user = user
        self.providerOptions = providerOptions
    }
}

public struct AIGenerationRequest: Sendable, Hashable {
    public var model: AIModelID
    public var messages: [AIMessage]
    public var instructions: String?
    public var tools: [AITool]
    public var toolChoice: AIToolChoice?
    public var responseFormat: AIResponseFormat?
    public var options: AIGenerationOptions
    public var metadata: [String: AIValue]

    public init(
        model: AIModelID,
        messages: [AIMessage],
        instructions: String? = nil,
        tools: [AITool] = [],
        toolChoice: AIToolChoice? = nil,
        responseFormat: AIResponseFormat? = nil,
        options: AIGenerationOptions = .init(),
        metadata: [String: AIValue] = [:]
    ) {
        self.model = model
        self.messages = messages
        self.instructions = instructions
        self.tools = tools
        self.toolChoice = toolChoice
        self.responseFormat = responseFormat
        self.options = options
        self.metadata = metadata
    }
}

public struct AIUsage: Sendable, Hashable {
    public var inputTokens: Int64
    public var outputTokens: Int64
    public var cachedInputTokens: Int64
    public var cacheWriteInputTokens: Int64
    public var reasoningTokens: Int64
    public var audioInputTokens: Int64
    public var audioOutputTokens: Int64
    public var providerDetails: [String: Int64]

    public init(
        inputTokens: Int64 = 0,
        outputTokens: Int64 = 0,
        cachedInputTokens: Int64 = 0,
        cacheWriteInputTokens: Int64 = 0,
        reasoningTokens: Int64 = 0,
        audioInputTokens: Int64 = 0,
        audioOutputTokens: Int64 = 0,
        providerDetails: [String: Int64] = [:]
    ) {
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cachedInputTokens = cachedInputTokens
        self.cacheWriteInputTokens = cacheWriteInputTokens
        self.reasoningTokens = reasoningTokens
        self.audioInputTokens = audioInputTokens
        self.audioOutputTokens = audioOutputTokens
        self.providerDetails = providerDetails
    }

    public var totalTokens: Int64 { inputTokens + outputTokens }

    public static func + (lhs: AIUsage, rhs: AIUsage) -> AIUsage {
        var details = lhs.providerDetails
        for (key, value) in rhs.providerDetails {
            details[key, default: 0] += value
        }

        return AIUsage(
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens,
            cachedInputTokens: lhs.cachedInputTokens + rhs.cachedInputTokens,
            cacheWriteInputTokens: lhs.cacheWriteInputTokens + rhs.cacheWriteInputTokens,
            reasoningTokens: lhs.reasoningTokens + rhs.reasoningTokens,
            audioInputTokens: lhs.audioInputTokens + rhs.audioInputTokens,
            audioOutputTokens: lhs.audioOutputTokens + rhs.audioOutputTokens,
            providerDetails: details
        )
    }
}

public struct AIGenerationResponse: Sendable, Hashable {
    public var id: String?
    public var model: AIModelID?
    public var content: [AIContentPart]
    public var finishReason: String?
    public var usage: AIUsage?
    public var metadata: [String: AIValue]
    public var raw: AIValue?

    public init(
        id: String? = nil,
        model: AIModelID? = nil,
        content: [AIContentPart],
        finishReason: String? = nil,
        usage: AIUsage? = nil,
        metadata: [String: AIValue] = [:],
        raw: AIValue? = nil
    ) {
        self.id = id
        self.model = model
        self.content = content
        self.finishReason = finishReason
        self.usage = usage
        self.metadata = metadata
        self.raw = raw
    }

    public var text: String {
        content.compactMap {
            if case .text(let text) = $0 { return text }
            return nil
        }.joined()
    }

    public var toolCalls: [AIToolCall] {
        content.compactMap {
            if case .toolCall(let call) = $0 { return call }
            return nil
        }
    }
}

public enum AIEmbeddingInput: Sendable, Hashable {
    case text(String)
    case content([AIContentPart])
    case tokens([Int])
}

public struct AIEmbeddingRequest: Sendable, Hashable {
    public var model: AIModelID
    public var inputs: [AIEmbeddingInput]
    public var dimensions: Int?
    public var task: String?
    public var providerOptions: [String: AIValue]

    public init(
        model: AIModelID,
        inputs: [AIEmbeddingInput],
        dimensions: Int? = nil,
        task: String? = nil,
        providerOptions: [String: AIValue] = [:]
    ) {
        self.model = model
        self.inputs = inputs
        self.dimensions = dimensions
        self.task = task
        self.providerOptions = providerOptions
    }
}

public struct AIEmbedding: Sendable, Hashable {
    public var index: Int
    public var vector: [Double]
    public var metadata: [String: AIValue]

    public init(index: Int, vector: [Double], metadata: [String: AIValue] = [:]) {
        self.index = index
        self.vector = vector
        self.metadata = metadata
    }
}

public struct AIEmbeddingResponse: Sendable, Hashable {
    public var model: AIModelID?
    public var embeddings: [AIEmbedding]
    public var usage: AIUsage?
    public var raw: AIValue?

    public init(model: AIModelID? = nil, embeddings: [AIEmbedding], usage: AIUsage? = nil, raw: AIValue? = nil) {
        self.model = model
        self.embeddings = embeddings
        self.usage = usage
        self.raw = raw
    }
}

public struct AIImageOperation: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public static let generate: Self = "generate"
    public static let edit: Self = "edit"
    public static let variation: Self = "variation"
}

public struct AIImageRequest: Sendable, Hashable {
    public var operation: AIImageOperation
    public var model: AIModelID
    public var prompt: String?
    public var inputs: [AIResource]
    public var mask: AIResource?
    public var count: Int?
    public var size: String?
    public var quality: String?
    public var format: String?
    public var providerOptions: [String: AIValue]

    public init(
        operation: AIImageOperation = .generate,
        model: AIModelID,
        prompt: String? = nil,
        inputs: [AIResource] = [],
        mask: AIResource? = nil,
        count: Int? = nil,
        size: String? = nil,
        quality: String? = nil,
        format: String? = nil,
        providerOptions: [String: AIValue] = [:]
    ) {
        self.operation = operation
        self.model = model
        self.prompt = prompt
        self.inputs = inputs
        self.mask = mask
        self.count = count
        self.size = size
        self.quality = quality
        self.format = format
        self.providerOptions = providerOptions
    }
}

public struct AIImageArtifact: Sendable, Hashable {
    public var resource: AIResource
    public var revisedPrompt: String?
    public var metadata: [String: AIValue]

    public init(resource: AIResource, revisedPrompt: String? = nil, metadata: [String: AIValue] = [:]) {
        self.resource = resource
        self.revisedPrompt = revisedPrompt
        self.metadata = metadata
    }
}

public struct AIImageResponse: Sendable, Hashable {
    public var images: [AIImageArtifact]
    public var usage: AIUsage?
    public var raw: AIValue?

    public init(images: [AIImageArtifact], usage: AIUsage? = nil, raw: AIValue? = nil) {
        self.images = images
        self.usage = usage
        self.raw = raw
    }
}

public struct AIAudioOperation: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public static let speech: Self = "speech"
    public static let transcription: Self = "transcription"
    public static let translation: Self = "translation"
}

public struct AIAudioRequest: Sendable, Hashable {
    public var operation: AIAudioOperation
    public var model: AIModelID
    public var text: String?
    public var input: AIResource?
    public var voice: String?
    public var language: String?
    public var format: String?
    public var providerOptions: [String: AIValue]

    public init(
        operation: AIAudioOperation,
        model: AIModelID,
        text: String? = nil,
        input: AIResource? = nil,
        voice: String? = nil,
        language: String? = nil,
        format: String? = nil,
        providerOptions: [String: AIValue] = [:]
    ) {
        self.operation = operation
        self.model = model
        self.text = text
        self.input = input
        self.voice = voice
        self.language = language
        self.format = format
        self.providerOptions = providerOptions
    }
}

public struct AIAudioResponse: Sendable, Hashable {
    public var text: String?
    public var audio: AIResource?
    public var segments: [AIValue]
    public var usage: AIUsage?
    public var raw: AIValue?

    public init(
        text: String? = nil,
        audio: AIResource? = nil,
        segments: [AIValue] = [],
        usage: AIUsage? = nil,
        raw: AIValue? = nil
    ) {
        self.text = text
        self.audio = audio
        self.segments = segments
        self.usage = usage
        self.raw = raw
    }
}

public struct AIFileAction: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public static let upload: Self = "upload"
    public static let retrieve: Self = "retrieve"
    public static let list: Self = "list"
    public static let delete: Self = "delete"
    public static let download: Self = "download"
}

public struct AIFileRequest: Sendable, Hashable {
    public var action: AIFileAction
    public var file: AIResource?
    public var fileID: String?
    public var purpose: String?
    public var providerOptions: [String: AIValue]

    public init(
        action: AIFileAction,
        file: AIResource? = nil,
        fileID: String? = nil,
        purpose: String? = nil,
        providerOptions: [String: AIValue] = [:]
    ) {
        self.action = action
        self.file = file
        self.fileID = fileID
        self.purpose = purpose
        self.providerOptions = providerOptions
    }
}

public struct AIFileInfo: Sendable, Hashable {
    public var id: String
    public var filename: String?
    public var bytes: Int64?
    public var purpose: String?
    public var status: String?
    public var metadata: [String: AIValue]

    public init(
        id: String,
        filename: String? = nil,
        bytes: Int64? = nil,
        purpose: String? = nil,
        status: String? = nil,
        metadata: [String: AIValue] = [:]
    ) {
        self.id = id
        self.filename = filename
        self.bytes = bytes
        self.purpose = purpose
        self.status = status
        self.metadata = metadata
    }
}

public struct AIFileResponse: Sendable, Hashable {
    public var files: [AIFileInfo]
    public var data: Data?
    public var deleted: Bool?
    public var raw: AIValue?

    public init(files: [AIFileInfo] = [], data: Data? = nil, deleted: Bool? = nil, raw: AIValue? = nil) {
        self.files = files
        self.data = data
        self.deleted = deleted
        self.raw = raw
    }
}

public struct AITokenCountRequest: Sendable, Hashable {
    public var model: AIModelID
    public var messages: [AIMessage]
    public var tools: [AITool]
    public var providerOptions: [String: AIValue]

    public init(
        model: AIModelID,
        messages: [AIMessage],
        tools: [AITool] = [],
        providerOptions: [String: AIValue] = [:]
    ) {
        self.model = model
        self.messages = messages
        self.tools = tools
        self.providerOptions = providerOptions
    }
}

public struct AITokenCountResponse: Sendable, Hashable {
    public var inputTokens: Int64
    public var details: [String: Int64]
    public var raw: AIValue?

    public init(inputTokens: Int64, details: [String: Int64] = [:], raw: AIValue? = nil) {
        self.inputTokens = inputTokens
        self.details = details
        self.raw = raw
    }
}

public struct AIPromptCacheAction: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public static let create: Self = "create"
    public static let retrieve: Self = "retrieve"
    public static let list: Self = "list"
    public static let delete: Self = "delete"
}

public struct AIPromptCacheRequest: Sendable, Hashable {
    public var action: AIPromptCacheAction
    public var model: AIModelID?
    public var cacheID: String?
    public var content: [AIContentPart]
    public var ttl: TimeInterval?
    public var providerOptions: [String: AIValue]

    public init(
        action: AIPromptCacheAction,
        model: AIModelID? = nil,
        cacheID: String? = nil,
        content: [AIContentPart] = [],
        ttl: TimeInterval? = nil,
        providerOptions: [String: AIValue] = [:]
    ) {
        self.action = action
        self.model = model
        self.cacheID = cacheID
        self.content = content
        self.ttl = ttl
        self.providerOptions = providerOptions
    }
}

public struct AIPromptCacheInfo: Sendable, Hashable {
    public var id: String
    public var model: AIModelID?
    public var expiresAt: Date?
    public var metadata: [String: AIValue]

    public init(id: String, model: AIModelID? = nil, expiresAt: Date? = nil, metadata: [String: AIValue] = [:]) {
        self.id = id
        self.model = model
        self.expiresAt = expiresAt
        self.metadata = metadata
    }
}

public struct AIPromptCacheResponse: Sendable, Hashable {
    public var caches: [AIPromptCacheInfo]
    public var deleted: Bool?
    public var raw: AIValue?

    public init(caches: [AIPromptCacheInfo] = [], deleted: Bool? = nil, raw: AIValue? = nil) {
        self.caches = caches
        self.deleted = deleted
        self.raw = raw
    }
}

public struct AIModerationRequest: Sendable, Hashable {
    public var model: AIModelID?
    public var input: [AIContentPart]
    public var providerOptions: [String: AIValue]

    public init(model: AIModelID? = nil, input: [AIContentPart], providerOptions: [String: AIValue] = [:]) {
        self.model = model
        self.input = input
        self.providerOptions = providerOptions
    }
}

public struct AIModerationResponse: Sendable, Hashable {
    public var flagged: Bool
    public var categories: [String: Double]
    public var raw: AIValue?

    public init(flagged: Bool, categories: [String: Double] = [:], raw: AIValue? = nil) {
        self.flagged = flagged
        self.categories = categories
        self.raw = raw
    }
}

public struct AIRerankRequest: Sendable, Hashable {
    public var model: AIModelID
    public var query: String
    public var documents: [String]
    public var topN: Int?
    public var providerOptions: [String: AIValue]

    public init(
        model: AIModelID,
        query: String,
        documents: [String],
        topN: Int? = nil,
        providerOptions: [String: AIValue] = [:]
    ) {
        self.model = model
        self.query = query
        self.documents = documents
        self.topN = topN
        self.providerOptions = providerOptions
    }
}

public struct AIRerankResult: Sendable, Hashable {
    public var index: Int
    public var score: Double
    public var document: String?

    public init(index: Int, score: Double, document: String? = nil) {
        self.index = index
        self.score = score
        self.document = document
    }
}

public struct AIRerankResponse: Sendable, Hashable {
    public var results: [AIRerankResult]
    public var usage: AIUsage?
    public var raw: AIValue?

    public init(results: [AIRerankResult], usage: AIUsage? = nil, raw: AIValue? = nil) {
        self.results = results
        self.usage = usage
        self.raw = raw
    }
}

public struct AIResourceAction: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public static let create: Self = "create"
    public static let retrieve: Self = "retrieve"
    public static let list: Self = "list"
    public static let update: Self = "update"
    public static let delete: Self = "delete"
    public static let cancel: Self = "cancel"
}

/// Generic CRUD/action request for provider-managed resources such as vector stores,
/// fine-tuning jobs, conversations, agents, webhooks, corpora, or future resources.
public struct AIResourceRequest: Sendable, Hashable {
    public var capability: AICapability
    public var resourceType: String
    public var action: AIResourceAction
    public var id: String?
    public var payload: AIValue
    public var providerOptions: [String: AIValue]

    public init(
        capability: AICapability,
        resourceType: String,
        action: AIResourceAction,
        id: String? = nil,
        payload: AIValue = .object([:]),
        providerOptions: [String: AIValue] = [:]
    ) {
        self.capability = capability
        self.resourceType = resourceType
        self.action = action
        self.id = id
        self.payload = payload
        self.providerOptions = providerOptions
    }
}

public struct AIResourceResponse: Sendable, Hashable {
    public var items: [AIValue]
    public var raw: AIValue?

    public init(items: [AIValue] = [], raw: AIValue? = nil) {
        self.items = items
        self.raw = raw
    }
}

public struct AIModelRequest: Sendable, Hashable {
    public var id: AIModelID?
    public var providerOptions: [String: AIValue]

    public init(id: AIModelID? = nil, providerOptions: [String: AIValue] = [:]) {
        self.id = id
        self.providerOptions = providerOptions
    }
}

public struct AIModelInfo: Sendable, Hashable {
    public var id: AIModelID
    public var name: String?
    public var capabilities: Set<AICapability>
    public var contextWindow: Int?
    public var maxOutputTokens: Int?
    public var metadata: [String: AIValue]

    public init(
        id: AIModelID,
        name: String? = nil,
        capabilities: Set<AICapability> = [],
        contextWindow: Int? = nil,
        maxOutputTokens: Int? = nil,
        metadata: [String: AIValue] = [:]
    ) {
        self.id = id
        self.name = name
        self.capabilities = capabilities
        self.contextWindow = contextWindow
        self.maxOutputTokens = maxOutputTokens
        self.metadata = metadata
    }
}

public struct AIModelResponse: Sendable, Hashable {
    public var models: [AIModelInfo]
    public var raw: AIValue?

    public init(models: [AIModelInfo], raw: AIValue? = nil) {
        self.models = models
        self.raw = raw
    }
}

public struct AIExtensionRequest: Sendable, Hashable {
    public var capability: AICapability
    public var operation: String
    public var model: AIModelID?
    public var payload: AIValue
    public var metadata: [String: AIValue]

    public init(
        capability: AICapability,
        operation: String,
        model: AIModelID? = nil,
        payload: AIValue = .object([:]),
        metadata: [String: AIValue] = [:]
    ) {
        self.capability = capability
        self.operation = operation
        self.model = model
        self.payload = payload
        self.metadata = metadata
    }
}

public struct AIExtensionResponse: Sendable, Hashable {
    public var payload: AIValue
    public var usage: AIUsage?

    public init(payload: AIValue, usage: AIUsage? = nil) {
        self.payload = payload
        self.usage = usage
    }
}

public struct AIBatchAction: RawRepresentable, Sendable, Hashable, Codable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }
    public static let submit: Self = "submit"
    public static let status: Self = "status"
    public static let cancel: Self = "cancel"
    public static let results: Self = "results"
}

public struct AIBatchItem: Sendable, Hashable {
    public var id: String
    public var request: AIRequest

    public init(id: String, request: AIRequest) {
        self.id = id
        self.request = request
    }
}

public struct AIBatchRequest: Sendable, Hashable {
    public var action: AIBatchAction
    public var jobID: String?
    public var items: [AIBatchItem]
    public var completionWindow: TimeInterval?
    public var providerOptions: [String: AIValue]

    public init(
        action: AIBatchAction,
        jobID: String? = nil,
        items: [AIBatchItem] = [],
        completionWindow: TimeInterval? = nil,
        providerOptions: [String: AIValue] = [:]
    ) {
        self.action = action
        self.jobID = jobID
        self.items = items
        self.completionWindow = completionWindow
        self.providerOptions = providerOptions
    }
}

public struct AIBatchResultItem: Sendable, Hashable {
    public var id: String
    public var response: AIResponse?
    public var error: AIProviderError?

    public init(id: String, response: AIResponse? = nil, error: AIProviderError? = nil) {
        self.id = id
        self.response = response
        self.error = error
    }
}

public struct AIBatchResponse: Sendable, Hashable {
    public var jobID: String
    public var status: String
    public var results: [AIBatchResultItem]
    public var metadata: [String: AIValue]
    public var raw: AIValue?

    public init(
        jobID: String,
        status: String,
        results: [AIBatchResultItem] = [],
        metadata: [String: AIValue] = [:],
        raw: AIValue? = nil
    ) {
        self.jobID = jobID
        self.status = status
        self.results = results
        self.metadata = metadata
        self.raw = raw
    }
}

public indirect enum AIRequest: Sendable, Hashable {
    case generation(AIGenerationRequest)
    case embeddings(AIEmbeddingRequest)
    case image(AIImageRequest)
    case audio(AIAudioRequest)
    case file(AIFileRequest)
    case tokenCount(AITokenCountRequest)
    case promptCache(AIPromptCacheRequest)
    case moderation(AIModerationRequest)
    case rerank(AIRerankRequest)
    case resource(AIResourceRequest)
    case batch(AIBatchRequest)
    case models(AIModelRequest)
    case `extension`(AIExtensionRequest)

    public var requiredCapability: AICapability {
        switch self {
        case .generation:
            .generation
        case .embeddings:
            .embeddings
        case .image(let request):
            request.operation == .edit ? .imageEditing : .imageGeneration
        case .audio(let request):
            request.operation == .speech ? .speech : .transcription
        case .file:
            .files
        case .tokenCount:
            .tokenCounting
        case .promptCache:
            .promptCaching
        case .moderation:
            .moderation
        case .rerank:
            .reranking
        case .resource(let request):
            request.capability
        case .batch:
            .batch
        case .models:
            .models
        case .extension(let request):
            request.capability
        }
    }

    public var model: AIModelID? {
        switch self {
        case .generation(let request): request.model
        case .embeddings(let request): request.model
        case .image(let request): request.model
        case .audio(let request): request.model
        case .tokenCount(let request): request.model
        case .promptCache(let request): request.model
        case .moderation(let request): request.model
        case .rerank(let request): request.model
        case .extension(let request): request.model
        case .file, .resource, .batch, .models: nil
        }
    }
}

public indirect enum AIResponse: Sendable, Hashable {
    case generation(AIGenerationResponse)
    case embeddings(AIEmbeddingResponse)
    case image(AIImageResponse)
    case audio(AIAudioResponse)
    case file(AIFileResponse)
    case tokenCount(AITokenCountResponse)
    case promptCache(AIPromptCacheResponse)
    case moderation(AIModerationResponse)
    case rerank(AIRerankResponse)
    case resource(AIResourceResponse)
    case batch(AIBatchResponse)
    case models(AIModelResponse)
    case `extension`(AIExtensionResponse)

    public var usage: AIUsage? {
        switch self {
        case .generation(let response): response.usage
        case .embeddings(let response): response.usage
        case .image(let response): response.usage
        case .audio(let response): response.usage
        case .rerank(let response): response.usage
        case .extension(let response): response.usage
        case .file, .tokenCount, .promptCache, .moderation, .resource, .batch, .models: nil
        }
    }
}

public struct AIResponseMetadata: Sendable, Hashable {
    public var id: String?
    public var model: AIModelID?
    public var metadata: [String: AIValue]

    public init(id: String? = nil, model: AIModelID? = nil, metadata: [String: AIValue] = [:]) {
        self.id = id
        self.model = model
        self.metadata = metadata
    }
}

public struct AIToolCallDelta: Sendable, Hashable {
    public var id: String?
    public var name: String?
    public var argumentsFragment: String
    public var index: Int?

    public init(id: String? = nil, name: String? = nil, argumentsFragment: String, index: Int? = nil) {
        self.id = id
        self.name = name
        self.argumentsFragment = argumentsFragment
        self.index = index
    }
}

public enum AIStreamEvent: Sendable, Hashable {
    case started(AIResponseMetadata)
    case textDelta(String)
    case reasoningDelta(String)
    case audioDelta(Data)
    case imageDelta(Data)
    case toolCallDelta(AIToolCallDelta)
    case content(AIContentPart)
    case usage(AIUsage)
    case completed(AIResponse)
    case providerError(AIProviderError)
    case custom(type: String, payload: AIValue)
}

public struct AILiveSessionRequest: Sendable, Hashable {
    public var model: AIModelID
    public var modalities: Set<AIModality>
    public var instructions: String?
    public var voice: String?
    public var tools: [AITool]
    public var responseFormat: AIResponseFormat?
    public var providerOptions: [String: AIValue]

    public init(
        model: AIModelID,
        modalities: Set<AIModality> = [.text, .audio],
        instructions: String? = nil,
        voice: String? = nil,
        tools: [AITool] = [],
        responseFormat: AIResponseFormat? = nil,
        providerOptions: [String: AIValue] = [:]
    ) {
        self.model = model
        self.modalities = modalities
        self.instructions = instructions
        self.voice = voice
        self.tools = tools
        self.responseFormat = responseFormat
        self.providerOptions = providerOptions
    }
}

public enum AILiveInputEvent: Sendable, Hashable {
    case content(AIContentPart)
    case message(AIMessage)
    case toolResult(AIToolResult)
    case commit
    case cancel
    case configure(AIValue)
    case custom(type: String, payload: AIValue)
}

public enum AILiveEvent: Sendable, Hashable {
    case connected(AIResponseMetadata)
    case content(AIContentPart)
    case textDelta(String)
    case audioDelta(Data)
    case transcriptDelta(String)
    case toolCallDelta(AIToolCallDelta)
    case usage(AIUsage)
    case completed(AIResponseMetadata)
    case providerError(AIProviderError)
    case custom(type: String, payload: AIValue)
}

public struct AIProviderError: Error, Sendable, Hashable, CustomStringConvertible {
    public var code: String?
    public var message: String
    public var statusCode: Int?
    public var retryAfter: TimeInterval?
    public var details: AIValue?

    public init(
        code: String? = nil,
        message: String,
        statusCode: Int? = nil,
        retryAfter: TimeInterval? = nil,
        details: AIValue? = nil
    ) {
        self.code = code
        self.message = message
        self.statusCode = statusCode
        self.retryAfter = retryAfter
        self.details = details
    }

    public var description: String { message }
}

public enum AIError: Error, Sendable, Equatable, CustomStringConvertible {
    case unsupportedCapability(AICapability, provider: AIProviderID)
    case unexpectedResponse(expected: String, actual: String)
    case cacheUnavailable
    case cacheMiss
    case invalidRequest(String)

    public var description: String {
        switch self {
        case .unsupportedCapability(let capability, let provider):
            "Provider \(provider) does not support \(capability)."
        case .unexpectedResponse(let expected, let actual):
            "Expected \(expected) response, received \(actual)."
        case .cacheUnavailable:
            "No response cache is configured."
        case .cacheMiss:
            "The requested response was not present in the cache."
        case .invalidRequest(let message):
            message
        }
    }
}
