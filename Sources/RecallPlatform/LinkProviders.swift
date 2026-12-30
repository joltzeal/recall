import Foundation
import RecallContracts

struct PublicResponse: Sendable {
    let status: Int
    let data: Data
    let mime: String
    var resolvedURL: URL?
}

struct PublicReader: Sendable {
    var request: @Sendable (URL, String) async throws -> PublicResponse = download

    static func allows(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.port == nil || url.port == 443,
              url.user == nil, url.password == nil, let host = url.host?.lowercased(),
              host.contains("."), !host.hasSuffix("."), !host.hasSuffix(".local"),
              !host.hasSuffix(".localhost"), !host.hasSuffix(".internal"),
              host.range(of: #"^[a-z0-9.-]+[.][a-z][a-z0-9-]+$"#, options: .regularExpression) != nil
        else { return false }
        return true
    }

    static func redirect(from url: URL, location: String) throws -> URL {
        guard let next = URL(string: location, relativeTo: url)?.absoluteURL, allows(next) else {
            throw WorkspaceError.invalid(L10n.text("跳转目标不是公开 HTTPS 地址。"))
        }
        return next
    }

    private static func download(_ url: URL, accept: String) async throws -> PublicResponse {
        try await download(url, accept: accept, remaining: 5)
    }

    static func xAPI(_ url: URL, token: String) async throws -> PublicResponse {
        guard allows(url), url.host == "api.x.com" else { throw WorkspaceError.unavailable }
        return try await download(url, accept: "application/json", remaining: 0, token: token)
    }

    private static func download(_ url: URL, accept: String, remaining: Int, token: String? = nil) async throws -> PublicResponse {
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        try WebAddress.configure(config, for: url)
        try Task.checkCancellation()
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config, delegate: PluginHTTP(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        request.setValue("Recall", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw WorkspaceError.unavailable }
        if [301, 302, 303, 307, 308].contains(http.statusCode) {
            guard remaining > 0, let location = http.value(forHTTPHeaderField: "Location") else {
                throw WorkspaceError.invalid(L10n.text("网页跳转次数过多或缺少目标地址。"))
            }
            session.invalidateAndCancel()
            let next = try redirect(from: url, location: location)
            return try await download(next, accept: accept, remaining: remaining - 1)
        }
        var data = Data()
        if http.statusCode == 200 {
            for try await byte in stream {
                guard data.count < 2_097_152 else { throw WorkspaceError.invalid(L10n.text("网页超过 2 MB。")) }
                data.append(byte)
            }
        }
        return PublicResponse(status: http.statusCode, data: data, mime: http.mimeType ?? "", resolvedURL: url)
    }
}

public struct RepositoryProvider: RepositoryCodeReading {
    public let name = "GitHub"
    private var client = PublicReader()
    public init() {}
    init(client: PublicReader) { self.client = client }

    public func supports(_ url: URL) -> Bool {
        PublicReader.allows(url) && [.repository, .release, .account, .issue, .pull].contains(WebResource.identify(url))
    }

    private struct Metadata: Decodable {
        let name: String
        let description: String?
        let language: String?
        let topics: [String]?
        let license: License?
        let stargazers_count: Int?
        let forks_count: Int?
        let pushed_at: String?
        let archived: Bool?
        struct License: Decodable { let spdx_id: String? }
    }

    public func read(_ url: URL) async throws -> SourceMaterial {
        guard supports(url) else { throw WorkspaceError.unavailable }
        if WebResource.identify(url) != .repository {
            return try await GitHubPage.read(url, client: client)
        }
        guard let path = CapturedLink.repository(url),
              let api = URL(string: "https://api.github.com/repos/" + path) else { throw WorkspaceError.unavailable }
        let response = try await client.request(api, "application/vnd.github+json")
        guard response.status == 200 else { throw WorkspaceError.webHTTP(response.status) }
        let repo = try JSONDecoder().decode(Metadata.self, from: response.data)
        let page = await repositoryPage(url)
        try Task.checkCancellation()
        let facts = [repo.language, repo.license?.spdx_id].compactMap { $0 }.filter { $0 != "NOASSERTION" }
        let metadata: [SourceMaterial.Metadata: String?] = [
            .repository: path, .language: repo.language, .license: repo.license?.spdx_id,
            .stars: repo.stargazers_count.map(String.init), .site: name, .resource: WebResource.repository.rawValue,
            .forks: repo.forks_count.map(String.init), .updated: repo.pushed_at,
            .archived: repo.archived == true ? L10n.text("已归档") : nil
        ]
        return SourceMaterial(title: repo.name, description: repo.description ?? page?.description ?? "",
                              keywords: facts + (repo.topics ?? []), image: page?.image, preview: page?.preview,
                              metadata: metadata.compactMapValues { $0 })
    }

    public func resource(at url: URL) async throws -> ContentResource {
        guard supports(url) else { throw WorkspaceError.unavailable }
        if let path = CapturedLink.repository(url) {
            return try await RepositoryContent.directory(repository: path, client: client)
        }
        let page = try await read(url)
        return ContentResource(text: [page.title, page.description, page.text].joined(separator: "\n"))
    }

    public func codeContext(for url: URL) async throws -> String {
        guard supports(url), let path = CapturedLink.repository(url) else { throw WorkspaceError.unavailable }
        return try await RepositoryContent.codeContext(path: path, client: client)
    }

    private func repositoryPage(_ url: URL) async -> SourceMaterial? {
        await withTaskGroup(of: SourceMaterial?.self) { group in
            group.addTask { try? await WebProvider(client: client, previews: true).read(url) }
            group.addTask {
                try? await Task.sleep(for: .seconds(4))
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }
}

public struct WebProvider: ContentProvider {
    public let name = "网页"
    private var client = PublicReader()
    private var previews = true
    public init() {}
    init(client: PublicReader, previews: Bool = false) {
        self.client = client
        self.previews = previews
    }

    public func supports(_ url: URL) -> Bool { PublicReader.allows(url) }

    public func read(_ url: URL) async throws -> SourceMaterial {
        guard supports(url) else { throw WorkspaceError.unavailable }
        let response = try await client.request(url, "text/html, text/plain, text/markdown, image/*")
        guard response.status == 200 else { throw WorkspaceError.webHTTP(response.status) }
        let resolved = response.resolvedURL ?? url
        if response.mime.hasPrefix("image/"), let image = CollectionThumbnail.decode(response.data) {
            return SourceMaterial(title: url.lastPathComponent, keywords: ["图片"], image: url,
                                  preview: CollectionThumbnail.encode(image))
        }
        let repository = CapturedLink.repository(url) ?? CapturedLink.repository(resolved)
        if ["text/plain", "text/markdown"].contains(response.mime) {
            guard let text = String(data: response.data, encoding: .utf8), !text.isEmpty else {
                throw WorkspaceError.invalid(L10n.text("网页没有可读取的文本。"))
            }
            if let path = repository {
                return SourceMaterial(title: path,
                                      metadata: [.repository: path, .resource: WebResource.repository.rawValue])
            }
            return SourceMaterial(title: String(text.prefix(100).prefix { !$0.isNewline }), text: text)
        }
        guard ["text/html", "application/xhtml+xml"].contains(response.mime),
              response.data.range(of: Data("<!ENTITY".utf8)) == nil else {
            throw WorkspaceError.invalid(L10n.text("暂不支持该网页格式。"))
        }
        let originalHTML = String(data: response.data, encoding: .utf8)
        var html = response.data
        if var markup = originalHTML {
            if repository != nil, let end = markup.range(of: "</head>", options: .caseInsensitive) {
                markup = String(markup[..<end.upperBound]) + "</html>"
            }
            // Tidy on older macOS versions drops the HTML5 container tags but keeps their text.
            for tag in ["nav", "footer", "article", "main", "template", "svg"] {
                markup = markup.replacingOccurrences(of: "<" + tag + #"(?=[\s>])"#,
                    with: "<div data-recall=\"" + tag + "\"", options: [.regularExpression, .caseInsensitive])
                markup = markup.replacingOccurrences(of: "</" + tag + ">", with: "</div>", options: .caseInsensitive)
            }
            // HTML without a declared charset otherwise defaults to Latin-1 in the system parser.
            let charset = #"<meta http-equiv="Content-Type" content="text/html; charset=utf-8">"#
            if let head = markup.range(of: #"<head(?:\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive]) {
                html = Data((markup[..<head.upperBound] + charset + markup[head.upperBound...]).utf8)
            } else {
                html = Data((charset + markup).utf8)
            }
        }
        let document = try XMLDocument(data: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        func clean(_ value: String?) -> String {
            (value ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        var metadata = [String: String]()
        for case let node as XMLElement in try document.nodes(forXPath: "//meta") {
            let field = node.attribute(forName: "property") ?? node.attribute(forName: "name") ?? node.attribute(forName: "itemprop")
            if let key = field?.stringValue?.lowercased() {
                let content = clean(node.attribute(forName: "content")?.stringValue)
                if !content.isEmpty { metadata[key] = content }
            }
        }
        let heading = try document.nodes(forXPath: "//title|//h1").first?.stringValue
        let title = metadata["og:title"] ?? metadata["twitter:title"] ?? clean(heading)
        let summary = metadata["og:description"] ?? metadata["description"] ?? metadata["twitter:description"] ?? ""
        let ignored = "//div[@data-recall='nav' or @data-recall='footer' or @data-recall='svg' or @data-recall='template']"
        let discarded = try document.nodes(forXPath: "//script|//style|//nav|//footer|//noscript|//svg|//template|" + ignored)
        for node in discarded { node.detach() }
        let selector = "//article|//main|//div[@data-recall='article' or @data-recall='main']"
        let article = repository == nil ? try document.nodes(forXPath: selector).first : nil
        let root = try article ?? (repository == nil ? document.nodes(forXPath: "//body").first : nil)
        let body = try root?.nodes(forXPath: ".//text()").map { clean($0.stringValue) }
            .filter { !$0.isEmpty }.joined(separator: "\n") ?? ""
        let recognized = WebResource.identify(resolved)
        let browserOnly = repository == nil && title.isEmpty && body.isEmpty && summary.isEmpty
        let scripted = repository == nil && recognized.isWebPage && WebResource.identify(url).isWebPage &&
            discarded.contains(where: Self.isAppScript)
        let mount = "//body//*[@id='app' or @id='root' or @id='__next' or @id='__nuxt']"
        let appShell = try scripted && !document.nodes(forXPath: mount).isEmpty
        let inlineScript = scripted && discarded.contains {
            Self.isAppScript($0) && ($0 as? XMLElement)?.attribute(forName: "src") == nil
        }
        if browserOnly {
            guard appShell else {
                throw WorkspaceError.invalid(L10n.text("网页没有可读取的标题、简介或正文。"))
            }
        }
        let inline = try root?.nodes(forXPath: ".//img[not(@width < 200) and not(@height < 100)]/@src").first?.stringValue
        let lazyImage = try root?.nodes(forXPath: ".//img/@data-src").first?.stringValue
        // URL fragments do not affect the HTTP request. Skip self-references
        // and repeated artwork shared by Open Graph, Twitter and inline markup.
        func imageURL(_ address: String) -> URL? {
            guard !address.isEmpty, let image = URL(string: address, relativeTo: resolved),
                  var parts = URLComponents(url: image, resolvingAgainstBaseURL: true) else { return nil }
            parts.fragment = nil
            return parts.url
        }
        var seen = Set([url, resolved].compactMap { imageURL($0.absoluteString) })
        let icons = try document.nodes(forXPath: "//link[contains(translate(@rel,'ICON','icon'),'icon')]/@href")
        seen.formUnion(icons.compactMap { $0.stringValue.flatMap(imageURL) })
        let social = [metadata["og:image"], metadata["og:image:secure_url"], metadata["twitter:image"],
                      metadata["twitter:image:src"]]
        // An app shell can contain a loading graphic. Only use its advertised cover.
        let usePage = repository == nil && !browserOnly
        let candidates = (usePage ? social + [lazyImage, inline] : social)
            .compactMap { $0.flatMap(imageURL) }
            .filter { seen.insert($0).inserted && PublicReader.allows($0) && !CapturedLink.isSiteIcon($0) }
        let hasArticle = try !document.nodes(forXPath: "//article|//div[@data-recall='article']").isEmpty
        let kind: WebResource = recognized == .website && (hasArticle || metadata["og:type"] == "article")
            ? .article : recognized
        let details = SiteDetails.extract(kind: kind, url: resolved, document: document, metadata: metadata)
        if [.post, .profile].contains(kind), summary.isEmpty && details.text == nil {
            throw WorkspaceError.invalid(L10n.text("未获取到公开的 X 内容，请稍后重试。"))
        }
        if kind == .wechat && details.text == nil && summary.isEmpty {
            throw WorkspaceError.invalid(L10n.text("未获取到公众号正文，请检查链接是否公开。"))
        }
        let (image, cover) = await artwork(for: kind, candidates: candidates, baseURL: resolved,
                                           html: repository == nil ? originalHTML : nil, scripted: scripted,
                                           shell: scripted && (body.isEmpty || (appShell && body.count < 160)),
                                           inlineScript: inlineScript)
        try Task.checkCancellation()
        if let repository {
            return SourceMaterial(title: repository, description: RepositoryContent.description(summary, path: repository),
                                  image: image, preview: cover,
                                  metadata: [.site: "GitHub", .repository: repository, .resource: WebResource.repository.rawValue])
        }
        let author = details.author ?? metadata["author"] ?? metadata["article:author"]
        let facts: [SourceMaterial.Metadata: String?] = [
            .author: author.flatMap { $0.contains("://") ? nil : $0 },
            .published: metadata["article:published_time"] ?? metadata["date"] ?? metadata["uploaddate"],
            .site: metadata["og:site_name"], .section: metadata["article:section"],
            .language: metadata["og:locale"], .resource: kind.rawValue, .canonical: resolved.absoluteString,
            .duration: details.duration, .community: details.community, .browserOnly: browserOnly ? "1" : nil,
            .readingTime: body.isEmpty ? nil : L10n.text("约 %@ 分钟", String(max(1, body.count / 450)))
        ]
        return SourceMaterial(title: title, description: summary, text: details.text ?? body,
                              keywords: NoteTags.parse(metadata["keywords"] ?? ""),
                              image: image, preview: cover,
                              metadata: facts.compactMapValues { $0 })
    }

    private static func isAppScript(_ node: XMLNode) -> Bool {
        guard let script = node as? XMLElement, script.name == "script" else { return false }
        let type = script.attribute(forName: "type")?.stringValue?.lowercased() ?? ""
        guard ["", "module", "text/javascript", "application/javascript"].contains(type) else { return false }
        let code = script.attribute(forName: "src")?.stringValue ?? script.stringValue ?? ""
        return code.contains { !$0.isWhitespace }
    }

    private func artwork(for kind: WebResource, candidates: [URL], baseURL: URL,
                         html: String?, scripted: Bool, shell: Bool, inlineScript: Bool) async -> (URL?, CollectionPreview?) {
        guard previews else { return (candidates.first, nil) }
        let desktopFirst = kind == .website || kind == .documentation
        if !desktopFirst, let result = await client.firstThumbnail(candidates, forWebCover: true) {
            return (result.url, result.preview)
        }
        if let html, !shell, let snapshot = await PageSnapshot.render(html, baseURL: baseURL, client: client, scripted: scripted) {
            return (nil, snapshot)
        }
        if let html, scripted, let snapshot = await PageSnapshot.render(html, baseURL: baseURL, client: client,
                                                                        dynamic: true, inlineScript: inlineScript) {
            return (nil, snapshot)
        }
        if desktopFirst, let result = await client.firstThumbnail(candidates, forWebCover: true) {
            return (result.url, result.preview)
        }
        return (nil, nil)
    }
}
