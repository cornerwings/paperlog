import Foundation
import Testing
@testable import PaperCore

@Suite struct IdentifierTests {
    @Test(arguments: ["1706.03762", "arXiv:1706.03762v7", "https://arxiv.org/abs/1706.03762", "http://arxiv.org/pdf/1706.03762v2.pdf", "10.48550/arXiv.1706.03762"])
    func arxiv(_ s: String) { #expect(PaperIdentifier(s) == .arxiv("1706.03762")) }

    @Test(arguments: ["10.1145/1294261.1294281", "doi:10.1145/1294261.1294281", "https://doi.org/10.1145/1294261.1294281", "https://dl.acm.org/doi/pdf/10.1145/1294261.1294281"])
    func doi(_ s: String) { #expect(PaperIdentifier(s) == .doi("10.1145/1294261.1294281")) }

    @Test func others() {
        #expect(PaperIdentifier("cs.DC/0701001") == nil || PaperIdentifier("cs/0701001") == .arxiv("cs/0701001"))
        #expect(PaperIdentifier("http://raft.github.io/raft.pdf") == .pdf(URL(string: "https://raft.github.io/raft.pdf")!))
        #expect(PaperIdentifier("attention is all you need") == nil)
        #expect(PaperIdentifier("") == nil)
    }
}

@Suite struct SourceTests {
    static let atom = """
    <?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>query</title><entry><id>http://arxiv.org/abs/1706.03762v7</id>
    <title>Attention Is All
      You Need</title><summary>The dominant models.</summary><published>2017-06-12T17:57:34Z</published>
    <author><name>Ashish Vaswani</name></author><author><name>Noam Shazeer</name></author></entry></feed>
    """

    @Test func arxiv() async throws {
        let m = try await ScholarlySources { _ in Data(Self.atom.utf8) }.arxiv("1706.03762")
        #expect(m.title == "Attention Is All You Need" && m.year == 2017 && m.authors.count == 2)
        #expect(m.pdfURL?.absoluteString == "https://arxiv.org/pdf/1706.03762")
    }

    @Test func rejectsNearMisses() async {
        let page = #"{"results":[{"title":"A completely different study of file systems","publication_year":2003}]}"#
        let crossref = #"{"message":{"items":[]}}"#
        let sources = ScholarlySources { url in Data((url.host()!.contains("openalex") ? page : crossref).utf8) }
        #expect(await sources.search(title: "The Google file system", year: 2003) == nil)
    }

    @Test func fallsBackToCrossref() async {
        let crossref = #"{"message":{"items":[{"title":["The Google file system"],"DOI":"10.1145/945445.945450","author":[{"given":"Sanjay","family":"Ghemawat"}],"issued":{"date-parts":[[2003,10,19]]}}]}}"#
        let sources = ScholarlySources { url in
            if url.host()!.contains("openalex") { throw SourceError.http(503) }
            return Data(crossref.utf8)
        }
        let m = await sources.search(title: "The Google File System", year: 2003)
        #expect(m?.doi == "10.1145/945445.945450" && m?.year == 2003)
    }

    @Test func discardsScrapedAbstracts() throws {
        let words = "article Share on Authors Info & Claims View Profile Get Citation Alerts New Citation Alert added This alert has been".split(separator: " ")
        let index = Dictionary(words.enumerated().map { (String($1), [$0]) }, uniquingKeysWith: +)
        let work = try JSONDecoder().decode(OpenAlexWork.self, from: JSONSerialization.data(withJSONObject: ["title": "X", "abstract_inverted_index": index]))
        #expect(work.abstract == nil)
    }

    @Test func catalogIsComplete() {
        #expect(Catalog.entries.count >= 20)
        #expect(Set(Catalog.entries.map(\.id)).count == Catalog.entries.count)
        #expect(Catalog.entries.filter(\.starter).count == 10)
        for e in Catalog.entries {
            #expect(e.metadata.pdfURL?.scheme == "https", "\(e.id)")
            #expect(!e.metadata.authors.isEmpty && e.metadata.year != nil && !e.note.isEmpty, "\(e.id)")
        }
    }
}

@Suite struct GroundingTests {
    let analysis = PaperAnalyzer.analyze(url: SamplePaper.url)!

    @Test func includesWholePaperWhenItFits() {
        let paper = GroundingPaper(label: "A", metadata: PaperMetadata(title: "Logs"), analysis: analysis)
        let text = Grounding.text(for: [paper], question: "leases", focus: nil, budget: 100_000)
        #expect(text.contains("The left column ends") && text.contains("bounded period of time"))
        #expect(!text.contains("Oki, B. M."), "the bibliography is not evidence")
    }

    @Test func keepsWithinBudgetAndNearFocus() throws {
        let blocks = (0..<60).map { i in
            TextBlock(id: i, kind: .paragraph, text: "Paragraph \(i) discusses topic\(i) at some length, with enough words to look like prose in a paper.",
                      page: i / 10, rect: CGRect(x: 50, y: 700 - CGFloat(i % 10) * 60, width: 200, height: 50))
        }
        var big = analysis; big.blocks = blocks
        let paper = GroundingPaper(label: "A", metadata: PaperMetadata(title: "Big"), analysis: big)
        let focus = TextAnchor(rects: [PageRect(page: 3, rect: blocks[33].rect)], quote: "topic33")
        let picked = Grounding.select(paper, question: "What about topic51?", focus: focus, budget: 1500)
        #expect(picked.contains { $0.id == 33 } && picked.contains { $0.id == 51 })
        #expect(picked.reduce(0) { $0 + $1.text.count } <= 1500)
        #expect(picked.map(\.id) == picked.map(\.id).sorted())
    }

    @Test func linksOnlyRealPassages() {
        let label: (PassageReference) -> String? = { $0.block < 10 ? "p. \($0.block)" : nil }
        #expect(AnswerText.markdown("Yes [[A3]]. No [[A99]]. Both [[A3, B4]].", label: label)
                == "Yes [p. 3](paperlog://passage/A3). No. Both [p. 3](paperlog://passage/A3) [p. 4](paperlog://passage/B4).")
        #expect(AnswerText.markdown("Streaming [[A", label: label) == "Streaming ")
        #expect(AnswerText.plain("Yes [[A3]].", label: label) == "Yes (p. 3).")
        #expect(PassageReference(url: URL(string: "paperlog://passage/B4")!) == PassageReference("B4"))
    }
}

/// Serves canned responses, so the providers are tested over real URLSession streaming.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responses: [String: (Int, String)] = [:]
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (code, body) = Self.responses[request.url!.host()!]!
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    static func session(_ host: String, _ code: Int, _ body: String) -> (URL, URLSession) {
        responses[host] = (code, body)
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubProtocol.self]
        return (URL(string: "https://\(host)")!, URLSession(configuration: c))
    }
}

