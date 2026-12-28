import Foundation
import RecallContracts

struct XPostProvider: XPostServing {
    let name = WebResource.post.rawValue
    let allowsWebFallback = false
    let client: PublicReader
    private let settings: WebPreferences
    private let authorized: @Sendable (URL) async throws -> PublicResponse

    init(settings: WebPreferences = WebPreferences(), client: PublicReader = PublicReader(),
         authorized: @escaping @Sendable (URL) async throws -> PublicResponse = XPostToken.request) {
        self.settings = settings
        self.client = client
        self.authorized = authorized
    }

    func setToken(_ token: String?) async throws { try XPostToken.store(token) }

    func supports(_ url: URL) -> Bool {
        PublicReader.allows(url) && XPostLink(url) != nil
    }

    func read(_ url: URL) async throws -> SourceMaterial {
        guard supports(url), let link = XPostLink(url) else { throw WorkspaceError.unavailable }
        try Task.checkCancellation()
        switch settings.xPostMode {
        case .local: throw WorkspaceError.invalid(L10n.text("请先开启推文读取。"))
        case .embed: return try await embed(link)
        case .official:
            let endpoint = try XAPIResponse.endpoint(link.id)
            let response = try await authorized(endpoint)
            guard response.status == 200 else {
                if response.status == 401 || response.status == 403 {
                    throw WorkspaceError.invalid(L10n.text("请检查 X API 令牌与读取权限。"))
                }
                if response.status == 404 { throw XPostAccessError.missing }
                throw WorkspaceError.webHTTP(response.status)
            }
            let result = try JSONDecoder().decode(XAPIResponse.self, from: response.data)
            return try await material(result.post(link.id), source: .official)
        case .fx: return try await fx(link, thread: false)
        }
    }

    func readFullPost(_ url: URL) async throws -> SourceMaterial {
        guard [.embed, .fx].contains(settings.xPostMode), supports(url), let link = XPostLink(url) else {
            throw WorkspaceError.unavailable
        }
        return try await fx(link, thread: false)
    }

    func readThread(_ url: URL) async throws -> SourceMaterial {
        guard settings.xPostMode == .fx, supports(url), let link = XPostLink(url) else {
            throw WorkspaceError.invalid(L10n.text("读取串文需要启用 FxEmbed。"))
        }
        return try await fx(link, thread: true)
    }

    private func fx(_ link: XPostLink, thread: Bool) async throws -> SourceMaterial {
        let mode = settings.xPostMode
        let path = thread ? "thread" : "status"
        guard let url = URL(string: "https://api.fxtwitter.com/2/\(path)/\(link.id)") else {
            throw WorkspaceError.unavailable
        }
        do {
            let response = try await client.request(url, "application/json")
            try Task.checkCancellation()
            guard response.status == 200 else { throw WorkspaceError.webHTTP(response.status) }
            let result = try JSONDecoder().decode(FXResponse.self, from: response.data)
            return try await material(result.post(link.id, thread: thread), source: .fx)
        } catch let error as XPostAccessError { throw error }
        catch is CancellationError { throw CancellationError() }
        catch {
            try Task.checkCancellation()
            guard settings.xPostMode == mode else { throw CancellationError() }
            if case WorkspaceError.webHTTP(429) = error { throw error }
            // A third-party HTTP error alone cannot confirm that a post was removed.
            if thread {
                guard case WorkspaceError.webHTTP(let code) = error, [401, 403, 404, 410].contains(code) else {
                    throw error
                }
                _ = try await embed(link)
                throw WorkspaceError.invalid(L10n.text("串文暂时不可用，请稍后重试。"))
            }
            return try await embed(link, degraded: true)
        }
    }

    // Bound both the total work for a long article/thread and concurrent downloads.
    private static let imageLimit = 32

