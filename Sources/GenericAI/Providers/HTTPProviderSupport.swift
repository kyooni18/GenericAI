import Foundation

enum AIHTTP {
    static let session = URLSession.shared

    static func request(
        url: URL,
        method: String = "POST",
        headers: [String: String] = [:],
        json: [String: Any]? = nil
    ) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return request
    }

    static func json(_ request: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        guard !data.isEmpty else { return [:] }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AIProviderError(message: "Provider returned a non-object JSON response.")
        }
        return object
    }

    static func data(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        return data
    }

    static func lineStream(_ request: URLRequest) async throws -> AsyncThrowingStream<String, Error> {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw AIProviderError(
                message: "Provider stream failed.",
                statusCode: (response as? HTTPURLResponse)?.statusCode
            )
        }

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func multipart(
        url: URL,
        headers: [String: String],
        fields: [String: String],
        fileField: String,
        resource: AIResource
    ) throws -> URLRequest {
        let boundary = "GenericAI-\(UUID().uuidString)"
        var body = Data()

        func append(_ string: String) {
            body.append(Data(string.utf8))
        }

        for (name, value) in fields {
            append("--\(boundary)\r\n")
            append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            append("\(value)\r\n")
        }

        let data: Data
        switch resource.location {
        case .data(let value): data = value
        case .fileURL(let url): data = try Data(contentsOf: url)
        default:
            throw AIError.invalidRequest("Multipart upload requires data or a local file URL.")
        }

        let filename = resource.filename ?? "upload"
        append("--\(boundary)\r\n")
        append("Content-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(filename)\"\r\n")
        append("Content-Type: \(resource.mediaType ?? "application/octet-stream")\r\n\r\n")
        body.append(data)
        append("\r\n--\(boundary)--\r\n")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    static func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let error = object?["error"] as? [String: Any]
            let message = (error?["message"] as? String)
                ?? (object?["message"] as? String)
                ?? String(data: data, encoding: .utf8)
                ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw AIProviderError(
                code: error?["code"] as? String,
                message: message,
                statusCode: http.statusCode,
                details: object.map(AIValue.init(jsonObject:))
            )
        }
    }
}

extension URL {
    func appendingAPIPath(_ path: String) -> URL {
        path.split(separator: "/").reduce(self) { url, component in
            url.appendingPathComponent(String(component))
        }
    }
}

extension AIValue {
    init(jsonObject value: Any) {
        switch value {
        case is NSNull:
            self = .null
        case let value as Bool:
            self = .bool(value)
        case let value as NSNumber:
            let double = value.doubleValue
            let integer = value.int64Value
            self = double == Double(integer) ? .integer(integer) : .number(double)
        case let value as String:
            self = .string(value)
        case let value as [Any]:
            self = .array(value.map(AIValue.init(jsonObject:)))
        case let value as [String: Any]:
            self = .object(value.mapValues(AIValue.init(jsonObject:)))
        default:
            self = .string(String(describing: value))
        }
    }

    var jsonObject: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .integer(let value): value
        case .number(let value): value
        case .string(let value): value
        case .array(let values): values.map(\.jsonObject)
        case .object(let values): values.mapValues(\.jsonObject)
        }
    }
}

func string(_ object: [String: Any], _ key: String) -> String? { object[key] as? String }
func int64(_ object: [String: Any], _ key: String) -> Int64 {
    if let value = object[key] as? Int { return Int64(value) }
    if let value = object[key] as? Int64 { return value }
    if let value = object[key] as? NSNumber { return value.int64Value }
    return 0
}

func resourceDataURL(_ resource: AIResource) -> String? {
    switch resource.location {
    case .url(let url):
        return url.absoluteString
    case .data(let data):
        return "data:\(resource.mediaType ?? "application/octet-stream");base64,\(data.base64EncodedString())"
    case .fileURL(let url):
        guard let data = try? Data(contentsOf: url) else { return nil }
        return "data:\(resource.mediaType ?? "application/octet-stream");base64,\(data.base64EncodedString())"
    case .providerID:
        return nil
    }
}
