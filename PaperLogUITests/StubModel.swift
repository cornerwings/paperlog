import Foundation
import Network

/// A tiny OpenAI-compatible server inside the test runner, so the whole path from the question field to
/// a tappable citation runs for real without a key or a network.
final class StubModel: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "stub-model")
    nonisolated(unsafe) private(set) var requests: [String] = []

    nonisolated init(port: UInt16) throws {
        listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return }
            c.start(queue: self.queue)
            self.read(c, Data())
        }
        listener.start(queue: queue)
    }

    nonisolated private func read(_ c: NWConnection, _ buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, _ in
            let all = buffer + (data ?? Data())
            let text = String(decoding: all, as: UTF8.self)
            if let head = text.range(of: "\r\n\r\n"),
               let length = text.lowercased().range(of: "content-length: ").flatMap({ Int(text[$0.upperBound...].prefix { $0.isNumber }) }),
               text[head.upperBound...].utf8.count >= length {
                self.requests.append(String(text[head.upperBound...]))
                self.reply(c, to: text)
            } else if !done { self.read(c, all) }
        }
    }

    nonisolated private func reply(_ c: NWConnection, to request: String) {
        // Cite the first passage that mentions vector clocks, as a model reading the prompt would.
        let passages = request.components(separatedBy: "[[A").dropFirst()
        let id = passages.first { $0.contains("vector clock") }?.prefix { $0.isNumber } ?? "1"
        let words = "Stub answer. Dynamo needs to know when two versions are concurrent, and a single counter cannot tell it that [[A\(id)]].\n\n1. The first replica writes.\n2. The second replica writes without seeing it.".split(separator: " ", omittingEmptySubsequences: false)
        let body = words.map { w -> String in
            let json = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": w + " "]]]])
            return "data: " + String(decoding: json, as: UTF8.self) + "\n\n"
        }.joined() + "data: [DONE]\n\n"
        let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        c.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in c.cancel() })
    }
}
