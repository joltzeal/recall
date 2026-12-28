import Foundation
import Testing
import RecallContracts
import RecallComposition
@testable import RecallPlatform
@testable import RecallDesignSystem

private final class VaultFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        if let url = request.url, url.path == "/api/v1/media/screenshots/second.png" {
            let response = HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil,
                headerFields: ["Location": "https://assets.invalid:9443/bucket/screenshots/second.png?v=2"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        if let url = request.url, url.host == "assets.invalid" || url.host == "i.ytimg.com" || url.path.hasPrefix("/api/v1/media/") {
            if url.host == "assets.invalid" {
                #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                #expect(request.value(forHTTPHeaderField: "Origin") == nil)
                #expect(!request.httpShouldHandleCookies)
                #expect(url.port == 9443)
                #expect(url.query == "v=2")
            }
            if url.host == "i.ytimg.com" {
                #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                #expect(!request.httpShouldHandleCookies)
                #expect(url.query == "v=1")
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                           headerFields: ["Content-Type": "image/png"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            client?.urlProtocol(self, didLoad: Data(base64Encoded: png)!)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard let url = request.url, url.host == "vault.invalid" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let row = #"{"id":"11111111-1111-4111-8111-111111111111","title":"Swift 中文资料","url":"https://example.org","description":"合成内容","metadata":{"data":{"media":[{"kind":"video"},{"kind":"image","thumbnailUrl":"","url":"/api/v1/media/uploads/thumb.png","width":600,"height":800},{"kind":"image","thumbnailUrl":"/api/v1/media/screenshots/second.png","url":"https://assets.invalid:9443/full.png?v=2"}]}}}"#
        let json: String
        switch (request.httpMethod, url.path) {
        case ("POST", "/api/auth/sign-in/email"), ("POST", "/api/auth/sign-out"): json = "{}"
        case ("GET", "/api/auth/get-session"): json = #"{"user":{"id":"sample"},"token":"omitted"}"#
        case ("GET", "/api/v1/vaults/shared"):
            json = #"{"success":true,"data":{"items":[{"id":"33333333-3333-4333-8333-333333333333","title":"开发资料","role":"editor","resourceCount":1,"cover":"https://i.ytimg.com/avatar.png?v=1","cardBackgroundImage":"https://127.0.0.1/private.png"}]}}"#
        case ("GET", "/api/v1/vaults"):
            json = #"{"success":true,"data":{"items":[{"id":"33333333-3333-4333-8333-333333333333","title":"开发资料","description":"演示","resourceCount":1,"cover":"📘","cardBackgroundImage":"/api/v1/media/screenshots/cover.png"}]}}"#
        case ("GET", "/api/v1/vaults/33333333-3333-4333-8333-333333333333"):
            json = #"{"success":true,"data":{"vault":{"title":"开发资料"},"spaces":[{"id":"44444444-4444-4444-8444-444444444444","name":"语言"}]}}"#
        case ("GET", "/api/v1/resources") where url.query?.contains("scope=") == true:
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let scope = query.first { $0.name == "scope" }?.value ?? ""
            let title = scope == "owned" ? "开发资料" : "共享资料"
            let card = #"{"vaultId":"33333333-3333-4333-8333-333333333333","vaultTitle":"\#(title)","spaceName":"语言",\#(row.dropFirst())"#
            if let cursor = query.first(where: { $0.name == "cursor" }) {
                #expect(cursor.value == "next+1/=")
                let extra = #"{"id":"22222222-2222-4222-8222-222222222222","title":"下一页"}"#
                json = #"{"success":true,"data":{"items":[\#(card),\#(extra)],"nextCursor":null}}"#
            } else {
                json = #"{"success":true,"data":{"items":[\#(card)],"nextCursor":"next+1/="}}"#
            }
        case ("GET", "/api/v1/resources"):
            json = #"{"success":true,"data":{"items":[\#(row)]}}"#
        case ("GET", "/api/v1/resources/11111111-1111-4111-8111-111111111111"):
            json = #"{"success":true,"data":{"id":"11111111-1111-4111-8111-111111111111","metadata":{"data":{"extra":{"aiSummary":{"text":"摘要内容"}},"tree":[{"name":"示例.swift"}]}},"annotation":{"checked":true,"rating":4,"comment":"批注","updatedAt":"v1"}}}"#
        case ("PATCH", "/api/v1/resources/11111111-1111-4111-8111-111111111111/annotation"),
             ("POST", "/api/v1/resources/11111111-1111-4111-8111-111111111111/star"):
            json = #"{"success":true,"data":{}}"#
        case ("GET", "/api/v1/search"): json = #"{"success":true,"data":{"resources":[\#(row)]}}"#
        case ("GET", "/api/v1/resource-stash"): json = #"{"success":true,"data":{"items":[\#(row)]}}"#
        case ("POST", "/api/v1/resource-stash"): json = #"{"success":true,"data":{"id":"22222222-2222-4222-8222-222222222222"}}"#
        default:
            Issue.record("出现未预期的网络调用")
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private let packages = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().appending(path: "plugins/nexus-vault/Releases")
private let vaultRelease = packages.appending(path: "NexusVault-0.7.0-arm64.recallplugin")

@Test func pluginV2PreviewAndUntrustedPackage() async throws {
    let declaration = """
    {"id":"dev.example.reader","name":"阅读","version":"0.1.0","protocol":{"major":2,"minor":0},
    "runtime":{"kind":"executable","entry":"bin/reader","platform":"macos","arch":"arm64"},
    "permissions":["extension.page"],"optionalPermissions":["search.provide"],
    "contributes":{"pages":[{"id":"home","title":"阅读"}]}}
    """
    let manifest = try PluginManifest(data: Data(declaration.utf8))
    #expect(manifest.optionalPermissions == ["search.provide"])
    for (old, new) in [("bin/reader", "../reader"), ("search.provide", "extension.page"), ("macos", "unknown")] {
        let invalid = Data(declaration.replacingOccurrences(of: old, with: new).utf8)
        #expect(throws: WorkspaceError.self) { try PluginManifest(data: invalid) }
    }
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".recallplugin")
    defer { try? FileManager.default.removeItem(at: file) }
    try Data(declaration.utf8).write(to: file)
    let host = LocalPluginHost(database: file)
    await #expect(throws: WorkspaceError.self) { try await host.inspect(file) }
}

@Test func vaultRequestBindsSecretToOriginAndAction() throws {
    let params: PluginObject = ["originSetting": "server", "session": "private", "method": "POST",
        "path": VaultService.loginPath, "query": Values(), "secretFields": ["password": "secret-local"]]
    func login(_ action: String, _ token: String) throws -> URLRequest {
        try VaultService.request(params, action: action, origin: "https://vault.invalid",
                                 input: ["email": "test@example.org", "password": "sample"],
                                 secret: token, selection: "sample", bookmark: nil)
    }
    #expect(throws: WorkspaceError.self) { try login("search", "secret-local") }
    #expect(throws: WorkspaceError.self) { try login("login", "secret-other") }
    let request = try login("login", "secret-local")
    let data = try #require(request.httpBody)
    #expect(try JSONDecoder().decode(Values.self, from: data)["password"] == "sample")
    let filtered = try VaultService.filtered(Data(#"{"user":{"id":"sample","email":"hidden"},"token":"hidden"}"#.utf8),
                                             path: VaultService.sessionPath)
    #expect(filtered["token"] == nil)
    #expect(filtered["user"] as? Values == ["id": "sample"])
}

#if arch(arm64)
@Test(.enabled(if: FileManager.default.fileExists(atPath: vaultRelease.path)))
func vaultPackageLifecycleAndIsolatedProcess() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = folder.appending(path: "local.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: database)
    let host = LocalPluginHost(database: database) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VaultFixture.self]
        return URLSession(configuration: config)
    }
    let package = try await host.inspect(vaultRelease)
    #expect(package.manifest.major == 2)
    #expect(package.manifest.pages.first?.id == "home")
    let old = packages.appending(path: "NexusVault-0.6.0-arm64.recallplugin")
    var prior: UUID?
    if FileManager.default.fileExists(atPath: old.path) {
        let previous = try await host.install(host.inspect(old), replacing: nil)
        var withAccess = previous
        withAccess.grants = ["search.provide"]
        prior = try await host.update(withAccess).revision
    }
    let installed = try await host.install(package, replacing: prior)
    #expect(installed.grants.isEmpty)
    if prior != nil {
        let downgrade = try await host.inspect(old)
        await #expect(throws: WorkspaceError.self) { try await host.install(downgrade, replacing: installed.revision) }
    }
    let restarted = LocalPluginHost(database: database)
    #expect(try await restarted.installed().first?.manifest.version == "0.7.0")
    await #expect(throws: WorkspaceError.self) { try await host.install(package, replacing: installed.revision) }
    let altered = PluginPackage(manifest: package.manifest, archive: package.archive + Data([0]))
    await #expect(throws: WorkspaceError.self) { try await host.install(altered, replacing: installed.revision) }
    var config = installed
    config.server = "http://vault.invalid"
    await #expect(throws: WorkspaceError.self) { try await host.update(config) }
    config.server = "https://vault.invalid/"
    config.grants = ["note.propose", "bookmark.propose", "record.read"]
    let plugin = try await host.update(config)
    await #expect(throws: WorkspaceError.conflict) { try await restarted.remove(installed) }
    let home = try await host.invoke(plugin, action: PluginAction("home"), input: [:], bookmark: nil)
    #expect(home.fields.map(\.kind) == ["text", "secret"])
    let login = try #require(home.submit)
    let page = try await host.invoke(plugin, action: login, input: ["email": "sample@example.org", "password": "sample"], bookmark: nil)
    #expect(page.actions.contains { $0.action == "stash" })
    let stash = try await host.invoke(plugin, action: PluginAction("stash"), input: [:], bookmark: nil)
    #expect(stash.actions.first?.title == "Swift 中文资料")
    let online = try await host.invoke(plugin, action: PluginAction("online-search"), input: ["query": "中文"], bookmark: nil)
    #expect(online.actions.first?.title == "Swift 中文资料")
    #expect(try await host.search("中文").isEmpty)
    var optIn = plugin
    optIn.grants.insert("search.provide")
    let enabled = try await host.update(optIn)
    let matches = try await host.search("Swift 中文")
    let hit = try #require(matches.first)
    #expect(hit.plugin.revision == enabled.revision)
    #expect(hit.item.title == "Swift 中文资料")
    let detail = try await host.invoke(enabled, action: hit.item, input: [:], bookmark: nil)
    let note = try #require(detail.actions.first { $0.action == "draft-note" })
    let proposal = try await host.invoke(enabled, action: note, input: [:], bookmark: nil)
    #expect(proposal.draft?.values["body"]?.contains("合成内容") == true)
    #expect(try await workspace.search("合成内容").isEmpty)
    let favorite = try #require(detail.actions.first { $0.action == "draft-bookmark" })
    let draft = try await host.invoke(enabled, action: favorite, input: [:], bookmark: nil)
    let record = try await workspace.save(#require(draft.draft))
    let selected = try PluginBookmark(record, workspace: workspace)
    let form = try await host.invoke(enabled, action: PluginAction("send-bookmark"), input: [:], bookmark: selected)
    let submit = try #require(form.submit)
    let values = ["url": selected.url, "title": selected.title]
    let saved = try await host.invoke(enabled, action: submit, input: values, bookmark: selected)
    #expect(saved.title == selected.title)
    var edit = Draft(editing: record)
    edit.values["title"] = "已更新"
    _ = try await workspace.save(edit)
    await #expect(throws: WorkspaceError.conflict) {
        try await host.invoke(enabled, action: submit, input: values, bookmark: selected)
    }
    _ = try await host.invoke(enabled, action: PluginAction("logout"), input: [:], bookmark: nil)
    #expect(try await host.search("中文").isEmpty)
    var off = enabled
    off.enabled = false
    let disabled = try await host.update(off)
    #expect(try await host.search("中文").isEmpty)
    await #expect(throws: WorkspaceError.self) {
        try await host.invoke(disabled, action: PluginAction("home"), input: [:], bookmark: nil)
    }
    try await host.remove(disabled)
    #expect(try await restarted.installed().isEmpty)
}

@Test func vaultImageSources() {
    let server = "https://vault.invalid"
    #expect(VaultImage("/api/v1/media/uploads/a%20b.jpg", server: server)?.url.absoluteString ==
            server + "/api/v1/media/uploads/a%20b.jpg")
    #expect(VaultImage("/api/v1/social-video/media?url=https%3A%2F%2Fexample.org", server: server)?.authenticated == true)
    #expect(VaultImage("https://pbs.twimg.com/media/thumb.jpg", server: server)?.authenticated == false)
    for bad in ["/api/v1/media/../private", "/api/v1/media/%2e%2e/private", "/api/auth/get-session",
                "http://i.ytimg.com/cover", "https://i.ytimg.com:8443/cover", "https://user@i.ytimg.com/cover",
                "https://evil-ytimg.com/cover", "//192.168.1.1/api/v1/media/x", "file:///private/image"] {
        #expect(VaultImage(bad, server: server) == nil)
    }
}

private let coverRelease = packages.appending(path: "NexusVault-0.9.0-arm64.recallplugin")

@Test(.enabled(if: FileManager.default.fileExists(atPath: coverRelease.path)))
@MainActor func externalPluginLibraryCovers() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = LocalPluginHost(database: folder.appending(path: "test.sqlite")) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VaultFixture.self]
        return URLSession(configuration: config)
    }
    var previous: UUID?
    if FileManager.default.fileExists(atPath: collectionRelease.path) {
        previous = try await host.install(host.inspect(collectionRelease), replacing: nil).revision
    }
    var info = try await host.install(host.inspect(coverRelease), replacing: previous)
    info.server = "https://vault.invalid"
    info.grants.insert("search.provide")
    let plugin = try await host.update(info)
    func invoke(_ action: PluginAction, _ input: Values = [:]) async throws -> PluginPage {
        try await host.invoke(plugin, action: action, input: input, bookmark: nil)
    }
    _ = try await invoke(PluginAction("login"), ["email": "sample@example.org", "password": "sample"])
    let library = try await invoke(PluginAction("overview"))
    let folderItem = try #require(library.folders.first)
    #expect(folderItem.preview["symbol"] == "📘")
    #expect(folderItem.preview["description"] == "演示")
    let path = try #require(folderItem.preview["image"])
    #expect(path == "/api/v1/media/screenshots/cover.png")
    #expect(try await host.thumbnail(plugin, path: "/api/v1/media/unlisted.png") == nil)
    let images = PluginImages()
    let cover = await images.load(path, host: host, plugin: plugin)
    #expect(cover?.width == 1)
    #expect(images.cached(path) != nil)
    #expect(try await host.search("中文").isEmpty)
    let recent = try await invoke(#require(library.actions.first { $0.action == "recent" }))
    #expect(recent.actions.first?.preview["image"] == "/api/v1/media/uploads/thumb.png")
    #expect(try await host.search("中文").count == 1)
    let shared = try await invoke(PluginAction("shared"))
    let item = try #require(shared.folders.first)
    #expect(item.preview["role"] == "editor")
    #expect(item.preview["image"] == "")
    let avatar = try #require(item.preview["avatar"])
    #expect(avatar.hasPrefix("image-"))
    #expect(try await host.thumbnail(plugin, path: avatar) != nil)
    _ = try await invoke(PluginAction("logout"))
    #expect(try await host.thumbnail(plugin, path: path) == nil)
    #expect(try await host.thumbnail(plugin, path: avatar) == nil)
}

