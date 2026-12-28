import Foundation
import RecallContracts

struct XProfileProvider: ContentProvider {
    let name = WebResource.profile.rawValue
    let allowsWebFallback = false
    let settings: WebPreferences
    var client = PublicReader()
    var authorized: @Sendable (URL) async throws -> PublicResponse = XPostToken.request

    func supports(_ url: URL) -> Bool {
        PublicReader.allows(url) && XProfileLink(url) != nil
    }

    func read(_ url: URL) async throws -> SourceMaterial {
        guard supports(url), let link = XProfileLink(url) else { throw WorkspaceError.unavailable }
        try Task.checkCancellation()
        let mode = settings.xPostMode
        let profile: Profile
        switch mode {
        case .fx:
            let key = link.usesID ? "id:" + link.identifier : link.identifier
            guard let endpoint = URL(string: "https://api.fxtwitter.com/2/profile/" + key) else {
                throw WorkspaceError.unavailable
            }
            let response = try await client.request(endpoint, "application/json")
            try check(response.status)
            let result = try JSONDecoder().decode(FXResponse.self, from: response.data)
            try check(result.code)
            guard let user = result.user else { throw WorkspaceError.unavailable }
            profile = Profile(user)
        case .official:
            let path = link.usesID ? link.identifier : "by/username/" + link.identifier
            var parts = URLComponents(string: "https://api.x.com/2/users/" + path)
            parts?.queryItems = [.init(name: "user.fields", value:
                "created_at,description,entities,location,profile_banner_url,profile_image_url,protected,public_metrics,url,verified,verified_type")]
            guard let endpoint = parts?.url else { throw WorkspaceError.unavailable }
            let response = try await authorized(endpoint)
            if [401, 403].contains(response.status) { throw WorkspaceError.invalid(L10n.text("请检查 X API 令牌与读取权限。")) }
            try check(response.status)
            let result = try JSONDecoder().decode(OfficialResponse.self, from: response.data)
            guard let user = result.data else { throw WorkspaceError.invalid(L10n.text("无法读取此 X 账号的公开资料。")) }
            profile = Profile(user)
        case .embed, .local:
            throw WorkspaceError.invalid(L10n.text("请在「浏览器与网页」中开启 FxEmbed 或官方 API 读取博主资料。"))
        }
        try Task.checkCancellation()
        guard settings.xPostMode == mode else { throw CancellationError() }
        let matches = link.usesID ? link.identifier == profile.id : link.identifier.lowercased() == profile.handle.lowercased()
        guard matches, XPostLink.validHandle(profile.handle), profile.id.wholeMatch(of: /[1-9][0-9]{0,19}/) != nil else {
            throw WorkspaceError.invalid(L10n.text("返回的账号与收藏的博主不一致，请稍后重试。"))
        }
        return try await material(profile)
    }

    private func check(_ status: Int) throws {
        switch status {
        case 200: return
        case 403: throw WorkspaceError.invalid(L10n.text("该博主的资料已限制访问。"))
        case 404, 410: throw WorkspaceError.invalid(L10n.text("找不到该博主，请检查主页地址。"))
        default: throw WorkspaceError.webHTTP(status)
        }
    }

