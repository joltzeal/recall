import Foundation
import RecallContracts

private struct Article: Decodable {
    struct Content: Decodable {
        struct Block: Decodable {
            struct Range: Decodable { let key: Int }
            let text: String
            let type: String?
            let entityRanges: [Range]?
        }
        struct Entity: Decodable {
            struct Value: Decodable {
                struct Details: Decodable {
                    struct Item: Decodable { let mediaId: String }
                    let mediaItems: [Item]?
                }
                let data: Details?
            }
            let key: String
            let value: Value
        }
        let blocks: [Block]
        let entityMap: [Entity]?
    }
    struct Attachment: Decodable {
        struct Info: Decodable {
            let original_img_url, media_url_https: URL?
            let type, ext_alt_text: String?
        }
        let media_id: String?
        let media_info: Info?

        func preview(before paragraph: Int?) -> XPostPayload.Media? {
            guard let info = media_info, let image = info.original_img_url ?? info.media_url_https else { return nil }
            let kind: XPostSupplement.Media.Kind
            switch info.type {
            case "video": kind = .video
            case "animated_gif": kind = .gif
            default: kind = .photo
            }
            return .init(image: image, kind: kind, alt: info.ext_alt_text, beforeParagraph: paragraph)
        }
    }
    let title, preview_text, plain_text: String?
    let content: Content?
    let cover_media: Attachment?
    let media_entities: [Attachment]?

    func body(fallback: String) -> String {
        let blocks = content?.blocks.filter { $0.type != "atomic" }.map(\.text) ?? []
        let paragraphs: [String]
        if blocks.contains(where: { !$0.isEmpty }) {
            paragraphs = blocks
        } else if let plain_text, !plain_text.isEmpty {
            paragraphs = [plain_text]
        } else {
            let preview = preview_text ?? ""
            paragraphs = [preview.count > fallback.count ? preview : fallback].filter { !$0.isEmpty }
        }
        return ([title].compactMap { $0 } + paragraphs).joined(separator: "\n\n")
    }

    // Entity keys are independent of their positions in the array.
    var images: [XPostPayload.Media] {
        var result = [XPostPayload.Media]()
        var used = Set<URL>()
        func append(_ attachment: Attachment?, before index: Int?) {
            guard let preview = attachment?.preview(before: index), used.insert(preview.image).inserted else { return }
            result.append(preview)
        }
        var index = title?.components(separatedBy: "\n\n").count ?? 0
        append(cover_media, before: index)
        let entities = media_entities ?? []
        for block in content?.blocks ?? [] {
            if block.type != "atomic" {
                index += block.text.components(separatedBy: "\n\n").count
                continue
            }
            for range in block.entityRanges ?? [] {
                let entry = content?.entityMap?.first { $0.key == String(range.key) }
                for item in entry?.value.data?.mediaItems ?? [] {
                    append(entities.first { $0.media_id == item.mediaId }, before: index)
                }
            }
        }
        for entity in entities { append(entity, before: nil) }
        return result
    }
}

struct FXResponse: Decodable {
    private struct Author: Decodable {
        let name, screen_name: String
        let avatar_url: URL?
    }

    private struct Media: Decodable {
        struct Item: Decodable {
            let type: String?
            let url, thumbnail_url: String?
            let altText: String?

            var preview: XPostPayload.Media? {
                guard let type, let kind = XPostSupplement.Media.Kind(rawValue: type),
                      let address = kind == .photo ? url : thumbnail_url,
                      let image = URL(string: address) else { return nil }
                return .init(image: image, kind: kind, alt: altText)
            }
        }
        let all, photos, videos: [Item]?
        let external: Item?
    }

    // A quoted item intentionally decodes only one level of text and media.
    private struct Part: Decodable {
        struct Raw: Decodable { let text: String? }
        let type, reason, id, text: String?
        let raw_text: Raw?
        let author: Author?
        let created_timestamp: Double?
        let article: Article?
        let media: Media?

