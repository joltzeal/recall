import Foundation

public struct WebPolicy: Codable, Equatable, Sendable {
    public var projects = Set<UUID>()
    public var includeNext = false
    public var includeGoal = true
    public var autoLink = true
    public var research = true
    public var matchProjects = false
    public var strict = false
    public var aliases = ""
    public init() {}

    private enum CodingKeys: String, CodingKey {
        case projects, includeNext, includeGoal, autoLink, research, strict, aliases
        case matchProjects = "useJev" // Preserve existing web matching consent.
    }

    func allowsResearch(_ row: WorkspaceRecord) -> Bool {
        research && row.webResource == .repository && row.researchProject == nil && row.values["webResearch"] != "dismissed"
    }

    func assessRepository(_ row: WorkspaceRecord) -> Bool {
        allowsResearch(row) && row.values["webResearch"] != "skip"
    }

    func candidateKeys(for row: WorkspaceRecord, only project: UUID? = nil) -> Set<UUID> {
        var keys = projects.subtracting(row.rejectedProjects)
        if let project { keys.formIntersection([project]) }
        // Existing projects matter to the duplicate-research check.
        if project != nil || !assessRepository(row) { keys.subtract(row.resourceProjects) }
        return keys
    }

    package func needsDecision(for row: WorkspaceRecord) -> Bool {
        matchProjects && (assessRepository(row) || !candidateKeys(for: row).isEmpty)
    }
}

public final class WebPreferences: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "recall.web.policy.v1"
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    package var xPostMode: XPostMode {
        get {
            guard let raw = defaults.string(forKey: "recall.xPost.source") else { return .fx }
            return XPostMode(rawValue: raw) ?? .local
        }
        set { defaults.set(newValue.rawValue, forKey: "recall.xPost.source") }
    }

    public var policy: WebPolicy {
        get {
            guard let data = defaults.data(forKey: key) else { return WebPolicy() }
            return (try? JSONDecoder().decode(WebPolicy.self, from: data)) ?? WebPolicy()
        }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
}

public struct DecisionInput: Encodable, Sendable {
    public let resource: Values
    public let projects: [Values]
    public let repository: Bool

    public init(resource: Values, projects: [Values], repository: Bool) {
        self.resource = resource
        self.projects = projects
        self.repository = repository
    }
}

public struct ProjectMatch: Codable, Sendable, Equatable {
    public let topic: Double
    public let useful: Double
    public let focus: Double?
    public init(topic: Double, useful: Double, focus: Double? = nil) {
        self.topic = topic
        self.useful = useful
        self.focus = focus
    }

    public func strong(strict: Bool) -> Bool {
        topic >= (strict ? 0.96 : 0.90) && useful >= (strict ? 0.95 : 0.85)
    }

    var possible: Bool { topic >= 0.65 && useful >= 0.60 }
}

public struct WebVerdict: Sendable {
    public let matches: [ProjectMatch]
    public let importance: Double
    public let research: Double
    public let covered: Bool
    public init(matches: [ProjectMatch], importance: Double, research: Double, covered: Bool) {
        self.matches = matches
        self.importance = importance
        self.research = research
        self.covered = covered
    }
}

public protocol DecisionServing: Sendable {
    var decisionModelSetting: ModelSetting? { get }
    func evaluate(_ input: DecisionInput) async throws -> WebVerdict
}

public extension DecisionServing {
    var decisionModelSetting: ModelSetting? { nil }
}

public struct ResourceLink: Codable, Sendable, Equatable, Identifiable {
    public enum Origin: String, Codable, Sendable { case manual, automatic, accepted }
    public let id: UUID
    public let origin: Origin
    public let match: ProjectMatch?
    public let date: Date
}