@Test func vaultProviderPreviewImages() throws {
    let body = #"{"success":true,"data":{"items":[{"metadataDataJson":{"preview":{"data":{"media":[{"kind":"image","previewUrl":"p","url":"a"},{"kind":"video","previewUrl":"b","url":"movie"},{"kind":"image","url":"c"}]}}}}]}}"#
    let filtered = try VaultService.filtered(Data(body.utf8), path: "/api/v1/resource-stars", image: { $0 })
    let data = try #require(filtered["data"] as? PluginObject)
    let items = try #require(data["items"] as? [PluginObject])
    let media = try #require(items.first?["gallery"] as? [Values])
    #expect(media.map { $0["image"] } == ["p", "b", "c"])
    #expect(media.first?["full"] == "a")
    #expect(media[1]["full"] == nil)
}

private let globalRelease = packages.appending(path: "NexusVault-0.12.0-arm64.recallplugin")

@Test func recentRequestsBindScopeOrderAndCursor() throws {
    let query = ["scope": "owned", "sort": "createdAt", "order": "desc", "limit": "24", "cursor": "next+1/="]
    func request(_ fields: Values, action: String = "load-more") throws -> URLRequest {
        let parameters = try JSONEncoder().encode(["scope": "owned", "cursor": "next+1/="])
        let params: PluginObject = ["method": "GET", "originSetting": "server", "session": "private",
                                    "path": "/api/v1/resources", "query": fields]
        return try VaultService.request(params, action: action, origin: "https://vault.invalid:8443",
                                        input: [:], secret: "", selection: "", bookmark: nil, parameters: parameters)
    }
    let url = try #require(try request(query).url)
    #expect(url.port == 8443)
    #expect(url.query?.contains("next%2B1") == true)
    for (key, value) in ["scope": "shared", "sort": "position", "order": "asc", "limit": "50",
                         "cursor": "other", "vaultId": "33333333-3333-4333-8333-333333333333"] {
        var changed = query
        changed[key] = value
        #expect(throws: WorkspaceError.self) { try request(changed) }
    }
    for action in ["overview", "shared", "recent", "resources"] {
        #expect(throws: WorkspaceError.self) { try request(query, action: action) }
    }
}