        var value: XPostPart? {
            guard type != "tombstone", let id, id.wholeMatch(of: /[1-9][0-9]{0,18}/) != nil,
                  let author, XPostLink.validHandle(author.screen_name) else { return nil }
            var date: String?
            if let time = created_timestamp, (0...253402300799).contains(time) {
                date = Date(timeIntervalSince1970: time).ISO8601Format()
            }
            let body = text.flatMap { $0.isEmpty ? nil : $0 } ?? raw_text?.text ?? ""
            return XPostPart(id: id, name: String(author.name.prefix(200)), handle: author.screen_name,
                             text: article?.body(fallback: body) ?? body, date: date)
        }

        var images: [XPostPayload.Media] {
            var items = media?.all ?? []
            items += media?.photos ?? []
            items += media?.videos ?? []
            if let external = media?.external { items.append(external) }
            var seen = Set<URL>()
            let images = (article?.images ?? []) + items.compactMap(\.preview)
            return images.filter { seen.insert($0.image).inserted }
        }
    }

    private struct Status: Decodable {
        let part: Part
        let lang: String?
        let likes, reposts, replies, views, quotes: Int?
        let quote: Part?

        private enum CodingKeys: CodingKey { case lang, likes, reposts, replies, views, quotes, quote }
        init(from decoder: Decoder) throws {
            part = try Part(from: decoder)
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            lang = try fields.decodeIfPresent(String.self, forKey: .lang)
            likes = try fields.decodeIfPresent(Int.self, forKey: .likes)
            reposts = try fields.decodeIfPresent(Int.self, forKey: .reposts)
            replies = try fields.decodeIfPresent(Int.self, forKey: .replies)
            views = try fields.decodeIfPresent(Int.self, forKey: .views)
            quotes = try fields.decodeIfPresent(Int.self, forKey: .quotes)
            quote = try fields.decodeIfPresent(Part.self, forKey: .quote)
        }
    }

    private let code: Int
    private let status: Status?
    private let thread: [Part]?

    func post(_ id: String, thread requested: Bool) throws -> XPostPayload {
        guard code == 200 else { throw WorkspaceError.webHTTP(code) }
        guard let status else { throw WorkspaceError.unavailable }
        if status.part.type == "tombstone", status.part.id == id {
            switch status.part.reason {
            case "deleted": throw XPostAccessError.missing
            case "private", "blocked", "suspended": throw XPostAccessError.restricted
            default: throw WorkspaceError.unavailable
            }
        }
        guard let focal = status.part.value, focal.id == id else { throw WorkspaceError.unavailable }
        var post = XPostPayload(id: id, name: focal.name, handle: focal.handle, text: focal.text,
                                avatar: status.part.author?.avatar_url, date: focal.date, language: status.lang)
        post.media = status.part.images
        post.quote = status.quote?.value
        if let quote = post.quote { post.relatedMedia[quote.id] = status.quote?.images }
        post.statistics = ["likes": status.likes, "reposts": status.reposts, "replies": status.replies,
                           "views": status.views, "quotes": status.quotes].compactMapValues { $0 }
        if requested {
            var seen: Set<String> = [id]
            var remaining = 120_000
            for part in thread ?? [] {
                guard let item = part.value, seen.insert(item.id).inserted else { continue }
                let media = part.images
                guard !item.text.isEmpty || !media.isEmpty else { continue }
                guard post.thread.count < 50, item.text.utf8.count <= remaining else {
                    post.warning = L10n.text("串文较长，剩余内容请在 X 中查看。")
                    break
                }
                remaining -= item.text.utf8.count
                post.thread.append(item)
                post.relatedMedia[item.id] = media
            }
            if post.thread.isEmpty { post.warning = L10n.text("没有读取到其他公开串文。") }
        }
        return post
    }
}

