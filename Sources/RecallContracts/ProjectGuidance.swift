import Foundation

/// A recommendation is derived from the current projects. A local match never leaves this device.
package struct ProjectGuidance: Sendable {
    package struct Proposal: Identifiable, Sendable {
        package let id: UUID
        package let title: String
        package let reason: String
        package let local: Bool
    }

    package let proposals: [Proposal]
    package let research: Bool
    package var pending: Bool { research || !proposals.isEmpty }

    package init(row: WorkspaceRecord, projects: [WorkspaceRecord], policy: WebPolicy) {
        guard !row.needsWebWork else {
            proposals = []
            research = false
            return
        }
        let linked = row.resourceProjects
        let excluded = row.rejectedProjects
        let available = projects.filter {
            $0.projectStage != .completed && !linked.contains($0.id.key) && !excluded.contains($0.id.key)
        }
        let decisions = row.webSuggestions.compactMap { link -> Proposal? in
            guard let target = available.first(where: { $0.id.key == link.id }) else { return nil }
            let reason = row.linkReason ?? link.match.map {
                L10n.text("主题相关度 %@% · 资料适用度 %@%", "\(Int($0.topic * 100))", "\(Int($0.useful * 100))")
            } ?? L10n.text("内容与项目主题相关。")
            return Proposal(id: link.id, title: target.title, reason: reason, local: false)
        }
        if !decisions.isEmpty {
            proposals = decisions
        } else if linked.isEmpty, excluded.isEmpty, let local = Self.localMatch(row, projects: available, policy: policy) {
            proposals = [local]
        } else {
            proposals = []
        }
        // Keep the model's raw recommendation available for manual research.
        research = row.suggestsResearch && policy.research && linked.isEmpty && excluded.isEmpty && proposals.isEmpty
    }

    package static func pending(in rows: [WorkspaceRecord], projects: [WorkspaceRecord],
                                policy: WebPolicy) async throws -> [RecordID: ProjectGuidance] {
        var result = [RecordID: ProjectGuidance]()
        for row in rows where row.values["webCategory"] != nil || row.hasWebSuggestion {
            try Task.checkCancellation()
            let guidance = ProjectGuidance(row: row, projects: projects, policy: policy)
            if guidance.pending { result[row.id] = guidance }
        }
        return result
    }

    private static func localMatch(_ row: WorkspaceRecord, projects: [WorkspaceRecord], policy: WebPolicy) -> Proposal? {
        guard !projects.isEmpty else { return nil }
        let primary = WebRanking.terms(["insightTags", "webTech", "webTopics", "tags", "webCategory"]
            .compactMap { row.values[$0] }.joined(separator: " "))
        let context = WebRanking.terms(row.webTitle + " " + (row.values["insight"] ?? ""))
        let generic: Set<String> = ["研究", "工具", "项目", "资料", "开发", "学习", "技术", "分析", "测试", "应用",
                                    "管理", "文档", "笔记", "调研", "项目组", "github", "project", "the", "and", "for"]
        var best: Proposal?
        var highest = 0
        for project in projects {
            // A completed decision takes precedence over a keyword hit on an authorized project.
            if row.values["webImportance"] != nil && policy.projects.contains(project.id.key) { continue }
            let terms = WebRanking.terms(project.title + " " + project.values.projectTopics).subtracting(generic)
            let hits = terms.intersection(primary)
            let supporting = terms.intersection(context)
            guard !hits.isEmpty || supporting.count >= 2 || (!supporting.isEmpty && terms.count == 1) else { continue }
            let score = hits.count * 3 + supporting.count
            guard score > highest else { continue }
            highest = score
            let words = hits.union(supporting).sorted().prefix(3).map { word in
                project.title.range(of: word, options: .caseInsensitive).map { String(project.title[$0]) } ?? word
            }
            best = Proposal(id: project.id.key, title: project.title,
                            reason: L10n.text("收藏与项目资料都包含「%@」。", "\(words.joined(separator: "、"))"), local: true)
        }
        return best
    }
}