public extension WorkspaceRecord {
    var resourceLinks: [ResourceLink] { values.webDecoded("resourceLinks") ?? [] }
    var resourceProjects: Set<UUID> {
        var result = Set(resourceLinks.map(\.id))
        if let projectID { result.insert(projectID) }
        return result
    }
    var webSuggestions: [ResourceLink] { values.webDecoded("webSuggestions") ?? [] }
    var rejectedProjects: Set<UUID> { values.webDecoded("resourceExcluded") ?? [] }
    var needsWebWork: Bool { values["fetchPending"] != nil || values["webJob"] != nil }
    var suggestsResearch: Bool { values["webResearch"] == "suggest" }
    var hasWebSuggestion: Bool { suggestsResearch || !webSuggestions.isEmpty }
    var researchReason: String? { suggestsResearch ? values["webResearchReason"] : nil }
    var linkReason: String? { webSuggestions.isEmpty ? nil : values["webLinkReason"] }
    var webSuggestionMessage: String {
        let name = String(webTitle.prefix(48))
        if suggestsResearch {
            let heading = webSuggestions.isEmpty ? "建议调研「\(name)」" : "「\(name)」有调研和关联建议"
            return heading + (researchReason.map { "\n" + $0 } ?? "")
        }
        return "「\(name)」有项目关联建议" + (linkReason.map { "\n" + $0 } ?? "")
    }
    var researchProject: UUID? { values["webProject"].flatMap(UUID.init(uuidString:)) }
    var canAnalyze: Bool {
        guard values["sourceURL"] != nil else { return false }
        return webResource == .repository || ["sourceDescription", "sourceText", "sourceTitle"].contains {
            !(values[$0] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

extension Dictionary where Key == String, Value == String {
    func webDecoded<T: Decodable>(_ key: String) -> T? {
        guard let text = self[key] else { return nil }
        return try? JSONDecoder().decode(T.self, from: Data(text.utf8))
    }

    mutating func webEncode<T: Encodable & Collection>(_ key: String, _ items: T) throws {
        self[key] = items.isEmpty ? nil : String(decoding: try JSONEncoder().encode(items), as: UTF8.self)
    }
}

extension Draft {
    mutating func resetWebLinks() {
        let links: [ResourceLink] = values.webDecoded("resourceLinks") ?? []
        let manual = links.filter { $0.origin != .automatic }
        if let data = try? JSONEncoder().encode(manual) {
            values["resourceLinks"] = manual.isEmpty ? nil : String(decoding: data, as: UTF8.self)
        }
        values["resourceExcluded"] = nil
        values["browserTitle"] = nil
        values["excerpt"] = nil
        values["webSuggestions"] = nil
    }
}

public extension Workspace {
    @discardableResult
    func dismissWebResearch(_ row: WorkspaceRecord) async throws -> WorkspaceRecord {
        guard row.id.feature == feature(.bookmarks)?.id, row.suggestsResearch else { throw WorkspaceError.unavailable }
        var draft = Draft(editing: row)
        draft.preservesUpdateDate = true
        draft.values["webResearch"] = "dismissed"
        draft.values["webResearchReason"] = nil
        return try await save(draft)
    }

    func changeResource(_ row: WorkspaceRecord, project: UUID, origin: ResourceLink.Origin?) async throws -> WorkspaceRecord {
        guard row.id.feature == feature(.bookmarks)?.id, origin != .automatic else { throw WorkspaceError.unavailable }
        if let origin {
            let target = try await webProject(project)
            if origin == .accepted && target.projectStage == .completed { throw WorkspaceError.conflict }
        }
        var draft = Draft(editing: row)
        draft.preservesUpdateDate = true
        var links = row.resourceLinks.filter { $0.id != project }
        var excluded = row.rejectedProjects
        if let origin {
            excluded.remove(project)
            if project != row.projectID {
                let match = row.webSuggestions.first { $0.id == project }?.match
                links.append(ResourceLink(id: project, origin: origin, match: match, date: Date()))
            }
        } else {
            if project == row.projectID { draft.values["projectID"] = nil }
            excluded.insert(project)
        }
        try draft.values.webEncode("resourceLinks", links)
        try draft.values.webEncode("resourceExcluded", excluded)
        try draft.values.webEncode("webSuggestions", row.webSuggestions.filter { $0.id != project })
        return try await save(draft)
    }

    func undoWebLinks(_ row: WorkspaceRecord, projects: Set<UUID>) async throws -> WorkspaceRecord {
        guard row.id.feature == feature(.bookmarks)?.id else { throw WorkspaceError.unavailable }
        let automatic = Set(row.resourceLinks.filter { $0.origin == .automatic }.map(\.id))
        guard !projects.isEmpty, projects.isSubset(of: automatic) else { throw WorkspaceError.conflict }
        var draft = Draft(editing: row)
        draft.preservesUpdateDate = true
        try draft.values.webEncode("resourceLinks", row.resourceLinks.filter { !projects.contains($0.id) })
        try draft.values.webEncode("resourceExcluded", row.rejectedProjects.union(projects))
        return try await save(draft)
    }

    func webProject(_ key: UUID) async throws -> WorkspaceRecord {
        guard let owner = feature(.projects), let reader = owner.reader as? any RecordBatchReading,
              let project = try await reader.records(keys: [key]).first else { throw WorkspaceError.conflict }
        return project
    }

    func matchWebPage(_ row: WorkspaceRecord, only project: UUID? = nil) async throws -> WorkspaceRecord {
        let policy = webSettings.policy
        guard row.id.feature == feature(.bookmarks)?.id, policy.matchProjects, let decision, let owner = feature(.projects),
              row.values["webCategory"] != nil, collectionAI.webEnabled else { throw WorkspaceError.unavailable }
        let keys = policy.candidateKeys(for: row, only: project)
        var items = [WorkspaceRecord]()
        if !keys.isEmpty {
            if let reader = owner.reader as? any RecordBatchReading {
                items = try await reader.records(keys: keys)
            } else {
                items = try await owner.reader.list(query: "").filter { keys.contains($0.id.key) }
            }
        }
        let candidates = WebRanking.candidates(for: row, projects: items.filter { $0.projectStage != .completed }, policy: policy)
        let repository = project == nil && policy.assessRepository(row)
        guard !candidates.isEmpty || repository else {
            if project != nil || row.values["webJob"] == nil && row.values["webIssue"] == nil { return row }
            var done = Draft(editing: row)
            done.values["webJob"] = nil
            if done.values["webIssue"] != nil { Enrichment.clearWebFailure(&done.values) }
            done.preservesUpdateDate = true
            return try await save(done)
        }
        var profile = row.values.filter { ["insight","insightTags","webCategory","webTopics","webUses","webTech","webHighlights"].contains($0.key) }
        if repository { profile["research"] = row.values["webResearchReason"] }
        if !candidates.isEmpty { profile["match"] = row.values["webLinkReason"] }
        let input = DecisionInput(resource: profile, projects: candidates.map { WebRanking.profile($0, policy: policy) },
                                  repository: repository)
        guard policy == webSettings.policy, collectionAI.webEnabled else {
            throw WorkspaceError.invalid(L10n.text("项目匹配设置已变更，请重新匹配。"))
        }
        try Task.checkCancellation()
        let result = try await decision.evaluate(input)
        try Task.checkCancellation()
        guard policy == webSettings.policy, collectionAI.webEnabled else {
            throw WorkspaceError.invalid(L10n.text("项目匹配设置已变更，请重新匹配。"))
        }
        guard result.matches.count == candidates.count else { throw WorkspaceError.invalid(L10n.text("项目匹配结果不完整。")) }
        var draft = Draft(editing: row)
        draft.preservesUpdateDate = true
        var links = row.resourceLinks
        var added = Set<UUID>()
        var suggestions = row.webSuggestions.filter { project != nil && $0.id != project }
        let linked = row.resourceProjects
        let proposals = zip(candidates, result.matches).filter { !linked.contains($0.0.id.key) && $0.1.possible }
        if !proposals.isEmpty {
            guard let reader = owner.reader as? any RecordBatchReading else { throw WorkspaceError.conflict }
            let revisions = Dictionary(uniqueKeysWithValues: proposals.map { ($0.0.id.key, $0.0.revision) })
            let current = try await reader.records(keys: Set(revisions.keys))
            guard current.count == proposals.count, current.allSatisfy({ revisions[$0.id.key] == $0.revision }) else {
                throw WorkspaceError.conflict
            }
        }
        for (candidate, match) in proposals {
            let key = candidate.id.key
            let automatic = policy.autoLink && match.strong(strict: policy.strict) && project == nil
            let link = ResourceLink(id: key, origin: automatic ? .automatic : .accepted, match: match, date: Date())
            if automatic {
                links.append(link)
                added.insert(key)
            } else { suggestions.append(link) }
        }
        try draft.values.webEncode("resourceLinks", links)
        try draft.values.webEncode("webSuggestions", suggestions)
        draft.values["webImportance"] = String(result.importance)
        if repository {
            draft.values["webResearch"] = result.research >= 1.6 && !result.covered ? "suggest" : nil
        }
        draft.values["webJob"] = nil
        if draft.values["webIssue"] != nil { Enrichment.clearWebFailure(&draft.values) }
        guard policy == webSettings.policy, collectionAI.webEnabled else {
            throw WorkspaceError.invalid(L10n.text("项目匹配设置已变更，请重新匹配。"))
        }
        try Task.checkCancellation()
        return try await save(draft, reportingWebLinks: added)
    }
}

public enum WebRanking {
    static func profile(_ project: WorkspaceRecord, policy: WebPolicy) -> Values {
        var fields = ["name": String(project.title.prefix(100)), "stage": project.projectStage.rawValue]
        if policy.includeGoal { fields["goal"] = project.values["goal"].map { String($0.prefix(300)) } }
        if policy.includeNext { fields["next"] = project.values["next"].map { String($0.prefix(200)) } }
        return fields
    }

    static func terms(_ text: String) -> Set<String> {
        var words = Set<String>()
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, _, _, _ in
            if let word, word.count > 1 { words.insert(word.lowercased()) }
        }
        return words
    }

    static func candidates(for row: WorkspaceRecord, projects: [WorkspaceRecord], policy: WebPolicy) -> [WorkspaceRecord] {
        guard !projects.isEmpty else { return [] }
        let keywords = terms(row.matchText)
        return projects.map { item in
            (item, terms(profile(item, policy: policy).values.joined(separator: " ") + " " + item.values.projectTopics).intersection(keywords).count)
        }.sorted { $0.1 > $1.1 }.prefix(8).map(\.0)
    }

    public static func history(for project: WorkspaceRecord, rows: [WorkspaceRecord], policy: WebPolicy) -> [WorkspaceRecord] {
        let words = terms(profile(project, policy: policy).values.joined(separator: " ") + " " + project.values.projectTopics)
        return rows.compactMap { row -> (WorkspaceRecord, Int)? in
            guard row.values["webCategory"] != nil, !row.needsWebWork, !row.resourceProjects.contains(project.id.key),
                  !row.rejectedProjects.contains(project.id.key) else { return nil }
            let score = terms(row.matchText).intersection(words).count
            return score > 0 ? (row, score) : nil
        }.sorted { $0.1 > $1.1 }.map(\.0)
    }
}

private extension WorkspaceRecord {
    var matchText: String {
        ["sourceTitle","insight","insightTags","webTopics","webTech","webUses"].compactMap { values[$0] }.joined(separator: " ")
    }
}
