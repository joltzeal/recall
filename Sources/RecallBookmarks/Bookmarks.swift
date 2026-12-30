import Foundation
import RecallContracts
import RecallPlatform

public enum Bookmarks {
    public static let module = Module(id: "bookmarks", migrations: CollectionName.bookmarks.migrations + [
        BookmarkRepository.assets, BookmarkRepository.sharedFiles, BookmarkRepository.posts, BookmarkRepository.profiles,
        BookmarkRepository.folders, BookmarkRepository.webPageText, BookmarkRepository.filing
    ]) { services in
        let store = DocumentStore(.bookmarks, storage: services.storage) { fields in
            if let rating = fields["rating"], !["1", "2", "3", "4", "5"].contains(rating) {
                throw WorkspaceError.invalid(L10n.text("评分范围为 1 至 5 星。"))
            }
            let title = fields["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if fields["url"] == nil, let kind = fields["collectionKind"].flatMap(CollectionKind.init),
               kind != .repository && kind != .web {
                let body = (fields["body"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = kind == .text ? String(body.prefix(80).prefix { !$0.isNewline }) : fields["assetName"] ?? ""
                guard !fallback.isEmpty else { throw WorkspaceError.invalid(L10n.text("请添加文件或文字。")) }
                classify(&fields, kind: kind)
                return (title.isEmpty ? fallback : title, kind.label)
            }
            let address = (fields["url"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
                  ["https", "http"].contains(scheme), let host = url.host, !host.isEmpty else {
                throw WorkspaceError.invalid(L10n.text("请填写有效的 HTTP 或 HTTPS 链接。"))
            }
            guard !address.contains(where: \.isWhitespace) else {
                throw WorkspaceError.invalid(L10n.text("请单独填写一个链接。"))
            }
            fields["url"] = address
            if let source = fields["sourceURL"], source != address { Enrichment.invalidateSource(&fields) }
            classify(&fields, kind: .link(address))
            let profileTitle = XProfileLink(url).map { $0.usesID ? L10n.text("X 用户 %@", $0.identifier) : "@" + $0.identifier }
            let fallback = fields["browserTitle"].flatMap { $0.isEmpty ? nil : $0 } ?? profileTitle ?? CapturedLink.repository(url) ?? host
            let derived = fields["sourceTitle"] ?? ""
            return (title.isEmpty ? (derived.isEmpty ? fallback : derived) : title, address)
        }
        let repository = BookmarkRepository(store: store, storage: services.storage)
        return Feature(id: "bookmarks", title: L10n.text("收藏"), symbol: .bookmark, fields: [
            Field("url", L10n.text("链接"), kind: .copyable, required: true, placeholder: "https://"),
            Field("title", L10n.text("标题"), placeholder: L10n.text("留空时使用来源标题")),
            Field("thought", L10n.text("我的想法"), kind: .multiline),
            Field("tags", L10n.text("标签"), kind: .tags),
            Field("projectID", L10n.text("关联项目"), kind: .project)
        ], reader: repository, writer: repository, layout: .bookmarks, writing: .summary(["title", "url", "thought"]))
    }

    static func classify(_ fields: inout Values, kind: CollectionKind) {
        if fields.webResource?.isWebPage == true { fields["sourceText"] = nil }
        fields["collectionKind"] = kind.rawValue
        fields["kindLabel"] = L10n.searchTerms(kind.labelKey)
        var tags = [String]()
        if let url = fields["url"].flatMap(URL.init(string:)), let host = url.host {
            if XPostLink(url) != nil || XProfileLink(url) != nil {
                let topics = (fields["sourceTags"] ?? "").components(separatedBy: " · ")
                fields["autoTags"] = NoteTags.parse((topics + ["X"]).joined(separator: " ")).prefix(24).joined(separator: " ")
                return
            }
            tags.append(kind == .repository ? "GitHub" : host)
            tags += (fields["sourceTags"] ?? "").components(separatedBy: " · ").map { $0.replacingOccurrences(of: " ", with: "-") }
            let path = CapturedLink.repository(url) ?? url.deletingPathExtension().path
            tags += path.split(separator: "/").reversed().filter {
                (2...36).contains($0.count) && $0.contains(where: \.isLetter)
            }.prefix(3).map(String.init)
        }
        if let name = fields["assetName"], kind != .folder {
            let suffix = (name as NSString).pathExtension
            if !suffix.isEmpty { tags.append(suffix.uppercased()) }
        }
        tags += NoteTags.parse(fields["visualTags"] ?? "")
        let keys = ["title", "sourceTitle", "assetName", "thought", "body", "assetText", "sourceDescription", "sourceText"]
        let text = keys.compactMap { fields[$0].map { String($0.prefix(1500)) } }.joined(separator: " ")
        var counts = [String: Int]()
        var words = [String]()
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { word, _, _, _ in
            guard let word, (2...32).contains(word.count), word.contains(where: \.isLetter) else { return }
            if counts[word] == nil { words.append(word) }
            counts[word, default: 0] += 1
        }
        tags += words.sorted { counts[$0, default: 0] > counts[$1, default: 0] }
        let excluded = Set(NoteTags.parse(fields["excludedTags"] ?? "").map { $0.lowercased() })
        fields["autoTags"] = NoteTags.parse(tags.joined(separator: " "))
            .filter { !excluded.contains($0.lowercased()) }.prefix(8).joined(separator: " ")
    }
}
