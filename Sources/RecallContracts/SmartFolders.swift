import Foundation

package struct SmartFolder: Identifiable, Equatable, Sendable {
    package let id: String
    package let name: String
    package var members: Set<UUID>

    package init(name: String, members: Set<UUID>) {
        id = Self.key(name)
        self.name = name
        self.members = members
    }

    package static func key(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
    }
}

package protocol SmartFolderStoring: CollectionReading {
    func smartFolders() async throws -> [SmartFolder]
    func exclude(_ members: Set<UUID>, from folder: String) async throws
    func pendingAnalysis() async throws -> [UUID]
    func finishAnalysis(_ source: WorkspaceRecord, topic: String?, related: [WorkspaceRecord]) async throws
}

package struct FolderDecisionInput: Encodable, Sendable {
    package let summary: String
    package let candidates: [String]
    package let topics: [String]

    package init(summary: String, candidates: [String], topics: [String]) {
        self.summary = summary
        self.candidates = candidates
        self.topics = topics
    }
}

package struct FolderDecision: Sendable {
    package let value: Double
    package let relevance: [Double]

    package init(value: Double, relevance: [Double]) {
        self.value = value
        self.relevance = relevance
    }
}

package protocol FolderDecisionServing: DecisionServing {
    func decideFolders(_ input: FolderDecisionInput) async throws -> [FolderDecision]
}

extension WorkspaceRecord {
    package func folderSummary(_ policy: CollectionAI.Settings) -> String? {
        if values["url"] != nil {
            guard policy.webEnabled, values["webCategory"] != nil else { return nil }
        } else {
            guard policy.analyzeFiles, values["insightScope"] == "fileContent" else { return nil }
        }
        guard let summary = values["insight"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !summary.isEmpty else { return nil }
        return String(summary.prefix(350))
    }

    var folderTopics: [String] {
        ["webTopics", "insightTags", "webTech"].compactMap { values[$0] }
            .flatMap { $0.components(separatedBy: " · ") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { (2...24).contains($0.count) && !$0.contains(where: \.isNewline) && !SmartFolder.key($0).isEmpty }
    }
}

/// The batch cache retains summaries and ranking terms only.
struct FolderCandidate {
    let key: UUID
    let revision: Int
    let summary: String
    let topics: [String]
    let topicKeys: Set<String>
    let terms: Set<String>

    init?(_ row: WorkspaceRecord, policy: CollectionAI.Settings) {
        guard let summary = row.folderSummary(policy) else { return nil }
        self.summary = summary
        key = row.id.key
        revision = row.revision
        topics = row.folderTopics
        topicKeys = Set(topics.map(SmartFolder.key))
        terms = WebRanking.terms(([summary] + topics).joined(separator: " "))
    }
}

// Local ranking limits disclosure. Only a model verdict can add members.
struct FolderProposal {
    let input: FolderDecisionInput
    let candidates: [FolderCandidate]
    let preferred: String?

    init?(source: FolderCandidate, rows: [FolderCandidate], folders: [SmartFolder]) {
        let ranked = rows.filter { $0.key != source.key }.map { row in
            (item: row, shared: row.topicKeys.intersection(source.topicKeys).count,
             score: row.terms.intersection(source.terms).count)
        }.sorted {
            if $0.shared != $1.shared { return $0.shared > $1.shared }
            return $0.score > $1.score
        }.prefix(8)
        guard !ranked.isEmpty else { return nil }
        candidates = ranked.map(\.item)
        let nearby = Set(ranked.filter { $0.shared > 0 || $0.score > 0 }.map(\.item.key))
        let closest = folders.filter { !$0.members.isDisjoint(with: nearby) }
            .max { $0.members.intersection(nearby).count < $1.members.intersection(nearby).count }
        preferred = closest?.name
        let otherTopics = ranked.flatMap { $0.item.topics }
        let known = Set(otherTopics.map(SmartFolder.key))
        let shared = source.topics.filter { known.contains(SmartFolder.key($0)) }
        let options = [shared.first, preferred, source.topics.first, otherTopics.first].compactMap { $0 }
        var seen = Set<String>()
        let names = (options + source.topics).filter { seen.insert(SmartFolder.key($0)).inserted }.prefix(2)
        guard !names.isEmpty else { return nil }
        input = FolderDecisionInput(summary: source.summary, candidates: ranked.map(\.item.summary), topics: Array(names))
    }

    func selection(_ decisions: [FolderDecision]) throws -> (topic: String?, related: Set<UUID>) {
        guard decisions.count == input.topics.count,
              decisions.allSatisfy({ $0.relevance.count == candidates.count && (0...1).contains($0.value)
                  && $0.relevance.allSatisfy { (0...1).contains($0) } }) else {
            throw WorkspaceError.invalid(L10n.text("智能文件夹判断不完整。"))
        }
        var best: (topic: String?, related: Set<UUID>) = (nil, [])
        var confidence = 0.0
        for (topic, decision) in zip(input.topics, decisions) where decision.value >= 0.90 {
            let related = zip(candidates, decision.relevance).compactMap { $1 >= 0.90 ? $0.key : nil }
            guard !related.isEmpty, decision.value > confidence else { continue }
            best = (topic, Set(related))
            if topic == preferred { break }
            confidence = decision.value
        }
        return best
    }
}
