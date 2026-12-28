import Foundation

public enum WebResource: String, Sendable, CaseIterable {
    case repository = "GitHub 仓库"
    case release = "GitHub 发布"
    case account = "GitHub 用户"
    case issue = "GitHub Issue"
    case pull = "GitHub PR"
    case documentation = "技术文档"
    case article = "文章"
    case youtube = "YouTube"
    case bilibili = "哔哩哔哩"
    case wechat = "微信公众号"
    case reddit = "Reddit"
    case post = "X 动态"
    case profile = "X 主页"
    case website = "网页"

    // These readers extract the page's HTML text, including navigation and other site chrome.
    package var isWebPage: Bool {
        self == .website || self == .article || self == .documentation
    }

    public static func identify(_ url: URL) -> Self {
        var host = url.host?.lowercased() ?? ""
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = url.path.split(separator: "/").map(String.init)
        let first = path.first ?? ""
        switch host {
        case "github.com":
            if CapturedLink.repository(url) != nil { return .repository }
            guard CapturedLink.githubOwner(first) else { return .website }
            if path.count == 1 { return .account }
            if path.count >= 3 {
                switch path[2] {
                case "issues" where path.count == 4 && Int(path[3]) != nil: return .issue
                case "pull" where path.count >= 4 && Int(path[3]) != nil: return .pull
                case "releases" where path.count >= 4 && ["tag", "latest"].contains(path[3]): return .release
                case "blob", "wiki": return .documentation
                default: break
                }
            }
        case "youtu.be", "youtube.com", "m.youtube.com":
            if host == "youtu.be" || ["watch","shorts","live","embed"].contains(first) { return .youtube }
        case "bilibili.com", "m.bilibili.com", "b23.tv":
            return first == "read" ? .article : .bilibili
        case "mp.weixin.qq.com": return .wechat
        case "reddit.com", "old.reddit.com", "redd.it": return .reddit
        case "x.com", "twitter.com", "mobile.twitter.com", "mobile.x.com":
            if XPostLink(url) != nil { return .post }
            if XProfileLink(url) != nil { return .profile }
        default: break
        }
        if host.hasPrefix("docs.") || ["docs","documentation","manual","reference"].contains(first) {
            return .documentation
        }
        return .website
    }

    public var analysisFocus: String {
        switch self {
        case .repository: "优先从代码、入口和依赖判断用途，用一段简洁\(AppLanguage.current.writingLanguage)说明解决的问题、核心能力和适用场景。只描述有依据的功能，勿把片段当成完整仓库。不要重复仓库名、网页标题、徽章或统计数字。标签优先具体用途和技术，避免 GitHub、开源等泛词。"
        case .release, .issue, .pull: "提炼变更、状态、影响范围和适用版本。"
        case .documentation: "提炼 API 用途、使用条件与关键限制。"
        case .article, .wechat: "提炼论点、知识点和方法。"
        case .youtube, .bilibili: "仅根据提供的简介或字幕总结，注明依据。"
        case .post: "概括推文作者的观点，单独说明引用内容，提取产品、项目及技术名称。区分事实和个人判断。"
        case .profile: "依据 X 博主的公开简介，提炼其自述的创作方向、产品或项目以及适用场景。缺少依据时不要推测身份或过往言论。"
        case .reddit, .account: "区分作者观点、引用和事实。"
        case .website: "提炼网站用途、核心功能与适用人群。"
        }
    }
}

package extension Dictionary where Key == String, Value == String {
    var webResource: WebResource? {
        guard let address = self["url"], let url = URL(string: address) else { return nil }
        if XPostLink(url) != nil { return .post }
        if XProfileLink(url) != nil { return .profile }
        if self["meta.resource"] == WebResource.profile.rawValue { return WebResource.identify(url) }
        return self["meta.resource"].flatMap(WebResource.init(rawValue:)) ?? WebResource.identify(url)
    }
}

public extension WorkspaceRecord {
    var webTitle: String {
        guard webResource == .repository, let url = values["url"].flatMap(URL.init(string:)),
              let path = CapturedLink.repository(url) else { return title }
        if let custom = values["title"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty { return custom }
        return path
    }

    var webResource: WebResource? { values.webResource }

    package var webAttributes: [(key: String, text: String)] {
        let keys: [String]
        switch webResource {
        case .repository: keys = ["language","stars","forks","license","updated","archived"]
        case .account: keys = ["author","repositories","followers"]
        case .release, .issue, .pull: keys = ["repository","version","status","author","published"]
        case .youtube, .bilibili: keys = ["author","duration","published"]
        case .profile: keys = ["author","followers","following","posts","location","published"]
        case .reddit, .post: keys = ["author","community","published"]
        default: keys = ["site","author","section","published","readingTime"]
        }
        return keys.compactMap { key in
            guard let text = values["meta." + key], !text.isEmpty else { return nil }
            return (key, text)
        }
    }

    var webFacts: [String] {
        webAttributes.map { key, text in
            switch key {
            case "stars": return "★ " + text
            case "forks": return "Fork " + text
            case "published","updated": return String(text.prefix(10))
            case "repositories": return text + " 个仓库"
            case "followers": return text + " 位关注者"
            case "following": return "正在关注 " + text
            case "posts": return text + " 条推文"
            default: return text
            }
        }
    }
}
