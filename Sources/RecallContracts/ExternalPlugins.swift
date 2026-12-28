import Foundation

public struct PluginPackage: Sendable {
    public let manifest: PluginManifest
    public let archive: Data

    public init(manifest: PluginManifest, archive: Data) {
        self.manifest = manifest
        self.archive = archive
    }
}

public struct InstalledPlugin: Identifiable, Sendable {
    public var id: String { manifest.id }
    public let manifest: PluginManifest
    public let revision: UUID
    public var enabled: Bool
    public var server: String
    public var mediaServer: String
    public var grants: Set<String>

    public init(manifest: PluginManifest, revision: UUID, enabled: Bool, server: String, grants: Set<String>, mediaServer: String = "") {
        self.manifest = manifest
        self.revision = revision
        self.enabled = enabled
        self.server = server
        self.mediaServer = mediaServer
        self.grants = grants
    }
}

public struct PluginAction: Sendable, Hashable {
    public let action, title: String
    public let subtitle, confirm: String?
    public let preview: Values
    public let parameters: Data

    public init(_ action: String, title: String = "", subtitle: String? = nil,
                confirm: String? = nil, preview: Values = [:], parameters: Data = Data("{}".utf8)) {
        self.action = action
        self.title = title
        self.subtitle = subtitle
        self.confirm = confirm
        self.preview = preview
        self.parameters = parameters
    }
}

public struct PluginPage: Sendable {
    public struct Input: Identifiable, Decodable, Sendable {
        public let id, label, kind: String
        public let value: String?
        public let required: Bool
        public let readOnly: Bool?
    }

    public let title: String
    public let text: String?
    public let fields: [Input]
    public let submit: PluginAction?
    public let folders, filters: [PluginAction]
    public let preview: Values
    public let scope: String?
    public let webPath: String?
    public let actions: [PluginAction]
    public let draft: Draft?
    public let link: URL?

    public init(title: String, text: String?, fields: [Input], submit: PluginAction?,
                actions: [PluginAction], draft: Draft?, link: URL?, folders: [PluginAction] = [],
                filters: [PluginAction] = [], preview: Values = [:], scope: String? = nil, webPath: String? = nil) {
        self.title = title
        self.text = text
        self.fields = fields
        self.submit = submit
        self.actions = actions
        self.draft = draft
        self.link = link
        self.folders = folders
        self.filters = filters
        self.preview = preview
        self.scope = scope
        self.webPath = webPath
    }
}

public struct PluginMatch: Sendable {
    public let plugin: InstalledPlugin
    public let item: PluginAction

    public init(plugin: InstalledPlugin, item: PluginAction) {
        self.plugin = plugin
        self.item = item
    }
}

/// The plugin receives only a fresh projection of the user-selected bookmark.
public struct PluginBookmark: Sendable {
    public let revision: Int
    public let title, url: String
    public let validate: @Sendable () async throws -> Void

    public init(_ row: WorkspaceRecord, workspace: Workspace) throws {
        guard let owner = workspace[row.id.feature], owner.layout == .bookmarks,
              let address = row.values["url"] else { throw WorkspaceError.unavailable }
        revision = row.revision
        title = row.title
        url = address
        validate = {
            let current = try await owner.reader.list(query: "").first { $0.id == row.id }
            guard current?.revision == row.revision, current?.values["url"] == address else {
                throw WorkspaceError.conflict
            }
        }
    }
}

public protocol PluginHosting: Sendable {
    func inspect(_ url: URL) async throws -> PluginPackage
    func installed() async throws -> [InstalledPlugin]
    func install(_ package: PluginPackage, replacing revision: UUID?) async throws -> InstalledPlugin
    func update(_ plugin: InstalledPlugin) async throws -> InstalledPlugin
    func remove(_ plugin: InstalledPlugin) async throws
    func invoke(_ plugin: InstalledPlugin, action: PluginAction, input: Values,
                bookmark: PluginBookmark?) async throws -> PluginPage
    func search(_ query: String) async throws -> [PluginMatch]
    func thumbnail(_ plugin: InstalledPlugin, path: String) async throws -> Data?
}

public extension PluginHosting {
    func thumbnail(_ plugin: InstalledPlugin, path: String) async throws -> Data? { nil }
}