@Test(.enabled(if: FileManager.default.fileExists(atPath: globalRelease.path)))
@MainActor func externalScopedFeedAppendsInPlaceAndCachesPages() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = LocalPluginHost(database: folder.appending(path: "global.sqlite")) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VaultFixture.self]
        return URLSession(configuration: configuration)
    }
    var settings = try await host.install(host.inspect(globalRelease), replacing: nil)
    settings.server = "https://vault.invalid"
    let plugin = try await host.update(settings)
    func invoke(_ action: PluginAction) async throws -> PluginPage {
        try await host.invoke(plugin, action: action, input: [:], bookmark: nil)
    }
    let login = try await invoke(PluginAction("home"))
    _ = try await host.invoke(plugin, action: #require(login.submit),
                              input: ["email": "test@example.org", "password": "sample"], bookmark: nil)
    let cache = PluginPageCache()
    let dashboard = try await DashboardVaults.fetch(plugin, from: host)
    let vault = try #require(dashboard.page.folders.first)
    #expect(vault.action == "spaces" && vault.title == "开发资料")
    let resource = try #require(dashboard.recent?.actions.first)
    #expect(resource.action == "detail" && resource.title == "Swift 中文资料")
    cache.store(dashboard, revision: plugin.revision)
    #expect(cache.dashboardParent(of: vault, revision: plugin.revision)?.action.action == "overview")
    #expect(cache.dashboardParent(of: resource, revision: UUID()) == nil)
    let detail = try await invoke(vault)
    #expect(detail.title == vault.title && !detail.filters.isEmpty)
    for (tab, title) in [("overview", "开发资料"), ("shared", "共享资料")] {
        let command = PluginAction(tab)
        let wall = try await invoke(command)
        var location = PluginPanel.Location(page: wall, action: command)
        let first = try #require(location.nextRecent)
        location.appendRecent(try await invoke(first), for: first)
        #expect(location.nextRecent == nil)
        let card = try #require(location.recent?.actions.first)
        #expect(card.preview["location"] == title + " / 语言")
        #expect(PluginPhoto.photos(card.preview).count == 2)
        #expect(card.preview["webPath"]?.contains("/dashboard/vault/33333333-3333-4333-8333-333333333333#resource-") == true)
        let next = try #require(location.loadMore)
        location.appendRecent(try await invoke(next), for: next)
        #expect(location.loadMore == nil)
        #expect(location.nextRecent == nil)
        #expect(location.recent?.actions.map(\.title) == ["Swift 中文资料", "下一页"])
        #expect(location.page.folders == wall.folders)
        cache.store(location, revision: plugin.revision)
    }
    let owned = cache.page(PluginAction("overview"), revision: plugin.revision)
    #expect(owned?.recent?.actions.first?.preview["location"] == "开发资料 / 语言")
    #expect(owned?.recent?.actions.count == 2)
    #expect(owned?.nextRecent == nil)
    #expect(cache.page(PluginAction("shared"), revision: UUID()) == nil)
}

