import Foundation

public extension AIClient {
    static func openAI(
        apiKey: String,
        baseURL: URL = URL(string: "https://api.openai.com/v1")!,
        usageLedger: AIUsageLedger? = nil,
        responseCache: (any AIResponseCache)? = nil
    ) -> AIClient {
        AIClient(
            provider: OpenAIProvider(apiKey: apiKey, baseURL: baseURL),
            usageLedger: usageLedger,
            responseCache: responseCache
        )
    }

    static func anthropic(
        apiKey: String,
        baseURL: URL = URL(string: "https://api.anthropic.com")!,
        usageLedger: AIUsageLedger? = nil,
        responseCache: (any AIResponseCache)? = nil
    ) -> AIClient {
        AIClient(
            provider: AnthropicProvider(apiKey: apiKey, baseURL: baseURL),
            usageLedger: usageLedger,
            responseCache: responseCache
        )
    }

    static func gemini(
        apiKey: String,
        baseURL: URL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!,
        usageLedger: AIUsageLedger? = nil,
        responseCache: (any AIResponseCache)? = nil
    ) -> AIClient {
        AIClient(
            provider: GeminiProvider(apiKey: apiKey, baseURL: baseURL),
            usageLedger: usageLedger,
            responseCache: responseCache
        )
    }

    static func openAICompatible(
        baseURL: URL,
        apiKey: String? = nil,
        headers: [String: String] = [:],
        usageLedger: AIUsageLedger? = nil,
        responseCache: (any AIResponseCache)? = nil
    ) -> AIClient {
        AIClient(
            provider: OpenAICompatibleProvider(
                baseURL: baseURL,
                apiKey: apiKey,
                headers: headers
            ),
            usageLedger: usageLedger,
            responseCache: responseCache
        )
    }

    static func ollama(
        baseURL: URL = URL(string: "http://localhost:11434")!,
        apiKey: String? = nil,
        usageLedger: AIUsageLedger? = nil,
        responseCache: (any AIResponseCache)? = nil
    ) -> AIClient {
        AIClient(
            provider: OllamaProvider(baseURL: baseURL, apiKey: apiKey),
            usageLedger: usageLedger,
            responseCache: responseCache
        )
    }
}
