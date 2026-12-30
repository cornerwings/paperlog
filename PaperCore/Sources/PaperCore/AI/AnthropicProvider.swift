import Foundation

/// Claude through the Messages API. `baseURL` can point at a relay, which is how a public release
/// would avoid asking readers for a key.
public struct AnthropicProvider: AIProvider {
    public static let defaultBaseURL = URL(string: "https://api.anthropic.com")!
    public static let defaultModel = "claude-opus-5-6"

    public let name = "Claude"
    public let groundingBudget = 500_000
    public let acceptsImages = true
    let model: String, apiKey: String, baseURL: URL, session: URLSession

    public init(model: String = defaultModel, apiKey: String, baseURL: URL = defaultBaseURL, session: URLSession = .shared) {
        self.model = model; self.apiKey = apiKey; self.baseURL = baseURL; self.session = session
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await data in EventStream.events(for: try urlRequest(request), session: session) {
                        guard let event = try? JSONDecoder().decode(Event.self, from: data) else { continue }
                        switch event.type {
                        case "content_block_delta":
                            if event.delta?.type == "text_delta", let text = event.delta?.text { continuation.yield(text) }
                        case "message_delta":
                            if event.delta?.stop_reason == "refusal" { throw AIError.refused }
                            if event.delta?.stop_reason == "max_tokens" { throw AIError.truncated }
                        case "error":
                            throw event.error?.type == "overloaded_error" ? AIError.rateLimited : AIError.server(500, event.error?.message)
                        default: break
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public static func models(apiKey: String, baseURL: URL = defaultBaseURL) async throws -> [String] {
        var request = URLRequest(url: baseURL.appending(path: "v1/models").appending(queryItems: [.init(name: "limit", value: "100")]), timeoutInterval: 20)
        headers(&request, apiKey)
        return try await ModelList.fetch(request)
    }

    private static func headers(_ request: inout URLRequest, _ key: String) {
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
    }

    /// Models whose safety classifiers support a server-side retry on another model.
    private static let fallbackModels: Set = ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-6", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-6", "claude-sonnet-5-5"]

    func urlRequest(_ request: AIRequest) throws -> URLRequest {
        var http = URLRequest(url: baseURL.appending(path: "v1/messages"), timeoutInterval: 300)
        http.httpMethod = "POST"
        Self.headers(&http, apiKey)
        var body: [String: Any] = [
            "model": model, "max_tokens": 32_000, "stream": true,
            // The paper sits at the end of the system prompt behind a cache breakpoint, so follow-up
            // questions don't pay to read it again.
            "system": [
                ["type": "text", "text": request.instructions],
                ["type": "text", "text": request.grounding, "cache_control": ["type": "ephemeral"]],
            ],
            "messages": request.messages.map { message -> [String: Any] in
                let images: [[String: Any]] = message.images.map {
                    ["type": "image", "source": ["type": "base64", "media_type": $0.mediaType, "data": $0.data.base64EncodedString()]]
                }
                return ["role": message.role.rawValue, "content": images + [["type": "text", "text": message.text]]]
            },
        ]
        if Self.fallbackModels.contains(model) {
            body["fallbacks"] = "default"
            http.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        http.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
        return http
    }

    private struct Event: Decodable {
        struct Delta: Decodable { var type: String?; var text: String?; var stop_reason: String? }
        struct Failure: Decodable { var type: String?; var message: String? }
        var type: String
        var delta: Delta?
        var error: Failure?
    }
}

enum ModelList {
    static func fetch(_ request: URLRequest) async throws -> [String] {
        struct Page: Decodable { struct Model: Decodable { var id: String }; var data: [Model] }
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard code == 200 else { throw EventStream.error(code, data) }
        return try JSONDecoder().decode(Page.self, from: data).data.map(\.id)
    }
}