private let feedRelease = packages.appending(path: "NexusVault-0.11.0-arm64.recallplugin")

@Test(.enabled(if: FileManager.default.fileExists(atPath: feedRelease.path)))
@MainActor func externalFeedUsesResourceCardsAndScopedCache() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = LocalPluginHost(database: folder.appending(path: "feed.sqlite")) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VaultFixture.self]
        return URLSession(configuration: configuration)
    }
    var settings = try await host.install(host.inspect(feedRelease), replacing: nil)
    settings.server = "https://vault.invalid"
    let plugin = try await host.update(settings)
    let login = try await host.invoke(plugin, action: PluginAction("home"), input: [:], bookmark: nil)
    _ = try await host.invoke(plugin, action: #require(login.submit),
                              input: ["email": "test@example.org", "password": "sample"], bookmark: nil)
    let command = PluginAction("shared")
    let wall = try await host.invoke(plugin, action: command, input: [:], bookmark: nil)
    let folderID = try #require(wall.folders.first?.preview["id"])
    var location = PluginPanel.Location(page: wall, action: command)
    let request = try #require(location.nextRecent)
    let recent = try await host.invoke(plugin, action: request, input: [:], bookmark: nil)
    location.appendRecent(recent, for: request)
    #expect(location.nextRecent == nil)
    #expect(recent.preview[folderID] == "/api/v1/media/uploads/thumb.png")
    let card = try #require(recent.actions.first)
    #expect(card.action == "detail")
    #expect(PluginPhoto.photos(card.preview).count == 2)
    let cache = PluginPageCache()
    cache.store(location, revision: plugin.revision)
    #expect(cache.page(command, revision: plugin.revision)?.recent?.actions.first == card)
    #expect(cache.page(command, revision: UUID()) == nil)
    #expect(cache.page(PluginAction("overview"), revision: plugin.revision) == nil)
    cache.clear()
    #expect(cache.page(command, revision: plugin.revision) == nil)
}

