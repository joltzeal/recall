import Foundation

public enum HostPlugin: String, Sendable {
    case credentials = "local.recall.credentials"
    case sites = "local.recall.sites"
}

/// Parsing a declaration never resolves an executable or grants permissions.
public struct PluginManifest: Sendable {
    public struct Entry: Decodable, Identifiable, Sendable {
        public let id, title: String
    }
    public struct Action: Decodable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let placement: String
    }

    private struct Declaration: Decodable {
        struct Version: Decodable { let major, minor: Int }
        struct Runtime: Decodable {
            let kind, entry: String
            let platform, arch: String?
        }
        struct Contributions: Decodable {
            let pages: [Entry]
            let commands: [Entry]?
            let actions: [Action]?
        }
        let id, name, version: String
        let `protocol`: Version
        let runtime: Runtime
        let permissions: [String]
        let optionalPermissions: [String]?
        let contributes: Contributions?
        let actions: [Action]?
    }

    public let id, name, version, runtime, entry: String
    public let major: Int
    public var hostPlugin: HostPlugin? { runtime == "host" ? HostPlugin(rawValue: id) : nil }
    public let pages, commands: [Entry]
    public let actions: [Action]
    public let permissions, optionalPermissions: [String]
    private static let externalLabels = [
        "extension.page": L10n.text("显示插件页面"), "storage.private": L10n.text("使用独立缓存"),
        "network.request": L10n.text("访问指定 HTTPS 服务"), "secrets.private": L10n.text("在插件私有文件中保存登录会话"),
        "search.provide": L10n.text("允许全局搜索检索本地缓存"), "url.open": L10n.text("打开网页链接"),
        "bookmark.propose": L10n.text("建议创建收藏")
    ]
    private static let hostLabels = [
        "credentials.local": L10n.text("管理本机加密凭据和到期提醒"),
        "sites.monitor": L10n.text("保存站点并定期检测已启用的地址")
    ]
    public static let permissionLabels = [
        "record.read": L10n.text("读取所选记录"), "project.document.read": L10n.text("读取项目文档"),
        "task.propose": L10n.text("建议创建待办"), "note.propose": L10n.text("建议创建笔记"),
        "project.document.propose": L10n.text("建议更新项目文档"), "ai.generate": L10n.text("请求 AI 生成")
    ].merging(externalLabels) { original, _ in original }.merging(hostLabels) { original, _ in original }

    private static let limit = 1024 * 1024

    public static func read(_ url: URL) async throws -> Self {
        guard url.isFileURL, url.pathExtension.lowercased() == "json" else {
            throw WorkspaceError.invalid(L10n.text("请选择本地 JSON 文件。"))
        }
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true else {
            throw WorkspaceError.invalid(L10n.text("请选择 JSON 格式的普通文件。"))
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: limit + 1) ?? Data()
        try Task.checkCancellation()
        return try Self(data: data)
    }

    public init(data: Data) throws {
        guard data.count <= Self.limit else { throw WorkspaceError.invalid(L10n.text("清单超过 1 MiB。")) }
        guard let value = try? JSONDecoder().decode(Declaration.self, from: data) else {
            throw WorkspaceError.invalid(L10n.text("清单格式有误，请核对 JSON 和必填字段。"))
        }
        major = value.protocol.major
        guard [1, 2].contains(major), value.protocol.minor >= 0 else {
            throw WorkspaceError.invalid(L10n.text("仅支持 v1 和 v2 插件协议。"))
        }
        guard value.id.utf8.count <= 128,
              value.id.wholeMatch(of: /[a-z][a-z0-9-]*(\.[a-z][a-z0-9-]*)+/) != nil,
              Self.isLabel(value.name), value.version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil else {
            throw WorkspaceError.invalid(L10n.text("请检查插件 ID、名称和三段式版本号。"))
        }
        entry = value.runtime.entry
        let hosted = value.runtime.kind == "host"
        guard ["node", "python", "executable", "host"].contains(value.runtime.kind),
              !entry.contains("\\"), !entry.contains(":"), !entry.contains("\0"),
              entry.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                  !$0.isEmpty && $0 != "." && $0 != ".."
              }) else {
            throw WorkspaceError.invalid(L10n.text("运行时类型或相对入口路径无效。"))
        }
        optionalPermissions = value.optionalPermissions ?? []
        let requested = value.permissions + optionalPermissions
        guard Set(requested).count == requested.count,
              requested.allSatisfy({ Self.permissionLabels[$0] != nil
                  && (value.protocol.major == 2 || Self.externalLabels[$0] == nil)
                  && (hosted || Self.hostLabels[$0] == nil) }) else {
            throw WorkspaceError.invalid(L10n.text("清单包含未知或重复的权限。"))
        }
        var seen = Set<String>()
        if hosted {
            guard major == 2, value.protocol.minor == 0, value.runtime.platform == "macos",
                  let plugin = HostPlugin(rawValue: value.id), value.id == "local.recall." + entry,
                  value.permissions == ["extension.page", plugin == .credentials ? "credentials.local" : "sites.monitor"],
                  optionalPermissions.isEmpty, let contributions = value.contributes,
                  contributions.pages.map(\.id) == ["home"], contributions.commands == nil,
                  contributions.actions == nil, value.actions == nil else {
                throw WorkspaceError.invalid(L10n.text("本机插件的入口或权限与服务不符。"))
            }
            pages = contributions.pages
            commands = []
            actions = []
        } else if major == 2 {
            guard let contributions = value.contributes, !contributions.pages.isEmpty,
                  value.runtime.kind == "executable", value.runtime.platform == "macos",
                  value.runtime.arch == "arm64", value.permissions.contains("extension.page"),
                  value.actions == nil else {
                throw WorkspaceError.invalid(L10n.text("请检查 v2 原生入口、平台和页面声明。"))
            }
            pages = contributions.pages
            commands = contributions.commands ?? []
            actions = contributions.actions ?? []
        } else {
            pages = []
            commands = []
            actions = value.actions ?? []
        }
        guard (pages + commands).allSatisfy({ item in
            seen.insert(item.id).inserted && item.id.wholeMatch(of: /[a-z0-9-]{1,48}/) != nil && Self.isLabel(item.title)
        }), (major == 2 || !actions.isEmpty), actions.allSatisfy({ action in
            seen.insert(action.id).inserted && action.id.wholeMatch(of: /[a-z0-9-]{1,48}/) != nil
                && Self.isLabel(action.title) && ["record.action", "project.action"].contains(action.placement)
        }) else {
            throw WorkspaceError.invalid(L10n.text("请检查动作 ID、标题和入口，至少声明一个动作且 ID 唯一。"))
        }
        id = value.id
        name = value.name
        version = value.version
        runtime = value.runtime.kind
        permissions = value.permissions
    }

    private static func isLabel(_ value: String) -> Bool {
        value.count <= 160 && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && value.rangeOfCharacter(from: .controlCharacters) == nil
    }
}
