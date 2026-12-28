import Foundation

public struct RecallMatches: Sendable {
    public var records = [WorkspaceRecord]()
    public var reasons = [RecordID: String]()
    public var documents = [CollaborationSource]()
    public var documentsFailed = false
}

public enum SearchTerms {
    public static func words(in text: String) -> [String] {
        let input = String(text.prefix(512))
        let ignored: Set<String> = ["之前", "那个", "一个", "这个", "帮我", "可以", "找到", "以前", "什么",
                                    "哪里", "上次", "保存", "收藏", "链接", "项目", "资料", "笔记", "待办", "正文",
                                    "https", "http", "www", "com", "the", "and", "for", "with"]
        var terms = [String]()
        var seen = Set<String>()
        func add(_ word: String) {
            let folded = word.lowercased()
            if word.count > 1, !ignored.contains(folded), seen.insert(folded).inserted { terms.append(word) }
        }
        input.enumerateSubstrings(in: input.startIndex..., options: .byWords) { word, _, _, stop in
            if let word { add(word) }
            if terms.count == 16 { stop = true }
        }
        // Chinese compounds may be segmented differently in a sentence and a short title.
        for (left, right) in zip(input, input.dropFirst()) where left.isIdeographic && right.isIdeographic {
            add(String([left, right]))
            if terms.count >= 24 { break }
        }
        return terms
    }
}

private extension Character {
    var isIdeographic: Bool { unicodeScalars.first?.properties.isIdeographic == true }
}

extension Workspace {
    public func discoveryTerms(for source: CollaborationSource) -> [String] {
        var input = source.title
        let lines = source.text.prefix(4096).split(separator: "\n").map(String.init)
        if self[source.id.feature]?.layout == .bookmarks,
           let line = lines.first(where: { $0.hasPrefix("https://") || $0.hasPrefix("http://") }),
           let url = URL(string: line) {
            if input.lowercased() == url.host?.lowercased() { input = "" }
            input += " " + (url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent)
        }
        let labels = Set((Enrichment.insightFields + Enrichment.sourceFields).map(\.label) + ["我的想法", "标签", "正文"])
        for (label, value) in zip(lines, lines.dropFirst()) where labels.contains(label) {
            input += " " + value.prefix(90)
        }
        return Array(SearchTerms.words(in: input).prefix(16))
    }

    public func recall(_ query: String, type: FeatureID? = nil, project: SearchProject = .all,
                       context: UUID? = nil, semantic: Bool = false) async throws -> RecallMatches {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = RecallMatches()
        result.records = try await search(text, type: type, project: project)
        guard !text.isEmpty, let knowledge else { return result }
        var phrase = text
        let calendar = Calendar.current
        var interval: DateInterval?
        for (label, unit, offset) in [("上个月", Calendar.Component.month, -1), ("上月", .month, -1),
                                      ("本月", .month, 0), ("上周", .weekOfYear, -1), ("本周", .weekOfYear, 0),
                                      ("昨天", .day, -1), ("今天", .day, 0)] where text.hasPrefix(label) {
            let date = calendar.date(byAdding: unit, value: offset, to: Date()) ?? Date()
            interval = calendar.dateInterval(of: unit, for: date)
            phrase = String(text.dropFirst(label.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        let terms = SearchTerms.words(in: phrase)
        let keywords = terms.isEmpty ? phrase : terms.joined(separator: " ")
        if type == nil, project == .all, interval == nil {
            do {
                result.documents = try await knowledge.searchItems(keywords, project: context, limit: 80)
            } catch { result.documentsFailed = true }
        }
        if let interval {
            result.records = try await search("", type: type, project: project).filter {
                guard let date = $0.updated else { return false }
                return date >= interval.start && date < interval.end
            }
            if phrase.isEmpty { return result }
            result.records = result.records.filter { row in
                let content = collaborationSource(for: row)?.text ?? row.title
                return content.localizedStandardContains(phrase) || terms.contains(where: content.localizedStandardContains)
            }
        }
        var seen = Set(result.records.map(\.id))
        for row in result.records {
            if let reason = matchReason(row, terms: [phrase]) { result.reasons[row.id] = reason }
        }
        let history = try await sessions?.matching(terms.isEmpty ? [phrase] : terms) ?? []
        var candidates = try await knowledge.search(keywords, project: context, excluding: nil, semantic: false, limit: 120)
        if semantic, knowledge.supportsEmbedding {
            let similar = try await knowledge.search(phrase, project: context, excluding: nil, semantic: true, limit: 40)
            candidates += similar
            if type == nil, project == .all, interval == nil {
                var documents = Set(result.documents.map(\.id))
                result.documents += similar.filter { $0.id.feature == KnowledgeItem.feature && documents.insert($0.id).inserted }
            }
        }
        let historySet = Set(history)
        let ids = (candidates.map(\.id) + history).filter {
            (type == nil || type == $0.feature) && self[$0.feature]?.searchable == true && seen.insert($0).inserted
        }
        var byID = [RecordID: WorkspaceRecord]()
        for (feature, group) in Dictionary(grouping: ids, by: \.feature) {
            guard let reader = self[feature]?.reader as? any RecordBatchReading else { continue }
            for row in try await reader.records(keys: Set(group.map(\.key))) {
                if let interval, let date = row.updated, (date < interval.start || date >= interval.end) { continue }
                switch project {
                case .all: break
                case .project(let key):
                    guard row.resourceProjects.contains(key) || (self[feature]?.layout == .projects && row.id.key == key) else { continue }
                case .unassigned: guard row.resourceProjects.isEmpty, self[feature]?.layout != .projects else { continue }
                }
                byID[row.id] = row
            }
        }
        var ranked = [(WorkspaceRecord, Int)]()
        for id in ids {
            guard let row = byID[id] else { continue }
            let body = collaborationSource(for: row)?.text ?? row.title
            let matches = terms.filter(body.localizedStandardContains)
            let score = matches.count + matches.filter(row.title.localizedStandardContains).count
            result.reasons[id] = matchReason(row, terms: matches) ??
                (historySet.contains(id) ? "对话记录" : matches.isEmpty ? "语义相近" : "匹配 " + matches.prefix(3).joined(separator: " · "))
            ranked.append((row, score))
        }
        result.records += ranked.sorted { $0.1 > $1.1 }.map(\.0)
        return result
    }

    private func matchReason(_ row: WorkspaceRecord, terms: [String]) -> String? {
        let fields = [Field("thought", L10n.text("我的想法")), Field("summary", L10n.text("摘要")), Field("autoTags", L10n.text("自动标签")),
                      Field("annotation", L10n.text("批注")), Field("assetText", L10n.text("文件文字")), Field("assetName", L10n.text("文件名"))] +
            Enrichment.insightFields + Enrichment.sourceFields + [Field("body", L10n.text("正文")), Field("url", L10n.text("网址"))]
        for word in terms {
            for field in fields {
                guard let value = row.values[field.id] else { continue }
                guard let match = value.localizedStandardRange(of: word) else { continue }
                let start = value.index(match.lowerBound, offsetBy: -15, limitedBy: value.startIndex) ?? value.startIndex
                return field.label + " · " + value[start...].prefix(80).replacingOccurrences(of: "\n", with: " ")
            }
        }
        return nil
    }
}