@Test @MainActor func externalDescriptionImagesAndInlineCode() throws {
    let markdown = "**文字** ![](/api/v1/media/one) ![插图](https://assets.invalid/two?v=2) " +
        "`![代码](/api/v1/media/code)`"
    let row: PluginObject = ["description": " ", "metadata": ["data": ["description": markdown]]]
    let raw = try JSONSerialization.data(withJSONObject: ["success": true, "data": ["items": [row]]] as PluginObject)
    var registered = [String]()
    let filtered = try VaultService.filtered(raw, path: "/api/v1/resources") { value in
        registered.append(value)
        return VaultImage(value, server: "https://vault.invalid", mediaServer: "https://assets.invalid")?.key
    }
    let payload = try #require(filtered["data"] as? PluginObject)
    let item = try #require((payload["items"] as? [PluginObject])?.first)
    #expect(item["description"] as? String == markdown)
    #expect(item["descriptionImage"] as? String == "/api/v1/media/one")
    #expect(registered == ["/api/v1/media/one", "https://assets.invalid/two?v=2"])
    let parsed = try AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    let pieces = MarkdownView.splitImages(parsed)
    #expect(pieces.compactMap { $0.runs.first?.imageURL?.absoluteString } == registered)
}

private let galleryRelease = packages.appending(path: "NexusVault-0.10.0-arm64.recallplugin")

