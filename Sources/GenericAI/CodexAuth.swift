import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Uses the ChatGPT login created by the Codex CLI (`codex login`).
///
/// Reads `~/.codex/auth.json` (or `$CODEX_HOME/auth.json`), refreshes the access
/// token when it is about to expire, and writes rotated tokens back so the Codex
/// CLI keeps working.
public actor CodexAuth {
    public let fileURL: URL
    static let clientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    static let tokenURL = URL(string: "https://auth.openai.com/oauth/token")!

    public init(fileURL: URL? = nil) {
        let home = env("CODEX_HOME").map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        self.fileURL = fileURL ?? home.appendingPathComponent("auth.json")
    }

    public func headers() async throws -> [String: String] {
        var file = try load()
        guard var tokens = file["tokens"]?.object,
              let access = tokens["access_token"]?.string else {
            throw GenericAIError.missingAPIKey("codex (run `codex login`)")
        }
        var token = access
        if Self.expiresSoon(access), let refresh = tokens["refresh_token"]?.string {
            let fresh = try await Self.refresh(refresh)
            for (k, v) in fresh { tokens[k] = v }
            token = tokens["access_token"]?.string ?? access
            file["tokens"] = .object(tokens)
            file["last_refresh"] = .string(ISO8601DateFormatter().string(from: Date()))
            try save(file)
        }
        let account = tokens["account_id"]?.string ?? Self.accountID(fromJWT: tokens["id_token"]?.string ?? token)
        var h = ["Authorization": "Bearer \(token)"]
        if let account { h["ChatGPT-Account-ID"] = account }
        return h
    }

    private func load() throws -> JSON {
        guard let data = try? Data(contentsOf: fileURL) else {
            throw GenericAIError.missingAPIKey("codex: \(fileURL.path) not found (run `codex login`)")
        }
        return try JSONDecoder().decode(JSON.self, from: data)
    }

    private func save(_ json: JSON) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(json).write(to: fileURL, options: .atomic)
    }

    static func refresh(_ refreshToken: String) async throws -> [String: JSON] {
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSON.object(["client_id": .string(clientID), "grant_type": "refresh_token",
                                        "refresh_token": .string(refreshToken)]).data()
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let j = try? JSONDecoder().decode(JSON.self, from: data), j["access_token"]?.string != nil else {
            throw GenericAIError.http(status: status, body: "Codex token refresh failed: " + String(decoding: data, as: UTF8.self))
        }
        var out: [String: JSON] = [:]
        for k in ["access_token", "refresh_token", "id_token"] { if let v = j[k] { out[k] = v } }
        return out
    }

    static func jwtPayload(_ jwt: String) -> JSON? {
        let seg = jwt.split(separator: ".")
        guard seg.count >= 2 else { return nil }
        var s = seg[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let d = Data(base64Encoded: s) else { return nil }
        return try? JSONDecoder().decode(JSON.self, from: d)
    }

    static func expiresSoon(_ jwt: String) -> Bool {
        guard let exp = jwtPayload(jwt)?["exp"]?.double else { return false }
        return Date(timeIntervalSince1970: exp).timeIntervalSinceNow < 120
    }

    static func accountID(fromJWT jwt: String) -> String? {
        jwtPayload(jwt)?["https://api.openai.com/auth"]?["chatgpt_account_id"]?.string
    }
}