struct XAPIResponse: Decodable {
    private struct User: Decodable {
        let id, name, username: String
        let profile_image_url: URL?
    }
    private struct Attachment: Decodable {
        let media_key, type: String
        let url, preview_image_url: URL?
        let alt_text: String?
    }
    private struct Post: Decodable {
        struct Note: Decodable { let text: String? }
        struct References: Decodable { let type, id: String }
        struct Attachments: Decodable { let media_keys: [String]? }
        let id, author_id: String
        let text, lang, created_at: String?
        let note_tweet, note_post: Note?
        let article: Article?
        let public_metrics: [String: Int]?
        let referenced_tweets, referenced_posts: [References]?
        let attachments: Attachments?

        var body: String {
            let fullText = note_tweet?.text ?? note_post?.text ?? text ?? ""
            return article?.body(fallback: fullText) ?? fullText
        }
    }
    private struct Includes: Decodable {
        let users: [User]?
        let tweets, posts: [Post]?
        let media: [Attachment]?
    }
    private struct Problem: Decodable {
        let resource_id, type: String?
    }
    private let data: Post?
    private let includes: Includes?
    private let errors: [Problem]?

    static func endpoint(_ id: String) throws -> URL {
        var parts = URLComponents(string: "https://api.x.com/2/tweets/" + id)
        parts?.queryItems = [
            .init(name: "post.fields", value: "created_at,lang,note_post,article,public_metrics,attachments"),
            .init(name: "expansions", value: "author_id,attachments.media_keys,referenced_posts,article.cover_media,article.media_entities"),
            .init(name: "user.fields", value: "name,username,profile_image_url"),
            .init(name: "media.fields", value: "url,preview_image_url,alt_text,type")
        ]
        guard let url = parts?.url else { throw WorkspaceError.unavailable }
        return url
    }

    func post(_ id: String) throws -> XPostPayload {
        if data == nil, let problem = errors?.first(where: { $0.resource_id == id }) {
            switch problem.type?.split(separator: "/").last {
            case "resource-not-found": throw XPostAccessError.missing
            case "not-authorized-for-resource": throw XPostAccessError.restricted
            default: break
            }
        }
        guard let data, data.id == id, let author = includes?.users?.first(where: { $0.id == data.author_id }) else {
            throw WorkspaceError.invalid(L10n.text("X API 未返回该推文或作者信息。"))
        }
        var post = XPostPayload(id: id, name: author.name, handle: author.username, text: data.body,
                                avatar: author.profile_image_url, date: data.created_at, language: data.lang)
        let metrics = data.public_metrics ?? [:]
        post.statistics = ["likes": metrics["like_count"], "reposts": metrics["retweet_count"] ?? metrics["repost_count"],
                           "replies": metrics["reply_count"], "views": metrics["impression_count"],
                           "quotes": metrics["quote_count"]].compactMapValues { $0 }
        func images(_ post: Post) -> [XPostPayload.Media] {
            let attachments = (post.attachments?.media_keys ?? []).compactMap { key -> XPostPayload.Media? in
                guard let item = includes?.media?.first(where: { $0.media_key == key }),
                      let url = item.url ?? item.preview_image_url else { return nil }
                let kind: XPostSupplement.Media.Kind = item.type == "animated_gif" ? .gif : (item.type == "video" ? .video : .photo)
                return .init(image: url, kind: kind, alt: item.alt_text)
            }
            return (post.article?.images ?? []) + attachments
        }
        post.media = images(data)
        let refs = data.referenced_tweets ?? data.referenced_posts
        if let ref = refs?.first(where: { $0.type == "quoted" }),
           let quote = (includes?.tweets ?? includes?.posts)?.first(where: { $0.id == ref.id }),
           let user = includes?.users?.first(where: { $0.id == quote.author_id }), XPostLink.validHandle(user.username) {
            post.quote = .init(id: ref.id, name: user.name, handle: user.username, text: quote.body, date: quote.created_at)
            post.relatedMedia[ref.id] = images(quote)
        }
        return post
    }
}