    private func material(_ profile: Profile) async throws -> SourceMaterial {
        async let avatar = image(profile.avatar, avatar: true)
        async let banner = image(profile.banner, avatar: false)
        let (portrait, cover) = await (avatar, banner)
        try Task.checkCancellation()
        let incomplete = (profile.avatar != nil && portrait == nil) || (profile.banner != nil && cover == nil)
        let website = profile.website.flatMap(XProfileLink.website)?.absoluteString
        let metadata: [SourceMaterial.Metadata: String?] = [
            .site: "X", .resource: name, .author: "@" + profile.handle, .profileID: profile.id,
            .canonical: "https://x.com/" + profile.handle, .published: profile.joined,
            .location: profile.location, .website: website, .verification: profile.verification,
            .protected: profile.isProtected ? "1" : nil, .banner: cover?.url.absoluteString,
            .followers: profile.followers.flatMap { $0 >= 0 ? String($0) : nil },
            .following: profile.following.flatMap { $0 >= 0 ? String($0) : nil },
            .posts: profile.posts.flatMap { $0 >= 0 ? String($0) : nil },
            .warning: incomplete ? L10n.text("部分图片未能加载，可刷新博主资料重试。") : nil
        ]
        let bio = profile.bio.trimmingCharacters(in: .whitespacesAndNewlines)
        let tags = bio.matches(of: /(?:^|[^\p{L}\p{N}_])#([\p{L}\p{M}\p{N}_]{1,60})/).map { String($0.1) }
        let title = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var result = SourceMaterial(title: title.isEmpty ? "@" + profile.handle : title,
            description: bio, text: bio, keywords: NoteTags.parse(tags.joined(separator: " ")),
            image: portrait?.url, preview: portrait?.preview, metadata: metadata.compactMapValues { $0 })
        result.postImages["banner"] = cover?.preview.data
        result.postImagesIncomplete = incomplete
        return result
    }

    private func image(_ raw: String?, avatar: Bool) async -> (url: URL, preview: CollectionPreview)? {
        guard let raw, let url = URL(string: raw), PublicReader.allows(url),
              url.host?.lowercased() == "pbs.twimg.com" else { return nil }
        var candidates = [url]
        if avatar, url.path.hasPrefix("/profile_images/"), url.path.contains("_normal.") {
            if let large = URL(string: raw.replacingOccurrences(of: "_normal.", with: "_400x400.")) {
                candidates.insert(large, at: 0)
            }
        } else if !avatar, url.path.hasPrefix("/profile_banners/"), Int(url.lastPathComponent) != nil {
            candidates.insert(url.appending(component: "1500x500"), at: 0)
        }
        return await client.firstThumbnail(candidates, timeout: .seconds(10))
    }

    private struct FXResponse: Decodable {
        struct User: Decodable {
            struct Website: Decodable { let url: String? }
            struct Verification: Decodable {
                let verified: Bool?
                let type: String?
            }
            let id, screen_name, name: String
            let avatar_url, banner_url, description, location, joined: String?
            let followers, following, statuses: Int?
            let protected: Bool?
            let website: Website?
            let verification: Verification?
        }

        let code: Int
        let user: User?
    }

    private struct OfficialResponse: Decodable {
        struct User: Decodable {
            struct Metrics: Decodable {
                let followers_count, following_count, post_count, tweet_count: Int?
            }
            struct Entities: Decodable {
                struct Links: Decodable {
                    struct Link: Decodable { let expanded_url: String? }
                    let urls: [Link]?
                }
                let url: Links?
            }
            let id, username, name: String
            let profile_image_url, profile_banner_url, description, location, created_at, url, verified_type: String?
            let verified, protected: Bool?
            let public_metrics: Metrics?
            let entities: Entities?
        }

        let data: User?
    }

    private struct Profile {
        let id, handle, name, bio: String
        let avatar, banner, website, location, joined, verification: String?
        let followers, following, posts: Int?
        let isProtected: Bool

        init(_ user: FXResponse.User) {
            id = user.id
            handle = user.screen_name
            name = user.name
            bio = user.description ?? ""
            avatar = user.avatar_url
            banner = user.banner_url
            website = user.website?.url
            location = user.location
            followers = user.followers
            following = user.following
            posts = user.statuses
            verification = user.verification?.verified == true ? user.verification?.type ?? "verified" : nil
            isProtected = user.protected == true
            let date = DateFormatter()
            date.locale = Locale(identifier: "en_US_POSIX")
            date.dateFormat = "EEE MMM dd HH:mm:ss Z yyyy"
            joined = user.joined.flatMap { date.date(from: $0) }.map { String($0.ISO8601Format().prefix(10)) }
        }

        init(_ user: OfficialResponse.User) {
            id = user.id
            handle = user.username
            name = user.name
            bio = user.description ?? ""
            avatar = user.profile_image_url
            banner = user.profile_banner_url
            website = user.entities?.url?.urls?.first?.expanded_url ?? user.url
            location = user.location
            followers = user.public_metrics?.followers_count
            following = user.public_metrics?.following_count
            posts = user.public_metrics?.post_count ?? user.public_metrics?.tweet_count
            verification = user.verified == true ? user.verified_type ?? "verified" : nil
            isProtected = user.protected == true
            joined = user.created_at.map { String($0.prefix(10)) }
        }
    }
}
