import Foundation
import Observation
import PaperCore
import SwiftData

/// The conversation in the margin.
@Observable final class Companion {
    struct Attachment: Equatable { var anchor: TextAnchor; var image: Data?; var isRegion: Bool }

    let paper: Paper
    let library: Library
    let settings: AISettings
    var analysis: PaperAnalysis?

    var attachment: Attachment?
    private(set) var conversation: Conversation?
    private(set) var turns: [Turn] = []
    private(set) var compared: [Paper] = []
    /// Text arriving right now, or nil when idle. Empty means the model is still thinking.
    private(set) var streaming: String?
    private(set) var failure: String?
    @ObservationIgnored private var comparedAnalyses: [UUID: PaperAnalysis] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?

    init(paper: Paper, library: Library, settings: AISettings) {
        self.paper = paper; self.library = library; self.settings = settings
        if let latest = paper.conversations?.max(by: { $0.updatedAt < $1.updatedAt }) { load(latest) }
    }

    var history: [Conversation] { (paper.conversations ?? []).filter { !$0.turnsData.isEmpty }.sorted { $0.updatedAt > $1.updatedAt } }

    func load(_ c: Conversation) {
        stop()
        conversation = c
        turns = c.turns
        failure = nil
        compared = c.comparedIDs.compactMap(library.paper)
        Task { for p in compared { comparedAnalyses[p.id] = await library.analysis(for: p) } }
    }

    func startOver() {
        stop()
        conversation = nil; turns = []; compared = []; failure = nil; attachment = nil
    }

    func attach(_ anchor: TextAnchor, image: Data?, isRegion: Bool) { attachment = Attachment(anchor: anchor, image: image, isRegion: isRegion) }

    /// Puts another paper on the table. Its passages are labelled B, C, … in the order they were added.
    func compare(with other: Paper) async {
        guard other.id != paper.id, !compared.contains(where: { $0.id == other.id }), compared.count < 4,
              let a = await library.analysis(for: other) else { return }
        comparedAnalyses[other.id] = a
        compared.append(other)
        conversation?.comparedIDs = compared.map(\.id)
    }

    /// Labels are positional, so removing a paper that answers already cite would redirect their links.
    var canRemoveCompared: Bool { turns.isEmpty }
    func removeCompared(_ p: Paper) { compared.removeAll { $0.id == p.id } }

    func ask(_ question: String) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, streaming == nil else { return }
        turns.append(Turn(role: .user, text: question, anchor: attachment?.anchor, image: attachment?.image))
        attachment = nil
        persist()
        answer()
    }

    func retry() { if turns.last?.role == .user { answer() } }

    func stop() {
        task?.cancel()
        task = nil
        if let partial = streaming, !partial.isEmpty { finish(partial) }
        streaming = nil
    }

    private func answer() {
        failure = nil
        guard let provider = settings.provider else { failure = settings.missing; return }
        guard let analysis, analysis.hasText else {
            failure = "This PDF is a scan with no text in it, so there is nothing to ground an answer in."
            return
        }
        let request = request(for: provider, analysis: analysis)
        streaming = ""
        task = Task {
            do {
                for try await text in provider.stream(request) { streaming? += text }
                guard !Task.isCancelled else { return }
                let answer = streaming ?? ""
                streaming = nil
                if answer.isEmpty { failure = "The model returned an empty answer." } else { finish(answer) }
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                let partial = streaming ?? ""
                streaming = nil
                if !partial.isEmpty { finish(partial) }
                failure = error.localizedDescription
            }
        }
    }

    func request(for provider: any AIProvider, analysis: PaperAnalysis) -> AIRequest {
        let papers = [GroundingPaper(label: "A", metadata: paper.metadata, analysis: analysis)]
            + compared.enumerated().compactMap { i, p in
                comparedAnalyses[p.id].map { GroundingPaper(label: Self.label(i), metadata: p.metadata, analysis: $0) }
            }
        let last = turns.last { $0.role == .user }
        let recent = turns.suffix(4).map(\.text).joined(separator: " ")
        let grounding = Grounding.text(for: papers, question: recent, focus: last?.anchor, budget: provider.groundingBudget)
        let images = provider.acceptsImages && settings.includeImages
        let messages = turns.map { turn -> AIMessage in
            var text = turn.text
            if let anchor = turn.anchor {
                let place = "page \(anchor.page + 1)"
                text = anchor.quote.isEmpty ? "About the marked region on \(place):\n\n\(text)" : "About this passage on \(place):\n“\(anchor.quote)”\n\n\(text)"
            }
            return AIMessage(role: turn.role, text: text, images: images ? turn.image.map { [AIImage(data: $0)] } ?? [] : [])
        }
        return AIRequest(instructions: Grounding.instructions, grounding: grounding, messages: messages)
    }

    private func finish(_ text: String) {
        turns.append(Turn(role: .assistant, text: text))
        persist()
    }

    private func persist() {
        if conversation == nil {
            let c = Conversation()
            library.context.insert(c)
            c.paper = paper
            c.comparedIDs = compared.map(\.id)
            conversation = c
        }
        conversation?.turns = turns
        try? library.context.save()
    }

    // MARK: Citations in answers

    static func label(_ index: Int) -> String { String(UnicodeScalar(UInt8(66 + index))) }

    func resolve(_ ref: PassageReference) -> (paper: Paper, block: TextBlock)? {
        if ref.paper == "A" { return analysis?.blocks.first { $0.id == ref.block }.map { (paper, $0) } }
        guard let scalar = ref.paper.unicodeScalars.first, scalar.value >= 66 else { return nil }
        let index = Int(scalar.value) - 66
        guard compared.indices.contains(index) else { return nil }
        let p = compared[index]
        return comparedAnalyses[p.id]?.blocks.first { $0.id == ref.block }.map { (p, $0) }
    }

    func citationLabel(_ ref: PassageReference) -> String? {
        resolve(ref).map { $0.paper.id == paper.id ? "p. \($0.block.page + 1)" : "\($0.paper.shortTitle), p. \($0.block.page + 1)" }
    }

    func markdown(_ text: String) -> String { AnswerText.markdown(text, label: citationLabel) }
    func plain(_ text: String) -> String { AnswerText.plain(text, label: citationLabel) }
}
