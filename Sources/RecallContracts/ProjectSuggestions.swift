import Foundation

/// Local ranking only. Values used here are independent of model authorization.
package struct ProjectSuggestion: Identifiable, Sendable {
    package let row: WorkspaceRecord
    package let project: WorkspaceRecord
    package let reason: String
    let score: Int
    package var id: RecordID { row.id }

    private static let common: Set<String> = [
        "资料", "收藏", "研究", "工具", "项目", "记录", "开发", "笔记", "学习", "技术", "管理", "使用",
        "测试", "分析", "应用", "文档", "平台", "软件", "完成", "支持", "视频", "github", "project", "the",
        "for", "with", "www", "https", "http", "com", "and"
    ]

    struct Topics {
        let project: WorkspaceRecord
        let keywords: Set<String>
        let detail: Set<String>
        let phrases: Set<String>

        init(_ project: WorkspaceRecord) {
            self.project = project
            let fields = ["aliases", "tags", "projectKind"].compactMap { project.values[$0] }
            let values = project.values.projectProperties.filter { !$0.localOnly }.map(\.value)
            let labels = ([project.title] + fields + values).joined(separator: " ")
            keywords = WebRanking.terms(labels).subtracting(common)
            // Word boundaries of Chinese compounds can change with the surrounding sentence.
            let names = labels.lowercased().components(separatedBy: .whitespacesAndNewlines.union(.punctuationCharacters))
            phrases = Set(names.filter { name in
                (2...48).contains(name.count) && name.unicodeScalars.contains { $0.properties.isIdeographic }
            }).subtracting(common)
            let words = ["goal", "summary"].compactMap { project.values[$0] }.joined(separator: " ")
            detail = WebRanking.terms(String(words.prefix(1024))).subtracting(common).subtracting(keywords)
        }

        func match(_ row: WorkspaceRecord, evidence: Evidence) -> ProjectSuggestion? {
            guard project.projectStage != .completed, !row.resourceProjects.contains(project.id.key),
                  !row.rejectedProjects.contains(project.id.key), !row.needsWebWork else { return nil }
            let primary = evidence.words.intersection(keywords).union(phrases.filter { evidence.text.contains($0) })
            let secondary = evidence.words.intersection(detail)
            guard !primary.isEmpty || secondary.count >= 2 else { return nil }
            let hits = (primary.sorted() + secondary.sorted()).prefix(3)
            let reason = "共同关键词 · " + hits.joined(separator: "、")
            return ProjectSuggestion(row: row, project: project, reason: reason, score: primary.count * 4 + secondary.count)
        }
    }

    struct Evidence {
        let text: String
        let words: Set<String>

        init(_ row: WorkspaceRecord) {
            let keys = ["tags", "summary", "body", "thought", "insight", "insightTags", "sourceTitle",
                        "webTech", "webTopics", "webCategory", "annotation", "assetName", "autoTags", "sourceTags"]
            let fields = keys.compactMap { row.values[$0].map { String($0.prefix(2048)) } }
            text = ([row.title] + fields).joined(separator: " ").lowercased()
            words = WebRanking.terms(text)
        }
    }

    package static func inbox(_ rows: [WorkspaceRecord], projects: [WorkspaceRecord]) async throws -> [RecordID: Self] {
        let topics = projects.filter { $0.projectStage != .completed }.map(Topics.init)
        guard !topics.isEmpty else { return [:] }
        var result = [RecordID: Self]()
        for row in rows where row.resourceProjects.isEmpty {
            try Task.checkCancellation()
            let evidence = Evidence(row)
            result[row.id] = topics.compactMap { $0.match(row, evidence: evidence) }.max { $0.score < $1.score }
        }
        return result
    }
}

package extension Workspace {
    func projectSuggestions(for project: WorkspaceRecord) async throws -> [ProjectSuggestion] {
        guard let board = feature(.board), project.projectStage != .completed else { return [] }
        let topics = ProjectSuggestion.Topics(project)
        let linked = try await noteArchive?.related(to: project.id) ?? []
        let rows = try await board.reader.list(query: "")
        var result = [ProjectSuggestion]()
        for row in rows {
            try Task.checkCancellation()
            guard let layout = self[row.id.feature]?.layout, [.notes, .tasks, .bookmarks].contains(layout),
                  layout == .bookmarks || row.projectID == nil, !linked.contains(row.id) else { continue }
            if let item = topics.match(row, evidence: ProjectSuggestion.Evidence(row)) { result.append(item) }
        }
        return result.sorted { $0.score > $1.score }
    }

    @discardableResult
    func respond(to suggestion: ProjectSuggestion, accept: Bool) async throws -> WorkspaceRecord {
        let item = suggestion.row
        let project = suggestion.project
        let key = project.id.key
        guard let layout = self[item.id.feature]?.layout, [.notes, .tasks, .bookmarks].contains(layout),
              !item.resourceProjects.contains(key),
              try await webProject(key).revision == project.revision else { throw WorkspaceError.conflict }
        if layout == .bookmarks {
            return try await changeResource(item, project: key, origin: accept ? .accepted : nil)
        }
        guard item.projectID == nil else { throw WorkspaceError.conflict }
        var draft = Draft(editing: item)
        if accept {
            draft.values["projectID"] = key.uuidString
        } else {
            draft.preservesUpdateDate = true
            try draft.values.webEncode("resourceExcluded", item.rejectedProjects.union([key]))
        }
        return try await save(draft)
    }
}