@Test(.enabled(if: FileManager.default.fileExists(atPath: galleryRelease.path)))
@MainActor func externalGalleryAndCustomServer() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = folder.appending(path: "test.sqlite")
    let host = LocalPluginHost(database: database) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VaultFixture.self]
        return URLSession(configuration: config)
    }
    var settings = try await host.install(host.inspect(galleryRelease), replacing: nil)
    #expect(settings.server.isEmpty && settings.mediaServer.isEmpty)
    let model = Workbench(try Workspace([], externalPlugins: host))
    await model.refreshPlugins()
    model.openPlugin(settings)
    let destination = model.pluginPage?.id
    let form = try await host.invoke(settings, action: PluginAction("home"), input: [:], bookmark: nil)
    let login = try #require(form.submit)
    let input = ["email": "sample@example.org", "password": "sample"]
    await #expect(throws: WorkspaceError.self) {
        try await host.invoke(settings, action: login, input: input, bookmark: nil)
    }
    settings.server = "https://vault.invalid:8443/"
    settings.mediaServer = "https://assets.invalid:9443/"
    let plugin = try await host.update(settings)
    model.replacePlugin(settings.id, with: plugin)
    #expect(model.pluginPage?.id != destination)
    #expect(model.pluginPage?.plugin.server == "https://vault.invalid:8443")
    #expect(try await LocalPluginHost(database: database).installed().first?.mediaServer == "https://assets.invalid:9443")
    func invoke(_ action: PluginAction) async throws -> PluginPage {
        try await host.invoke(plugin, action: action, input: [:], bookmark: nil)
    }
    _ = try await host.invoke(plugin, action: login, input: input, bookmark: nil)
    let home = try await invoke(PluginAction("overview"))
    #expect(plugin.webURL(home.webPath)?.absoluteString == plugin.server + "/dashboard")
    #expect(plugin.webURL("//other.invalid/") == nil)
    #expect(plugin.webURL("https://other.invalid/") == nil)
    let vault = try await invoke(#require(home.folders.first))
    let base = "/dashboard/vault/33333333-3333-4333-8333-333333333333"
    #expect(vault.webPath == base)
    let space = try await invoke(#require(vault.filters.last))
    #expect(space.webPath == base + "#space-44444444-4444-4444-8444-444444444444")
    let item = try #require(space.actions.first)
    let photos = PluginPhoto.photos(item.preview)
    try #require(photos.count == 2)
    #expect(photos[0].thumbnail == "/api/v1/media/uploads/thumb.png")
    #expect(photos[1].full.hasPrefix("image-"))
    #expect(try await host.thumbnail(plugin, path: photos[1].thumbnail) != nil)
    #expect(try await host.thumbnail(plugin, path: photos[1].full) != nil)
    let detail = try await invoke(item)
    #expect(PluginPhoto.photos(detail.preview) == photos)
    #expect(plugin.webURL(detail.preview["webPath"])?.absoluteString ==
            plugin.server + base + "#resource-11111111-1111-4111-8111-111111111111")
    let cached = try await invoke(PluginAction("cached"))
    #expect(PluginPhoto.photos(try #require(cached.actions.first).preview) == photos)
    #expect(try await invoke(PluginAction("stash")).webPath == "/dashboard/flash-stash")
    #expect(try await invoke(PluginAction("shared")).webPath == "/dashboard/shared")
}

