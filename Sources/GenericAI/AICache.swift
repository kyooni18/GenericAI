import Foundation

public struct AIRequestCacheKey: Sendable, Hashable {
    public var provider: AIProviderID
    public var request: AIRequest
    public var namespace: String?

    public init(provider: AIProviderID, request: AIRequest, namespace: String? = nil) {
        self.provider = provider
        self.request = request
        self.namespace = namespace
    }
}

public protocol AIResponseCache: Sendable {
    func value(for key: AIRequestCacheKey) async -> AIResponse?
    func insert(_ response: AIResponse, for key: AIRequestCacheKey, ttl: TimeInterval?) async
    func removeValue(for key: AIRequestCacheKey) async
    func removeAll() async
}

public actor AIMemoryResponseCache: AIResponseCache {
    private struct Entry: Sendable {
        var response: AIResponse
        var expiresAt: Date?
    }

    private var entries: [AIRequestCacheKey: Entry] = [:]

    public init() {}

    public func value(for key: AIRequestCacheKey) async -> AIResponse? {
        guard let entry = entries[key] else { return nil }
        if let expiresAt = entry.expiresAt, expiresAt <= Date() {
            entries.removeValue(forKey: key)
            return nil
        }
        return entry.response
    }

    public func insert(_ response: AIResponse, for key: AIRequestCacheKey, ttl: TimeInterval?) async {
        let expiresAt = ttl.map { Date().addingTimeInterval($0) }
        entries[key] = Entry(response: response, expiresAt: expiresAt)
    }

    public func removeValue(for key: AIRequestCacheKey) async {
        entries.removeValue(forKey: key)
    }

    public func removeAll() async {
        entries.removeAll()
    }
}

public enum AIResultCachePolicy: Sendable, Hashable {
    case bypass
    case use(ttl: TimeInterval? = nil)
    case reload(ttl: TimeInterval? = nil)
    case cacheOnly
}

public struct AIExecutionOptions: Sendable, Hashable {
    public var cachePolicy: AIResultCachePolicy
    public var cacheNamespace: String?
    public var validateCapabilities: Bool

    public init(
        cachePolicy: AIResultCachePolicy = .bypass,
        cacheNamespace: String? = nil,
        validateCapabilities: Bool = true
    ) {
        self.cachePolicy = cachePolicy
        self.cacheNamespace = cacheNamespace
        self.validateCapabilities = validateCapabilities
    }
}