    private func thumbnails(_ candidates: [(String, URL)]) async -> [String: CollectionPreview] {
        await withTaskGroup(of: (String, CollectionPreview?).self) { group in
            var images = [String: CollectionPreview]()
            var submitted = 0
            for (role, url) in candidates {
                if Task.isCancelled || submitted >= Self.imageLimit { break }
                let options = Self.thumbnailURLs(url)
                guard !options.isEmpty else { continue }
                if submitted >= 4, let (name, preview) = await group.next() { images[name] = preview }
                submitted += 1
                group.addTask {
                    let image = await client.firstThumbnail(options, timeout: .seconds(10))
                    return (role, image?.preview)
                }
            }
            for await (role, preview) in group { images[role] = preview }
            return images
        }
    }

    static func thumbnailURLs(_ url: URL) -> [URL] {
        guard PublicReader.allows(url), url.host?.lowercased() == "pbs.twimg.com" else { return [] }
        guard url.path.hasPrefix("/media/") || url.path.contains("video_thumb/"),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return [url] }
        // FxEmbed often supplies ?name=orig, which can exceed PublicReader's response limit.
        let parameters = (parts.queryItems ?? []).filter { $0.name != "name" }
        return ["medium", "small"].compactMap { size in
            parts.queryItems = parameters + [URLQueryItem(name: "name", value: size)]
            return parts.url
        }
    }

    private struct Embed: Decodable {
        let author_name: String
        let author_url: String?
        let url: String?
        let html: String
    }

    private func embed(_ link: XPostLink, degraded: Bool = false) async throws -> SourceMaterial {
        var endpoint = URLComponents(string: "https://publish.x.com/oembed")
        endpoint?.queryItems = [URLQueryItem(name: "url", value: link.identity),
                                URLQueryItem(name: "omit_script", value: "true"),
                                URLQueryItem(name: "dnt", value: "true")]
        guard let url = endpoint?.url else { throw WorkspaceError.unavailable }
        let response = try await client.request(url, "application/json")
        try Task.checkCancellation()
        switch response.status {
        case 200: break
        case 404, 410: throw XPostAccessError.missing
        case 403: throw XPostAccessError.restricted
        default: throw WorkspaceError.webHTTP(response.status)
        }
        let result = try JSONDecoder().decode(Embed.self, from: response.data)
        let canonical = result.url.flatMap(URL.init(string:)).flatMap(XPostLink.init)
        guard canonical == nil || canonical?.id == link.id,
              !result.html.localizedCaseInsensitiveContains("<!ENTITY") else { throw WorkspaceError.unavailable }
        let html = result.html.replacingOccurrences(of: #"<br\s*/?>"#, with: "&#10;", options: [.regularExpression, .caseInsensitive])
        let markup = "<html><head><meta http-equiv='Content-Type' content='text/html; charset=utf-8'></head><body>" + html + "</body></html>"
        let document = try XMLDocument(data: Data(markup.utf8), options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        let paragraphs = try document.nodes(forXPath: "//blockquote/p")
        let text = paragraphs.compactMap(\.stringValue).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let date = try document.nodes(forXPath: "//blockquote/a").last?.stringValue
        let handle = result.author_url.flatMap(URL.init(string:))?.lastPathComponent
        let author = handle.flatMap { XPostLink.validHandle($0) ? $0 : nil } ?? canonical?.handle ?? link.handle
        guard let author, !text.isEmpty else { throw WorkspaceError.unavailable }
        var post = XPostPayload(id: link.id, name: result.author_name, handle: author, text: text)
        post.language = (paragraphs.first as? XMLElement)?.attribute(forName: "lang")?.stringValue
        if let date {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "MMMM d, yyyy"
            post.date = formatter.date(from: date).map { String($0.ISO8601Format().prefix(10)) } ?? date
        }
        post.warning = degraded ? L10n.text("FxEmbed 暂时不可用，目前只显示文字预览，可重试补全图文。") : L10n.text("oEmbed 只提供文字预览，长文可能被截断。")
        var resultMaterial = try await material(post, source: .embed)
        resultMaterial.postFallback = degraded
        return resultMaterial
    }

    private func material(_ post: XPostPayload, source: XPostMode) async throws -> SourceMaterial {
        guard XPostLink.validHandle(post.handle), !post.name.isEmpty,
              !post.text.isEmpty || !post.media.isEmpty || post.quote != nil else {
            throw WorkspaceError.unavailable
        }
        var candidates = [(String, URL)]()
        if let avatar = post.avatar { candidates.append(("avatar", avatar)) }
        for (index, media) in post.media.enumerated() {
            candidates.append(("media\(index)", media.image))
        }
        var seen = Set<String>()
        for part in [post.quote].compactMap({ $0 }) + post.thread where seen.insert(part.id).inserted {
            for (index, media) in (post.relatedMedia[part.id] ?? []).enumerated() {
                candidates.append((post.role(part, index), media.image))
            }
        }
        let images = await thumbnails(candidates)
        try Task.checkCancellation()

        var extra = XPostSupplement()
        extra.source = source
        extra.avatar = images["avatar"] != nil
        extra.statistics = post.statistics.filter { $0.value >= 0 }
        var stored = [String: Data]()
        stored["avatar"] = images["avatar"]?.data
        func attachMedia(_ part: XPostPart) -> XPostPart {
            var result = part
            var attachments = [XPostSupplement.Media]()
            for (index, media) in (post.relatedMedia[part.id] ?? []).enumerated() {
                guard let preview = images[post.role(part, index)] else { continue }
                let role = post.role(part, attachments.count)
                stored[role] = preview.data
                attachments.append(media.descriptor(role))
            }
            result.media = attachments.isEmpty ? nil : attachments
            return result
        }
        extra.quote = post.quote.map(attachMedia)
        extra.quoteImage = extra.quote?.media != nil
        extra.thread = post.thread.map(attachMedia)
        var cover: CollectionPreview?
        var image: URL?
        for (index, media) in post.media.enumerated() {
            guard let preview = images["media\(index)"] else { continue }
            let role = "media\(extra.media.count)"
            extra.media.append(media.descriptor(role))
            if cover == nil {
                cover = preview
                image = media.image
            } else { stored[role] = preview.data }
        }
        let tags = post.text.matches(of: /(?:^|[^\p{L}\p{N}_])#([\p{L}\p{M}\p{N}_]{1,60})/).map { String($0.1) }
        let incomplete = images.count < candidates.count
        let warning: String?
        if candidates.count > Self.imageLimit {
            warning = L10n.text("媒体较多，剩余内容可在 X 中查看。")
        } else if incomplete {
            warning = L10n.text("部分媒体未能加载，可刷新推文重试。")
        } else {
            warning = post.warning
        }
        let metadata: [SourceMaterial.Metadata: String?] = [
            .site: "X", .resource: name, .author: "@" + post.handle, .published: post.date,
            .canonical: "https://x.com/\(post.handle)/status/\(post.id)", .language: post.language, .warning: warning
        ]
        var material = SourceMaterial(title: post.name, text: post.text, keywords: NoteTags.parse(tags.joined(separator: " ")),
                                      image: image, preview: cover, metadata: metadata.compactMapValues { $0 })
        material.post = extra
        material.postImages = stored
        material.postImagesIncomplete = incomplete
        return material
    }
}

struct XPostPayload {
    struct Media {
        let image: URL
        let kind: XPostSupplement.Media.Kind
        let alt: String?
        var beforeParagraph: Int? = nil

        func descriptor(_ role: String) -> XPostSupplement.Media {
            .init(id: role, kind: kind, alt: alt.map { String($0.prefix(600)) }, beforeParagraph: beforeParagraph)
        }
    }
    let id: String
    let name: String
    let handle: String
    let text: String
    var avatar: URL?
    var date: String?
    var language: String?
    var media = [Media]()
    var quote: XPostPart?
    var relatedMedia = [String: [Media]]()
    var thread = [XPostPart]()
    var statistics = [String: Int]()
    var warning: String?

    func role(_ part: XPostPart, _ index: Int) -> String {
        if part.id == quote?.id { return index == 0 ? "quote" : "quote\(index)" }
        return "thread\(part.id).\(index)"
    }
}
