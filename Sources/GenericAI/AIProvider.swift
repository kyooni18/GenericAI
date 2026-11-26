import Foundation

/// One adapter protocol for every provider/API scheme.
///
/// A provider can translate GenericAI requests into REST, SSE, WebSocket, gRPC,
/// local model calls, AWS-style signed requests, or any other transport.
public protocol AIProvider: Sendable {
    var id: AIProviderID { get }
    var capabilities: Set<AICapability> { get }

    func perform(_ request: AIRequest) async throws -> AIResponse
    func stream(_ request: AIRequest) async throws -> AsyncThrowingStream<AIStreamEvent, Error>
    func openLiveSession(_ request: AILiveSessionRequest) async throws -> AnyAILiveSession
}

public extension AIProvider {
    func stream(_ request: AIRequest) async throws -> AsyncThrowingStream<AIStreamEvent, Error> {
        throw AIError.unsupportedCapability(.streaming, provider: id)
    }

    func openLiveSession(_ request: AILiveSessionRequest) async throws -> AnyAILiveSession {
        throw AIError.unsupportedCapability(.realtime, provider: id)
    }
}

/// Type erasure and closure-based adapter for integrating arbitrary provider SDKs.
public struct AnyAIProvider: AIProvider {
    public let id: AIProviderID
    public let capabilities: Set<AICapability>

    private let performClosure: @Sendable (AIRequest) async throws -> AIResponse
    private let streamClosure: @Sendable (AIRequest) async throws -> AsyncThrowingStream<AIStreamEvent, Error>
    private let liveClosure: @Sendable (AILiveSessionRequest) async throws -> AnyAILiveSession

    public init<P: AIProvider>(_ provider: P) {
        id = provider.id
        capabilities = provider.capabilities
        performClosure = { request in try await provider.perform(request) }
        streamClosure = { request in try await provider.stream(request) }
        liveClosure = { request in try await provider.openLiveSession(request) }
    }

    public init(
        id: AIProviderID,
        capabilities: Set<AICapability>,
        perform: @escaping @Sendable (AIRequest) async throws -> AIResponse,
        stream: (@Sendable (AIRequest) async throws -> AsyncThrowingStream<AIStreamEvent, Error>)? = nil,
        openLiveSession: (@Sendable (AILiveSessionRequest) async throws -> AnyAILiveSession)? = nil
    ) {
        self.id = id
        self.capabilities = capabilities
        performClosure = perform
        streamClosure = stream ?? { _ in
            throw AIError.unsupportedCapability(.streaming, provider: id)
        }
        liveClosure = openLiveSession ?? { _ in
            throw AIError.unsupportedCapability(.realtime, provider: id)
        }
    }

    public func perform(_ request: AIRequest) async throws -> AIResponse {
        try await performClosure(request)
    }

    public func stream(_ request: AIRequest) async throws -> AsyncThrowingStream<AIStreamEvent, Error> {
        try await streamClosure(request)
    }

    public func openLiveSession(_ request: AILiveSessionRequest) async throws -> AnyAILiveSession {
        try await liveClosure(request)
    }
}

/// Type-erased bidirectional realtime session. Providers may back this with WebSockets,
/// WebRTC, gRPC, local audio pipelines, or another live transport.
public struct AnyAILiveSession: Sendable {
    private let sendClosure: @Sendable (AILiveInputEvent) async throws -> Void
    private let eventsClosure: @Sendable () -> AsyncThrowingStream<AILiveEvent, Error>
    private let closeClosure: @Sendable () async -> Void

    public init(
        send: @escaping @Sendable (AILiveInputEvent) async throws -> Void,
        events: @escaping @Sendable () -> AsyncThrowingStream<AILiveEvent, Error>,
        close: @escaping @Sendable () async -> Void
    ) {
        sendClosure = send
        eventsClosure = events
        closeClosure = close
    }

    public func send(_ event: AILiveInputEvent) async throws {
        try await sendClosure(event)
    }

    public var events: AsyncThrowingStream<AILiveEvent, Error> {
        eventsClosure()
    }

    public func close() async {
        await closeClosure()
    }
}
