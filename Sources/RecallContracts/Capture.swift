import Foundation

public struct CapturedLink: Sendable {
    public let address: String
    public let thought: String

    func fields(original: String) -> Values {
        var values = ["url": address]
        if !thought.isEmpty {
            values["thought"] = thought
            values["captureText"] = original
        }
        return values
    }

    /// Only one standalone URL can be promoted without losing another destination.
    public init?(_ text: String) {
        let links = text.split(whereSeparator: \.isWhitespace).filter {
            let token = $0.lowercased()
            return token.hasPrefix("https://") || token.hasPrefix("http://")
        }
        guard links.count == 1, let token = links.first, let url = URL(string: String(token)),
              url.host?.isEmpty == false else { return nil }
        address = String(token)
        var rest = text
        rest.removeSubrange(token.startIndex..<token.endIndex)
        thought = rest.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func githubOwner(_ name: String) -> Bool {
        let reserved: Set<String> = [
            "about", "account", "apps", "collections", "contact", "dashboard", "discussions", "enterprise",
            "events", "explore", "features", "issues", "join", "login", "marketplace", "new", "notifications",
            "orgs", "organizations", "password_reset", "pricing", "pulls", "search", "security", "sessions",
            "settings", "site", "sponsors", "stars", "topics", "trending", "users"
        ]
        return !reserved.contains(name.lowercased()) &&
            name.range(of: #"^[a-zA-Z0-9-]+$"#, options: .regularExpression) != nil
    }

    public static func repository(_ url: URL) -> String? {
        guard ["github.com", "www.github.com"].contains(url.host?.lowercased()), url.port == nil || url.port == 443,
              url.user == nil, url.password == nil else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2 else { return nil }
        let owner = String(parts[0])
        var name = String(parts[1])
        if name.hasSuffix(".git") { name.removeLast(4) }
        guard githubOwner(owner),
              name.range(of: #"^[a-zA-Z0-9_.-]+$"#, options: .regularExpression) != nil,
              name != ".", name != ".." else { return nil }
        return owner + "/" + name
    }

    package static func isSiteIcon(_ url: URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        return name.hasSuffix(".ico") || name.hasPrefix("favicon") || name.hasPrefix("apple-touch-icon") ||
            name.hasPrefix("android-chrome-") || name.contains(/^icon(?:-\d+)?(?:x\d+)?(?:\.|$)/)
    }

    public static func identity(_ address: String) -> String {
        guard var parts = URLComponents(string: address) else { return address }
        parts.host = parts.host?.lowercased()
        parts.scheme = parts.scheme?.lowercased()
        if (parts.scheme == "https" && parts.port == 443) || (parts.scheme == "http" && parts.port == 80) {
            parts.port = nil
        }
        if parts.path.isEmpty { parts.path = "/" }
        if let url = parts.url, let post = XPostLink(url) { return post.identity }
        if let url = parts.url, let profile = XProfileLink(url) { return profile.identity }
        if let url = parts.url, let repo = repository(url), parts.query == nil, parts.fragment == nil {
            return "https://github.com/" + repo.lowercased()
        }
        return parts.string ?? address
    }
}

extension WorkspaceRecord {
    package var hasSiteIconPreview: Bool {
        guard values["previewAspect"] != nil, let image = values["sourceImage"], image != values["url"],
              let url = URL(string: image), CapturedLink.isSiteIcon(url) else { return false }
        return [.website, .article, .documentation, .wechat, .reddit, .bilibili].contains(webResource)
    }
}

public struct DuplicateBookmark: LocalizedError, Sendable {
    public let existing: WorkspaceRecord
    public init(existing: WorkspaceRecord) { self.existing = existing }
    public var errorDescription: String? { L10n.text("已收藏「%@」，可以打开原记录补充想法。", "\(existing.title)") }
}

public struct SourceMaterial: Sendable {
    public enum Metadata: String, CaseIterable, Sendable {
        case author, site, published, section, language, license, stars
        case resource, forks, updated, archived, repositories, followers, repository, version, status
        case duration, community, readingTime, warning, canonical, browserOnly
        case profileID, verification, following, posts, location, website, banner, protected

        var key: String { "meta." + rawValue }
    }

    public let metadata: [Metadata: String]
    public let title: String
    public let description: String
    public let text: String
    public let keywords: [String]
    public let image: URL?
    public let preview: CollectionPreview?
    package var post: XPostSupplement?
    package var postImages = [String: Data]()
    package var postFallback = false
    package var postImagesIncomplete = false

    public init(title: String, description: String = "", text: String = "", keywords: [String] = [],
                image: URL? = nil, preview: CollectionPreview? = nil, metadata: [Metadata: String] = [:]) {
        self.metadata = metadata
        self.preview = preview
        self.title = title
        self.description = description
        self.text = text
        self.keywords = keywords
        self.image = image
    }
}

/// A read-only snapshot. Children are opened lazily by the provider that issued them.
public struct ContentResource: Sendable {
    public struct Child: Sendable {
        public let name: String
        public let open: @Sendable () async throws -> ContentResource

        public init(_ name: String, open: @escaping @Sendable () async throws -> ContentResource) {
            self.name = name
            self.open = open
        }
    }

    public let text: String
    public let children: [Child]

    public init(text: String, children: [Child] = []) {
        self.text = text
        self.children = children
    }
}

public protocol ContentProvider: Sendable {
    var name: String { get }
    var allowsWebFallback: Bool { get }
    func supports(_ url: URL) -> Bool
    func read(_ url: URL) async throws -> SourceMaterial
    func resource(at url: URL) async throws -> ContentResource
}

public extension ContentProvider {
    var allowsWebFallback: Bool { true }

    func resource(at url: URL) async throws -> ContentResource {
        let page = try await read(url)
        return ContentResource(text: [page.title, page.description, page.text].filter { !$0.isEmpty }.joined(separator: "\n"))
    }
}

/// Supplies public code only for the duration of an analysis request.
public protocol RepositoryCodeReading: ContentProvider {
    func codeContext(for url: URL) async throws -> String
}

public enum Enrichment {
    public static let sourceFields = [
        Field("sourceTitle", L10n.text("来源标题")), Field("sourceDescription", L10n.text("来源简介")),
        Field("sourceTags", L10n.text("来源关键词")), Field("sourceText", L10n.text("来源正文"))
    ]
    public static let insightFields = [
        Field("insight", L10n.text("AI 整理")), Field("insightTags", L10n.text("AI 关键词"))
    ]

    public static func invalidateSource(_ values: inout Values) {
        for field in SourceMaterial.Metadata.allCases { values[field.key] = nil }
        for field in sourceFields { values[field.id] = nil }
        for key in ["sourceURL", "sourceBy", "sourceDate", "sourceImage", "fetchPending", "previewAspect", "webXPostV1", "xTranslation", "xPostContext"] { values[key] = nil }
        clearWebFailure(&values)
        for key in ["webJob", "webResearch", "webProject", "webPendingName", "webPendingGoal"] { values[key] = nil }
        invalidateInsight(&values)
    }

    static func clearWebFailure(_ values: inout Values) {
        for key in ["webFetchError", "webIssue", "webFailedJob", "webFailedAt"] { values[key] = nil }
    }

    public static func invalidateInsight(_ values: inout Values) {
        for field in insightFields { values[field.id] = nil }
        values["webResearchReason"] = nil
        values["webLinkReason"] = nil
        if values["webResearch"] == "suggest" || values["webResearch"] == "skip" { values["webResearch"] = nil }
        if values["webCategory"] != nil {
            for key in ["webCategory", "webTopics", "webUses", "webHighlights", "webTech", "webAliases", "webSuggestions", "webImportance"] { values[key] = nil }
        }
        values["followUp"] = nil
        values["insightScope"] = nil
    }
}

public extension Workspace {
    func quickDraft(_ text: String, defaultKind: FeatureLayout = .tasks) throws -> Draft {
        try capture(text, kind: CapturedLink(text) == nil || feature(.bookmarks) == nil ? defaultKind : .bookmarks)
    }
}
