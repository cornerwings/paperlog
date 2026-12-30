import Foundation
import FoundationModels

/// Apple's on-device model. Private, free and offline, but its context window is small, so it sees
/// only the passages most relevant to the question.
public struct OnDeviceProvider: AIProvider {
    public let name = "On-device"
    public let groundingBudget = 6_500
    public let acceptsImages = false

    public init() {}

    /// Nil when ready; otherwise why not.
    public static var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available: nil
        case .unavailable(.deviceNotEligible): "This device doesn’t support Apple’s on-device model."
        case .unavailable(.appleIntelligenceNotEnabled): "Turn on Apple Intelligence in the Settings app to use the on-device model."
        case .unavailable(.modelNotReady): "The on-device model is still downloading."
        case .unavailable: "The on-device model isn’t available right now."
        }
    }

    public func stream(_ request: AIRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    if let reason = Self.unavailableReason { throw AIError.unavailable(reason) }
                    let session = LanguageModelSession(instructions: request.instructions)
                    // Only the latest exchange fits beside the passages.
                    let recent = request.messages.suffix(3).map { ($0.role == .user ? "Reader: " : "You: ") + $0.text.prefix(900) }
                    var sent = ""
                    for try await partial in session.streamResponse(to: request.grounding + "\n\n" + recent.joined(separator: "\n\n")) {
                        let text = partial.content
                        if text.hasPrefix(sent) { continuation.yield(String(text.dropFirst(sent.count))); sent = text }
                    }
                    continuation.finish()
                } catch let error as LanguageModelSession.GenerationError {
                    continuation.finish(throwing: Self.translate(error))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func translate(_ error: LanguageModelSession.GenerationError) -> AIError {
        switch error {
        case .exceededContextWindowSize: .unavailable("This question needs more of the paper than the on-device model can hold. Try a cloud model, or ask about a shorter passage.")
        case .guardrailViolation, .refusal: .refused
        case .rateLimited: .rateLimited
        default: .unavailable(error.localizedDescription)
        }
    }
}
