import Foundation

public struct AIUsageRecord: Sendable, Hashable {
    public var id: UUID
    public var timestamp: Date
    public var provider: AIProviderID
    public var model: AIModelID?
    public var requestID: String?
    public var usage: AIUsage

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        provider: AIProviderID,
        model: AIModelID? = nil,
        requestID: String? = nil,
        usage: AIUsage
    ) {
        self.id = id
        self.timestamp = timestamp
        self.provider = provider
        self.model = model
        self.requestID = requestID
        self.usage = usage
    }
}

public struct AIUsageBucket: Sendable, Hashable {
    public var provider: AIProviderID
    public var model: AIModelID?

    public init(provider: AIProviderID, model: AIModelID?) {
        self.provider = provider
        self.model = model
    }
}

public struct AIUsageSnapshot: Sendable {
    public var total: AIUsage
    public var byProviderAndModel: [AIUsageBucket: AIUsage]
    public var records: [AIUsageRecord]

    public init(total: AIUsage, byProviderAndModel: [AIUsageBucket: AIUsage], records: [AIUsageRecord]) {
        self.total = total
        self.byProviderAndModel = byProviderAndModel
        self.records = records
    }
}

public actor AIUsageLedger {
    private var records: [AIUsageRecord] = []

    public init() {}

    public func record(
        provider: AIProviderID,
        model: AIModelID? = nil,
        requestID: String? = nil,
        usage: AIUsage
    ) {
        records.append(
            AIUsageRecord(
                provider: provider,
                model: model,
                requestID: requestID,
                usage: usage
            )
        )
    }

    public func snapshot() -> AIUsageSnapshot {
        var total = AIUsage()
        var buckets: [AIUsageBucket: AIUsage] = [:]

        for record in records {
            total = total + record.usage
            let bucket = AIUsageBucket(provider: record.provider, model: record.model)
            buckets[bucket] = (buckets[bucket] ?? AIUsage()) + record.usage
        }

        return AIUsageSnapshot(total: total, byProviderAndModel: buckets, records: records)
    }

    public func reset() {
        records.removeAll()
    }
}
