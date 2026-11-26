import Foundation

/// Prices in US dollars per 1M tokens.
public struct ModelPricing: Sendable, Hashable {
    public var input: Double
    public var output: Double
    public var cachedInput: Double
    public var cacheWrite: Double

    public init(input: Double, output: Double, cachedInput: Double? = nil, cacheWrite: Double? = nil) {
        self.input = input
        self.output = output
        self.cachedInput = cachedInput ?? input
        self.cacheWrite = cacheWrite ?? input
    }

    /// Dollar cost of `usage` at these prices.
    public func cost(_ usage: Usage) -> Double {
        (Double(usage.uncachedInputTokens) * input
            + Double(usage.cachedInputTokens) * cachedInput
            + Double(usage.cacheWriteTokens) * cacheWrite
            + Double(usage.outputTokens) * output) / 1_000_000
    }
}

/// Accumulates usage across calls, in total and per model. Share one between `LLM`s.
///
/// ```swift
/// let tracker = UsageTracker()
/// var llm = LLM(.anthropic(), model: "claude-opus-5-5")
/// llm.tracker = tracker
/// ...
/// let s = await tracker.total
/// print(s.inputTokens, s.cachedInputTokens, s.cacheHitRate, s.reasoningTokens)
/// ```
public actor UsageTracker {
    public private(set) var total = Usage.zero
    public private(set) var byModel: [String: Usage] = [:]

    public init() {}

    public func record(_ usage: Usage, model: String) {
        total += usage
        byModel[model, default: .zero] += usage
    }

    public func record(_ response: ChatResponse, model: String) {
        record(response.usage, model: response.model ?? model)
    }

    public func reset() {
        total = .zero
        byModel = [:]
    }

    /// Total dollar cost; models without a price entry are ignored.
    public func cost(_ pricing: [String: ModelPricing]) -> Double {
        byModel.reduce(0) { sum, kv in sum + (pricing[kv.key]?.cost(kv.value) ?? 0) }
    }
}

extension Usage: CustomStringConvertible {
    public var description: String {
        var s = "in \(inputTokens) (cached \(cachedInputTokens), \(Int((cacheHitRate * 100).rounded()))%"
        if cacheWriteTokens > 0 { s += ", written \(cacheWriteTokens)" }
        s += ") · out \(outputTokens)"
        if reasoningTokens > 0 { s += " (reasoning \(reasoningTokens))" }
        if requests != 1 { s += " · \(requests) requests" }
        return s
    }
}
