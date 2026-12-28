import Foundation
import RecallContracts

extension PublicReader {
    func thumbnail(_ url: URL?) async -> CollectionPreview? {
        guard let url else { return nil }
        return await firstThumbnail([url])?.preview
    }

    // All candidates share one time budget so a slow image server cannot
    // consume a full page timeout for each alternative before indexing.
    func firstThumbnail(_ candidates: [URL], timeout: Duration = .seconds(4),
                        forWebCover: Bool = false) async -> (url: URL, preview: CollectionPreview)? {
        guard !candidates.isEmpty, !Task.isCancelled else { return nil }
        return await withTaskGroup(of: (URL, CollectionPreview)?.self) { group in
            group.addTask {
                for url in candidates {
                    guard !Task.isCancelled else { return nil }
                    guard Self.allows(url), let response = try? await request(url, "image/*"),
                          response.status == 200, response.mime.hasPrefix("image/"),
                          let image = CollectionThumbnail.decode(response.data) else { continue }
                    if forWebCover && (image.width < 200 || image.height < 100 ||
                                       CapturedLink.isSiteIcon(response.resolvedURL ?? url)) { continue }
                    guard let preview = CollectionThumbnail.encode(image) else { continue }
                    return (url, preview)
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }
}

enum GitHubPage {
    private struct Page: Decodable {
        struct Author: Decodable {
            let login: String?
            let avatar_url: URL?
        }
        struct Asset: Decodable { let name: String }
        let title, name, body, bio, login, state, tag_name, published_at, created_at: String?
        let author, user: Author?
        let avatar_url: URL?
        let followers, public_repos: Int?
        let assets: [Asset]?
    }

    static func read(_ url: URL, client: PublicReader) async throws -> SourceMaterial {
        let parts = url.path.split(separator: "/").map(String.init)
        let kind = WebResource.identify(url)
        guard let owner = parts.first, !parts.contains(where: { $0 == ".." || $0 == "." }),
              let base = URL(string: "https://api.github.com") else { throw WorkspaceError.unavailable }
        let endpoint: URL
        if kind == .account {
            endpoint = base.appending(path: "users").appending(component: owner)
        } else {
            guard parts.count >= 4 else { throw WorkspaceError.unavailable }
            let repo = base.appending(path: "repos").appending(component: owner).appending(component: parts[1])
            switch kind {
            case .release where parts[3] == "latest": endpoint = repo.appending(path: "releases/latest")
            case .release where parts[3] == "tag" && parts.count >= 5:
                endpoint = repo.appending(path: "releases/tags").appending(component: parts.dropFirst(4).joined(separator: "/"))
            case .issue, .pull:
                guard Int(parts[3]) != nil else { throw WorkspaceError.unavailable }
                endpoint = repo.appending(path: "issues").appending(component: parts[3])
            default: throw WorkspaceError.unavailable
            }
        }
        let response = try await client.request(endpoint, "application/vnd.github+json")
        guard response.status == 200 else { throw WorkspaceError.webHTTP(response.status) }
        let page = try JSONDecoder().decode(Page.self, from: response.data)
        let author = page.author ?? page.user
        let image = page.avatar_url ?? author?.avatar_url
        let files = page.assets?.prefix(20).map(\.name).joined(separator: "\n")
        let text = [page.body, page.bio, files].compactMap { $0 }.joined(separator: "\n")
        let title = page.title ?? page.name ?? page.tag_name ?? page.login
        guard let title, !title.isEmpty else { throw WorkspaceError.unavailable }
        let metadata: [SourceMaterial.Metadata: String?] = [
            .resource: kind.rawValue, .site: "GitHub", .status: page.state,
            .author: author?.login ?? page.login, .version: page.tag_name,
            .repository: kind == .account ? nil : parts.prefix(2).joined(separator: "/"),
            .published: page.published_at ?? page.created_at,
            .repositories: page.public_repos.map(String.init), .followers: page.followers.map(String.init)
        ]
        return SourceMaterial(title: title, description: String(text.prefix(300)), text: text,
                              image: image, preview: await client.thumbnail(image), metadata: metadata.compactMapValues { $0 })
    }
}

/// Platform-specific selectors only operate on the public, static response.
struct SiteDetails {
    var author: String?
    var community: String?
    var duration: String?
    var text: String?

    static func extract(kind: WebResource, url: URL, document: XMLDocument, metadata: Values) -> Self {
        func value(_ xpath: String) -> String? {
            guard let raw = try? document.nodes(forXPath: xpath).first?.stringValue else { return nil }
            let clean = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return clean.isEmpty ? nil : clean
        }
        let parts = url.path.split(separator: "/")
        switch kind {
        case .wechat:
            return Self(author: value("//*[@id='js_name']"), text: value("//*[@id='js_content']"))
        case .youtube, .bilibili:
            let seconds = metadata["video:duration"] ?? metadata["og:video:duration"]
            return Self(author: value("//*[@itemprop='author']//*[@itemprop='name']/@content") ?? value("//a[@rel='author']"),
                        duration: seconds.map { $0 + L10n.text(" 秒") } ?? value("//*[@itemprop='duration']/@content"),
                        text: metadata["og:description"] ?? metadata["description"])
        case .reddit:
            return Self(author: value("//*[@author]/@author"),
                        community: parts.first == "r" && parts.count >= 2 ? "r/" + parts[1] : nil,
                        text: value("//*[@slot='text-body']"))
        case .post, .profile:
            return Self(author: parts.first.map { "@" + $0 }, text: metadata["og:description"])
        case .documentation:
            return Self(text: value("//*[@role='main']") ?? value("//*[@id='main-content']"))
        default: return Self()
        }
    }
}

public struct SiteProvider: ContentProvider {
    private let kind: WebResource
    private let client: PublicReader
    public var name: String { kind.rawValue }
    public let allowsWebFallback = false
    public static var builtins: [any ContentProvider] { builtins(settings: WebPreferences()) }

    package static func builtins(settings: WebPreferences) -> [any ContentProvider] {
        [
            RepositoryProvider(), SiteProvider(.documentation), SiteProvider(.youtube), SiteProvider(.bilibili),
            SiteProvider(.wechat), SiteProvider(.reddit), XPostProvider(settings: settings),
            XProfileProvider(settings: settings), WebProvider()
        ]
    }

    init(_ kind: WebResource, client: PublicReader = PublicReader()) {
        self.kind = kind
        self.client = client
    }

    public func supports(_ url: URL) -> Bool {
        PublicReader.allows(url) && WebResource.identify(url) == kind
    }

    public func read(_ url: URL) async throws -> SourceMaterial {
        guard supports(url) else { throw WorkspaceError.unavailable }
        switch kind {
        case .youtube:
            do { return try await video(url) }
            catch is CancellationError { throw CancellationError() }
            catch { break }
        case .post:
            return try await XPostProvider(client: client).read(url)
        case .profile:
            return try await XProfileProvider(settings: WebPreferences(), client: client).read(url)
        case .reddit, .bilibili, .wechat, .documentation: break
        default: throw WorkspaceError.unavailable
        }
        try Task.checkCancellation()
        return try await WebProvider(client: client, previews: true).read(url)
    }

    private struct Video: Decodable {
        let title: String
        let author_name: String
        let thumbnail_url: URL?
    }

    private func video(_ url: URL) async throws -> SourceMaterial {
        guard var endpoint = URLComponents(string: "https://www.youtube.com/oembed") else { throw WorkspaceError.unavailable }
        let parts = url.path.split(separator: "/")
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        let videoID = parts.first == "watch" ? query?.first(where: { $0.name == "v" })?.value : parts.last.map(String.init)
        guard let videoID, videoID.range(of: #"^[a-zA-Z0-9_-]+$"#, options: .regularExpression) != nil else {
            throw WorkspaceError.unavailable
        }
        let canonical = "https://www.youtube.com/watch?v=" + videoID
        endpoint.queryItems = [URLQueryItem(name: "url", value: canonical), URLQueryItem(name: "format", value: "json")]
        guard let address = endpoint.url else { throw WorkspaceError.unavailable }
        let result = try await client.request(address, "application/json")
        guard result.status == 200 else { throw WorkspaceError.unavailable }
        let video = try JSONDecoder().decode(Video.self, from: result.data)
        let page = try? await WebProvider(client: client).read(url)
        try Task.checkCancellation()
        var metadata = page?.metadata ?? [:]
        metadata[.resource] = kind.rawValue
        metadata[.author] = video.author_name
        if page?.description.isEmpty != false { metadata[.warning] = L10n.text("仅获取到视频元数据，未读取字幕。") }
        let image = video.thumbnail_url ?? page?.image
        return SourceMaterial(title: video.title, description: page?.description ?? "", text: page?.description ?? "",
                              keywords: page?.keywords ?? [], image: image, preview: await client.thumbnail(image),
                              metadata: metadata)
    }
}