@Suite(.serialized) struct ProviderTests {
    let request = AIRequest(instructions: "Be brief.", grounding: "[[A1]] text", messages: [AIMessage(role: .user, text: "Why?", images: [AIImage(data: Data([1, 2]))])])

    func collect(_ p: some AIProvider) async throws -> String {
        var out = ""
        for try await t in p.stream(request) { out += t }
        return out
    }

    @Test func anthropicRequest() throws {
        let http = try AnthropicProvider(apiKey: "k").urlRequest(request)
        let body = try #require(try JSONSerialization.jsonObject(with: http.httpBody!) as? [String: Any])
        #expect(http.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(http.value(forHTTPHeaderField: "x-api-key") == "k")
        #expect(body["temperature"] == nil)
        let system = try #require(body["system"] as? [[String: Any]])
        #expect(system.last?["cache_control"] != nil, "the paper is cached across turns")
        let content = try #require((body["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        #expect(content.map { $0["type"] as? String } == ["image", "text"])
    }

    @Test func anthropicStream() async throws {
        let sse = """
        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hm"}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Because "}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"[[A1]]."}}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":9}}


        """
        let (url, session) = StubProtocol.session("anthropic.test", 200, sse)
        #expect(try await collect(AnthropicProvider(apiKey: "k", baseURL: url, session: session)) == "Because [[A1]].")
    }

    @Test func anthropicRefusal() async {
        let (url, session) = StubProtocol.session("refusal.test", 200, "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"refusal\"}}\n\n")
        await #expect(throws: AIError.refused) { try await collect(AnthropicProvider(apiKey: "k", baseURL: url, session: session)) }
    }

    @Test func openAIStream() async throws {
        let sse = "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\",\"content\":\"\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"Hi\"}}]}\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
        let (url, session) = StubProtocol.session("openai.test", 200, sse)
        #expect(try await collect(OpenAIProvider(model: "m", apiKey: nil, baseURL: url, session: session)) == "Hi")
    }

    @Test func reportsBadKeyAndServerMessage() async {
        let (url, session) = StubProtocol.session("denied.test", 401, #"{"error":{"message":"nope"}}"#)
        await #expect(throws: AIError.unauthorized) { try await collect(OpenAIProvider(model: "m", apiKey: "bad", baseURL: url, session: session)) }
        let (url2, session2) = StubProtocol.session("broken.test", 400, #"{"error":{"message":"model not found"}}"#)
        await #expect(throws: AIError.server(400, "model not found")) { try await collect(OpenAIProvider(model: "m", apiKey: "k", baseURL: url2, session: session2)) }
    }
}
