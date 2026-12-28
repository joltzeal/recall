import Foundation
import RecallContracts

/// Maps a collection record to the same optional sections for all providers.
struct CollectionPresentation {
    struct Fact: Equatable {
        let key: String
        let text: String
    }

    let title: String
    let source: String
    let openTitle: String
    let url: URL?
    let thumbnail: CGFloat?
    let isWebPage: Bool
    let facts: [Fact]
    let summary: String
    let generated: Bool
    let highlights: [String]
    let tags: [String]
    let metadata: [Fact]

    init(_ row: WorkspaceRecord) {
        let address = row.values["url"].flatMap(URL.init(string:))
        url = address?.host != nil && ["http", "https"].contains(address?.scheme?.lowercased()) ? address : nil
        let resource = row.webResource
        isWebPage = resource?.isWebPage == true
        let repo = resource == .repository
        let site = row.values["meta.site"] ?? address?.host ?? row.collectionKind.label
        let author = repo ? address?.pathComponents.dropFirst().first : row.values["meta.author"]
        let publisher = repo ? "GitHub" : site
        source = [publisher, author].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  /  ")
        if repo, row.value("title").isEmpty, let name = row.webTitle.split(separator: "/").last {
            title = String(name)
        } else {
            title = row.values["providerTitle"] ?? row.webTitle
        }
        switch resource {
        case .repository: openTitle = L10n.text("打开仓库")
        case .post: openTitle = L10n.text("打开原文")
        case .profile: openTitle = row.xProfileLink?.tab.map { L10n.text("打开%@页", $0.label) } ?? L10n.text("打开主页")
        case .youtube, .bilibili: openTitle = L10n.text("观看视频")
        case .article, .wechat, .documentation: openTitle = L10n.text("阅读原文")
        default: openTitle = L10n.text("打开链接")
        }
        thumbnail = row.hasXCard || row.values["previewAspect"] == nil ? nil : row.collectionAspect
        var fields = row.webAttributes.compactMap { key, text -> Fact? in
            guard !["author", "site"].contains(key), text != "NOASSERTION" else { return nil }
            switch key {
            case "updated", "published": return Fact(key: key, text: String(text.prefix(10)))
            case "repositories": return Fact(key: key, text: text + L10n.text(" 个仓库"))
            case "followers": return Fact(key: key, text: text + L10n.text(" 位关注者"))
            default: return Fact(key: key, text: text)
            }
        }
        if let bytes = Int64(row.value("assetSize")) {
            fields.append(Fact(key: "size", text: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))
        }
        if let seconds = Double(row.value("assetDuration")), seconds.isFinite, seconds >= 0 {
            fields.append(Fact(key: "duration", text: Duration.seconds(min(seconds, 1e9)).formatted(.time(pattern: .hourMinuteSecond))))
        }
        if !row.stars.isEmpty { fields.append(Fact(key: "rating", text: row.stars)) }
        facts = fields.filter { $0.key != "updated" }
        let insight = row.value("insight").trimmingCharacters(in: .whitespacesAndNewlines)
        generated = !insight.isEmpty
        let description = row.values["providerSubtitle"] ?? row.value("sourceDescription")
        summary = generated ? insight : (row.hasXCard || description == title ? "" : description)
        var seen: Set<String> = [summary]
        highlights = ["webHighlights", "webUses"].flatMap { row.value($0).split(separator: "\n") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        let language = row.value("meta.language").lowercased()
        let host = address?.host?.lowercased()
        tags = row.collectionTags.filter { $0.lowercased() != language && $0.lowercased() != host }
        let extra = [(L10n.text("来源网址"), "url"), (L10n.text("文件名"), "assetName"), (L10n.text("文件夹"), "collectionFolder"),
                     (L10n.text("来源更新"), "meta.updated"), (L10n.text("分类"), "webCategory"), (L10n.text("主题"), "webTopics"),
                     (L10n.text("技术栈"), "webTech"), (L10n.text("来源属性"), "providerAttributes")]
        metadata = extra.compactMap { label, key in
            guard let text = row.values[key], !text.isEmpty, text != row.webTitle else { return nil }
            return Fact(key: label, text: text)
        }
    }
}
