import Foundation

public struct AIImage: Codable, Hashable, Sendable {
    public var data: Data
    public var mediaType: String
    public init(data: Data, mediaType: String = "image/jpeg") { self.data = data; self.mediaType = mediaType }
}

public struct AIMessage: Codable, Hashable, Sendable {
    public enum Role: String, Codable, Sendable { case user, assistant }
    public var role: Role
    public var text: String
    public var images: [AIImage]
    public init(role: Role, text: String, images: [AIImage] = []) { self.role = role; self.text = text; self.images = images }
}

public struct AIRequest: Sendable {
    /// How to behave.
    public var instructions: String
    /// The paper itself. Kept apart from the conversation because it is identical on every turn,
    /// which lets providers cache it.
    public var grounding: String
    public var messages: [AIMessage]
    public init(instructions: String, grounding: String, messages: [AIMessage]) {
        self.instructions = instructions; self.grounding = grounding; self.messages = messages
    }
}

/// Anything that can answer a question, in the cloud or on the device.
public protocol AIProvider: Sendable {
    var name: String { get }
    /// Roughly how many characters of paper this model can take. Longer papers are reduced to
    /// their most relevant passages.
    var groundingBudget: Int { get }
    var acceptsImages: Bool { get }
    /// Yields text as it is generated.
    func stream(_ request: AIRequest) -> AsyncThrowingStream<String, any Error>
}

public enum AIError: LocalizedError, Equatable {
    case unauthorized
    case rateLimited
    case refused
    case truncated
    case unavailable(String)
    case server(Int, String?)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "The API key was not accepted. Check it in Settings."
        case .rateLimited: "The model is receiving too many requests. Try again in a moment."
        case .refused: "The model declined to answer this question."
        case .truncated: "The answer was cut off because it reached the model’s length limit."
        case .unavailable(let why): why
        case .server(let code, let message): message ?? "The model returned an error (HTTP \(code))."
        }
    }
}

/// Server-sent events, shared by the HTTP providers.
enum EventStream {
    static func events(for request: URLRequest, session: URLSession) -> AsyncThrowingStream<Data, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, response) = try await session.bytes(for: request)
                    let code = (response as? HTTPURLResponse)?.statusCode ?? 200
                    guard code == 200 else {
                        var body = Data()
                        for try await byte in bytes { body.append(byte); if body.count > 20_000 { break } }
                        throw error(code, body)
                    }
                    for try await line in bytes.lines where line.hasPrefix("data:") {
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        if payload == "[DONE]" { break }
                        continuation.yield(Data(payload.utf8))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func error(_ code: Int, _ body: Data) -> AIError {
        struct Envelope: Decodable { struct Detail: Decodable { var message: String? }; var error: Detail? }
        switch code {
        case 401, 403: return .unauthorized
        case 429, 529: return .rateLimited
        default: return .server(code, (try? JSONDecoder().decode(Envelope.self, from: body))?.error?.message)
        }
    }
}