private let collectionRelease = packages.appending(path: "NexusVault-0.8.0-arm64.recallplugin")

@Test(.enabled(if: FileManager.default.fileExists(atPath: collectionRelease.path)))
@MainActor func externalPluginMainContentAndProfile() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = folder.appending(path: "test.sqlite")
    let makeSession: @Sendable () -> URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VaultFixture.self]
        let cookie = HTTPCookie.cookies(withResponseHeaderFields: [
            "Set-Cookie": "better-auth.session_token=fixture; Max-Age=3600; Path=/; Secure; HttpOnly"
        ], for: URL(string: "https://vault.invalid")!)
        config.httpCookieStorage?.setCookies(cookie, for: URL(string: "https://vault.invalid"), mainDocumentURL: nil)
        return URLSession(configuration: config)
    }
    let host = LocalPluginHost(database: database, makeSession: makeSession)
    let model = Workbench(try Workspace([], externalPlugins: host))
    var info = try await host.install(host.inspect(collectionRelease), replacing: nil)
    info.server = "https://vault.invalid"
    info.grants.insert("search.provide")
    let plugin = try await host.update(info)
    await model.refreshPlugins()
    #expect(model.installedPlugins.map(\.id) == [plugin.id])
    model.searching = true
    model.openPlugin(plugin)
    #expect(model.pluginPage?.plugin.id == plugin.id)
    #expect(model.overlay == nil && !model.searching)
    func invoke(_ action: PluginAction, _ input: Values = [:]) async throws -> PluginPage {
        try await host.invoke(plugin, action: action, input: input, bookmark: nil)
    }
    let home = try await invoke(PluginAction("login"), ["email": "sample@example.org", "password": "sample"])
    let overview = try await invoke(#require(home.actions.first { $0.action == "overview" }))
    #expect(overview.folders.first?.subtitle == "1 项资源")
    #expect(overview.actions.first?.preview["description"] == "合成内容")
    let shared = try await invoke(PluginAction("shared"))
    let folderPage = try await invoke(#require(shared.folders.first))
    #expect(folderPage.filters.map(\.title) == ["全部空间", "语言"])
    let space = try await invoke(#require(folderPage.filters.last))
    let item = try #require(space.actions.first)
    #expect(item.preview["location"] == "开发资料 / 语言")
    let detail = try await invoke(item)
    #expect(detail.preview["summary"] == "摘要内容")
    #expect(detail.preview["files"] == "示例.swift")
    #expect(detail.preview["comment"] == "批注")
    let star = try await invoke(#require(detail.actions.first { $0.action == "star" }))
    #expect(star.preview["starred"] == "true")
    let form = try await invoke(#require(star.actions.first { $0.action == "annotation" }))
    #expect(form.fields.map(\.value) == ["1", "4", "批注"])
    _ = try await invoke(#require(form.submit), ["rating": "5", "checked": "1", "comment": "已查看"])
    let hit = try #require(try await host.search("中文").first)
    model.openPlugin(hit.plugin, action: hit.item)
    #expect(model.pluginPage?.action == hit.item)
    let profile = database.appendingPathExtension("plugins." + plugin.id + ".profile")
    #expect(try PluginProfile.read(profile)?.account == "sample")
    let restarted = LocalPluginHost(database: database) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [VaultFixture.self]
        return URLSession(configuration: config)
    }
    #expect(try await restarted.search("中文").isEmpty)
    let restored = try await restarted.invoke(plugin, action: PluginAction("home"), input: [:], bookmark: nil)
    #expect(restored.submit == nil)
    #expect(try await restarted.search("中文").count == 1)
    _ = try await restarted.invoke(plugin, action: PluginAction("logout"), input: [:], bookmark: nil)
    #expect(!FileManager.default.fileExists(atPath: profile.path))
    var off = plugin
    off.enabled = false
    let disabled = try await restarted.update(off)
    await model.refreshPlugins()
    #expect(model.pluginPage == nil && model.installedPlugins.isEmpty)
    try await restarted.remove(disabled)
}
#endif
