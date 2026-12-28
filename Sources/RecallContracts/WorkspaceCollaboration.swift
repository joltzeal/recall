import Foundation

extension Feature {
    /// Only text fields already declared for writing are eligible for draft proposals.
    private var draftFields: [Field] {
        guard let writing else { return [] }
        return fields.filter { field in
            guard writing.sourceFields.contains(field.id) else { return false }
            switch field.kind {
            case .text, .multiline, .copyable: return true
            default: return false
            }
        }
    }

    package var projection: KnowledgeProjection? {
        guard let writing, !draftFields.isEmpty else { return nil }
        let allowed = draftFields
        var shared = fields.filter { field in
            switch field.kind {
            case .day, .stage, .tags, .noteKind: return true
            default: return allowed.contains { $0.id == field.id }
            }
        }
        if layout.captureLabel != nil { shared += Enrichment.insightFields }
        if layout == .bookmarks {
            shared += Enrichment.sourceFields + [
                Field("excerpt", L10n.text("选中摘录")), Field("webCategory", L10n.text("网页类别")), Field("webTopics", L10n.text("主题")), Field("webUses", L10n.text("使用场景")),
                Field("webTech", L10n.text("技术栈")), Field("webHighlights", L10n.text("知识点")), Field("webAliases", L10n.text("同义词")),
                Field("kindLabel", L10n.text("分类")), Field("autoTags", L10n.text("自动标签"), kind: .tags),
                Field("assetName", L10n.text("文件名")), Field("body", L10n.text("正文")), Field("assetText", L10n.text("文件文字")),
                Field("annotation", L10n.text("批注")), Field("stackName", L10n.text("堆叠")), Field("collectionFolder", L10n.text("收藏文件夹")),
                Field("providerTitle", L10n.text("展示标题")), Field("providerSubtitle", L10n.text("副标题")),
                Field("providerName", L10n.text("处理规则")), Field("providerCategory", L10n.text("类别")),
                Field("providerTags", L10n.text("规则标签"), kind: .tags), Field("providerAttributes", L10n.text("来源属性"))
            ]
        }
        return KnowledgeProjection(feature: id, label: title, fields: shared,
                                   output: writing.output, outputLabel: writing.label)
    }

    func source(for row: WorkspaceRecord) -> CollaborationSource? {
        projection?.source(for: row)
    }
}

extension Workspace {
    package func assistantSearch(_ query: String) async throws -> [CollaborationSource] {
        let matches = try await collaborationSources(matching: query)
        guard matches.isEmpty else { return matches }
        let keywords = SearchTerms.words(in: query)
        guard !keywords.isEmpty else { return [] }
        return try await collaborationSources(matching: keywords.joined(separator: " "))
    }

    package func assistantRows(_ layout: FeatureLayout) async throws -> [WorkspaceRecord] {
        guard [.tasks, .projects, .bookmarks, .notes].contains(layout),
              let feature = feature(layout) else { return [] }
        return try await feature.reader.list(query: "")
    }

    package func assistantSource(_ id: RecordID) async throws -> CollaborationSource? {
        if let knowledge, id.feature == KnowledgeItem.feature || knowledge.indexed.contains(id.feature) {
            return try await knowledge.source(for: id, project: nil)
        }
        guard let feature = self[id.feature], feature.searchable,
              let row = try await feature.reader.list(query: "").first(where: { $0.id == id }) else { return nil }
        return collaborationSource(for: row)
    }

    public func collaborationSource(for row: WorkspaceRecord) -> CollaborationSource? {
        self[row.id.feature]?.source(for: row)
    }

    public func collaborationSources(matching query: String, excluding id: RecordID? = nil,
                                     project: UUID? = nil, semantic: Bool = false) async throws -> [CollaborationSource] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var matches = try await knowledge?.search(query, project: project, excluding: id,
                                                  semantic: semantic, limit: 80) ?? []
        // Read each collection once even for a long list of search terms.
        for feature in features where feature.searchable && feature.writing != nil && knowledge?.indexed.contains(feature.id) != true {
            try Task.checkCancellation()
            for row in try await feature.reader.list(query: "") where row.id != id {
                try Task.checkCancellation()
                guard let source = feature.source(for: row) else { continue }
                if terms.isEmpty || terms.contains(where: source.text.localizedStandardContains) {
                    matches.append(source)
                }
            }
        }
        return matches
    }

    public func relatedSources(to source: CollaborationSource, project: UUID? = nil) async throws -> [CollaborationSource] {
        let query = discoveryTerms(for: source).joined(separator: " ")
        let links = try await knowledge?.links(to: source.id, project: project) ?? []
        var results = links.map(\.source)
        let linked = Set(results.map(\.id))
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let found = try await collaborationSources(matching: query, excluding: source.id, project: project)
            results += found.filter { !linked.contains($0.id) }
        }
        return results
    }
}
