import Foundation

package struct XProfileLink: Sendable {
    private static let reserved: Set<String> = [
        "about", "account", "accounts", "bookmarks", "compose", "communities", "connect_people", "download", "explore",
        "hashtag", "help", "home", "i", "intent", "jobs", "lists", "login", "logout", "messages",
        "notifications", "oauth", "password_reset", "privacy", "search", "sessions", "settings", "share", "signup",
        "spaces", "status", "statuses", "topics", "tos", "widgets"
    ]

    package enum Tab: String, Sendable {
        case media, articles, highlights, replies = "with_replies"

        package var label: String {
            switch self {
            case .media: L10n.text("媒体")
            case .articles: L10n.text("文章")
            case .highlights: L10n.text("精选")
            case .replies: L10n.text("回复")
            }
        }
    }

    package let identifier: String
    package let usesID: Bool
    package let tab: Tab?
    package var handle: String? { usesID ? nil : identifier }

    package init?(_ url: URL) {
        guard let path = XPostLink.path(url) else { return nil }
        if let match = path.wholeMatch(of: /\/i\/user\/([1-9][0-9]{0,19})\/?/) {
            identifier = String(match.1)
            usesID = true
            tab = nil
            return
        }
        guard let match = path.wholeMatch(of: /\/@?([a-zA-Z0-9_]{1,15})(?:\/([a-z_]+))?\/?/),
              !Self.reserved.contains(match.1.lowercased()) else { return nil }
        tab = match.2.flatMap { Tab(rawValue: String($0)) }
        guard match.2 == nil || tab != nil else { return nil }
        identifier = String(match.1)
        usesID = false
    }

    // Each tab is a distinct bookmark. Share parameters never enter the lookup.
    package var identity: String {
        let path = usesID ? "i/user/" + identifier : identifier.lowercased()
        return "https://x.com/" + path + (tab.map { "/" + $0.rawValue } ?? "")
    }

    package static func website(_ value: String) -> URL? {
        guard let url = URL(string: value), url.absoluteString.utf8.count <= 512,
              ["https", "http"].contains(url.scheme?.lowercased()), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }
}

package extension WorkspaceRecord {
    var xProfileLink: XProfileLink? {
        values["url"].flatMap(URL.init(string:)).flatMap(XProfileLink.init)
    }

    var profileBio: String {
        for key in ["sourceText", "sourceDescription"] {
            if let text = values[key], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return ""
    }

    var xAuthorHandle: String? {
        guard let profile = xProfileLink else { return xPostHandle }
        if let author = values["meta.author"], author.hasPrefix("@"),
           XPostLink.validHandle(String(author.dropFirst())),
           profile.handle == nil || profile.handle?.lowercased() == author.dropFirst().lowercased() {
            return author
        }
        return profile.handle.map { "@" + $0 }
    }
}
