import Foundation

/// OpenAI, or any server that speaks its chat completions format: Ollama, LM Studio, vLLM, a relay.
public struct OpenAIProvider: AIProvider {
    public static let defaultBaseURL = URL(string: "https://api.openai.com/v1")!

    public let name: String
    public let groundingBudget = 300_000
    public let acceptsImages = true
    let model: String, apiKey: String?, baseURL: URL, session: URLSession

    public init(name: String = "OpenAI", model: String, apiKey: String?, baseURL: URL = defaultBaseURL, session: URLSession = .shared) {
        self.name = name; self.model = model; self.apiKey = apiKey; self.baseURL = baseURL; self.session = session
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await data in EventStream.events(for: try urlRequest(request), session: session) {
                        guard let choice = (try? JSONDecoder().decode(Chunk.self, from: data))?.choices.first else { continue }
                        if let text = choice.delta?.content, !text.isEmpty { continuation.yield(text) }
                        if choice.finish_reason == "content_filter" { throw AIError.refused }
                        if choice.finish_reason == "length" { throw AIError.truncated }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public static func models(apiKey: String?, baseURL: URL = defaultBaseURL) async throws -> [String] {
        var request = URLRequest(url: baseURL.appending(path: "models"), timeoutInterval: 20)
        if let apiKey, !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        return try await ModelList.fetch(request).sorted()
    }

    func urlRequest(_ request: AIRequest) throws -> URLRequest {
        var http = URLRequest(url: baseURL.appending(path: "chat/completions"), timeoutInterval: 300)
        http.httpMethod = "POST"
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty { http.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        let system: [String: Any] = ["role": "system", "content": request.instructions + "\n\n" + request.grounding]
        let turns = request.messages.map { message -> [String: Any] in
            guard !message.images.isEmpty else { return ["role": message.role.rawValue, "content": message.text] }
            let images: [[String: Any]] = message.images.map {
                ["type": "image_url", "image_url": ["url": "data:\($0.mediaType);base64,\($0.data.base64EncodedString())"]]
            }
            return ["role": message.role.rawValue, "content": images + [["type": "text", "text": message.text]]]
        }
        http.httpBody = try JSONSerialization.data(withJSONObject: ["model": model, "stream": true, "messages": [system] + turns] as [String: Any],
                                                   options: [.sortedKeys, .withoutEscapingSlashes])
        return http
    }

    private struct Chunk: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable { var content: String? }
            var delta: Delta?
            var finish_reason: String?
        }
        var choices: [Choice]
    }
}
