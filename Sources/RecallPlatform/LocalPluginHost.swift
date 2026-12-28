import Foundation
import Darwin
import RecallContracts

public actor LocalPluginHost: PluginHosting {
    private struct Entry: Codable {
        let archive: Data
        var revision = UUID()
        var enabled = true
        var server = ""
        var mediaServer: String?
        var grants = Set<String>()

        func info(_ manifest: PluginManifest) throws -> InstalledPlugin {
            guard manifest.hostPlugin == nil || (server.isEmpty && (mediaServer ?? "").isEmpty),
                  grants.isSubset(of: manifest.optionalPermissions), try Self.origin(server) == server,
                  try Self.origin(mediaServer ?? "") == (mediaServer ?? "") else {
                throw WorkspaceError.invalid(L10n.text("请检查插件权限和服务地址。"))
            }
            return InstalledPlugin(manifest: manifest, revision: revision, enabled: enabled,
                                   server: server, grants: grants, mediaServer: mediaServer ?? "")
        }

        static func origin(_ value: String) throws -> String {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { return "" }
            guard !trimmed.contains("\\"), let parts = URLComponents(string: trimmed),
                  parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
                  parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
                  ["", "/"].contains(parts.path), let url = parts.url, url.host != nil,
                  (1...65535).contains(parts.port ?? 443) else {
                throw WorkspaceError.invalid(L10n.text("请输入 HTTPS 服务地址，仅含域名和可选端口。"))
            }
            return url.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
    }

    private let file: URL
    private let makeSession: @Sendable () -> URLSession
    private var verified = [String: PluginArchive]()
    private var runtimes = [String: PluginRuntime]()
    private var active = [String: Task<PluginPage, Error>]()
    private var revisions = [String: UUID]()

    public init(database: URL) {
        file = database.appendingPathExtension("plugins")
        makeSession = { PluginHTTP.session() }
    }

    init(database: URL, makeSession: @escaping @Sendable () -> URLSession) {
        file = database.appendingPathExtension("plugins")
        self.makeSession = makeSession
    }

    public func inspect(_ url: URL) throws -> PluginPackage {
        try PluginArchive.read(url)
    }

    private func read() throws -> [String: Entry] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try PropertyListDecoder().decode([String: Entry].self, from: Data(contentsOf: file))
    }

    private func resolve(_ id: String, entry: Entry) throws -> InstalledPlugin {
        if verified[id]?.package.archive != entry.archive {
            let archive = try PluginArchive(entry.archive)
            guard archive.package.manifest.id == id else { throw WorkspaceError.unavailable }
            verified[id] = archive
        }
        guard let manifest = verified[id]?.package.manifest else { throw WorkspaceError.unavailable }
        let info = try entry.info(manifest)
        if revisions[id] != entry.revision {
            active[id]?.cancel()
            runtimes[id] = nil
            revisions[id] = entry.revision
        }
        return info
    }

    public func installed() throws -> [InstalledPlugin] {
        try read().map { try resolve($0.key, entry: $0.value) }.sorted { $0.id < $1.id }
    }

    private func profileFile(_ id: String) -> URL {
        file.appendingPathExtension(id).appendingPathExtension("profile")
    }

    private func locked(_ operation: () throws -> Void) throws {
        let lock = open(file.appendingPathExtension("lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw WorkspaceError.unavailable }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { throw WorkspaceError.unavailable }
        try operation()
    }

    private func saveProfile(_ runtime: PluginRuntime, plugin: InstalledPlugin) async throws {
        guard let update = try await runtime.pendingProfile(server: plugin.server) else { return }
        let url = profileFile(plugin.id)
        try locked {
            guard try read()[plugin.id]?.revision == plugin.revision,
                  try PluginProfile.read(url)?.generation == update.previous else { throw WorkspaceError.conflict }
            if let profile = update.profile { try profile.write(url) }
            else if update.previous != nil { try FileManager.default.removeItem(at: url) }
        }
        await runtime.persisted(update.profile?.generation)
    }

    /// Serialize read-modify-write across workspace instances and reject stale settings sheets.
    private func change(_ id: String, expected: UUID?, to new: Entry?, keepProfile: Bool = false) throws {
        try locked {
            var all = try read()
            guard all[id]?.revision == expected else { throw WorkspaceError.conflict }
            all[id] = new
            let data = try PropertyListEncoder().encode(all)
            try Task.checkCancellation()
            let profile = profileFile(id)
            if !keepProfile && FileManager.default.fileExists(atPath: profile.path) {
                try FileManager.default.removeItem(at: profile)
            }
            try data.write(to: file, options: .atomic)
        }
        active[id]?.cancel()
        runtimes[id] = nil
        revisions[id] = new?.revision
        if new == nil { verified[id] = nil }
    }

    public func install(_ package: PluginPackage, replacing revision: UUID?) async throws -> InstalledPlugin {
        let archive = try PluginArchive(package.archive)
        let manifest = archive.package.manifest
        let id = manifest.id
        var entry = Entry(archive: package.archive)
        if let previous = try read()[id] {
            guard previous.revision == revision else { throw WorkspaceError.conflict }
            let current = try resolve(id, entry: previous)
            guard current.manifest.version.compare(manifest.version, options: .numeric) == .orderedAscending else {
                throw WorkspaceError.invalid(L10n.text("已安装相同或更高版本。"))
            }
            entry.server = previous.server
            entry.mediaServer = previous.mediaServer
            entry.enabled = previous.enabled
        } else if revision != nil { throw WorkspaceError.conflict }
        let info = try entry.info(manifest)
        // Fail before committing an update if this machine cannot launch the isolated entry.
        if let binary = archive.executable {
            guard let home = manifest.pages.first else { throw WorkspaceError.unavailable }
            let probe = PluginRuntime(makeSession: makeSession)
            _ = try await probe.run(binary: binary, plugin: info, action: PluginAction(home.id),
                                    input: [:], bookmark: nil, lookup: false)
        }
        try change(id, expected: revision, to: entry)
        verified[id] = archive
        return info
    }

    public func update(_ plugin: InstalledPlugin) throws -> InstalledPlugin {
        guard var entry = try read()[plugin.id] else { throw WorkspaceError.conflict }
        let current = try resolve(plugin.id, entry: entry)
        entry.revision = UUID()
        entry.enabled = plugin.enabled
        entry.server = try Entry.origin(plugin.server)
        entry.mediaServer = try Entry.origin(plugin.mediaServer)
        entry.grants = plugin.grants
        let result = try entry.info(current.manifest)
        let keepSession = current.server == entry.server && current.mediaServer == entry.mediaServer
            && entry.enabled && active[plugin.id] == nil
        let runtime = runtimes[plugin.id]
        try change(plugin.id, expected: plugin.revision, to: entry,
                   keepProfile: current.server == entry.server && entry.enabled)
        if keepSession { runtimes[plugin.id] = runtime }
        return result
    }

    public func remove(_ plugin: InstalledPlugin) throws {
        try change(plugin.id, expected: plugin.revision, to: nil)
    }

    public func invoke(_ plugin: InstalledPlugin, action: PluginAction, input: Values,
                       bookmark: PluginBookmark?) async throws -> PluginPage {
        guard let entry = try read()[plugin.id], entry.revision == plugin.revision else {
            throw WorkspaceError.conflict
        }
        let current = try resolve(plugin.id, entry: entry)
        if action.action == "login", current.server.isEmpty {
            throw WorkspaceError.invalid(L10n.text("请先填写 HTTPS 服务地址。"))
        }
        return try await perform(current, action: action, input: input, bookmark: bookmark)
    }

    public func thumbnail(_ plugin: InstalledPlugin, path: String) async throws -> Data? {
        guard let entry = try read()[plugin.id], entry.revision == plugin.revision,
              entry.enabled, let runtime = runtimes[plugin.id] else { return nil }
        let data = try await runtime.thumbnail(path, server: entry.server, mediaServer: entry.mediaServer ?? "")
        guard try read()[plugin.id]?.revision == plugin.revision, runtime === runtimes[plugin.id] else { return nil }
        return data
    }

    public func search(_ query: String) async throws -> [PluginMatch] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 512 else { return [] }
        var matches = [PluginMatch]()
        for plugin in try installed() where plugin.enabled && plugin.grants.contains("search.provide") {
            guard let runtime = runtimes[plugin.id], await runtime.signedIn else { continue }
            let page = try await perform(plugin, action: PluginAction("search"), input: ["query": text],
                                         bookmark: nil, lookup: true)
            matches += page.actions.map { PluginMatch(plugin: plugin, item: $0) }
        }
        return matches
    }

    private func perform(_ plugin: InstalledPlugin, action: PluginAction, input: Values,
                         bookmark: PluginBookmark?, lookup: Bool = false) async throws -> PluginPage {
        try Task.checkCancellation()
        let id = plugin.id
        if let previous = active[id], previous.isCancelled {
            _ = await previous.result
            if active[id] == previous { active[id] = nil }
            try Task.checkCancellation()
        }
        guard plugin.enabled, revisions[id] == plugin.revision, let binary = verified[id]?.executable else {
            throw WorkspaceError.unavailable
        }
        guard active[id] == nil else { throw WorkspaceError.invalid(L10n.text("插件正在处理请求，请稍后重试。")) }
        let runtime = runtimes[id] ?? PluginRuntime(makeSession: makeSession)
        runtimes[id] = runtime
        let task = Task {
            do {
                let profile = try PluginProfile.read(profileFile(id))
                try await runtime.restore(profile, server: plugin.server)
            } catch {
                if runtimes[id] === runtime { runtimes[id] = nil }
                throw error
            }
            let outcome: Result<PluginPage, Error>
            do {
                outcome = .success(try await runtime.run(binary: binary, plugin: plugin, action: action,
                                                         input: input, bookmark: bookmark, lookup: lookup))
            } catch { outcome = .failure(error) }
            do { try await saveProfile(runtime, plugin: plugin) }
            catch {
                if runtimes[id] === runtime { runtimes[id] = nil }
                throw error
            }
            return try outcome.get()
        }
        active[id] = task
        defer { if active[id] == task { active[id] = nil } }
        return try await withTaskCancellationHandler {
            let page = try await task.value
            try Task.checkCancellation()
            guard !task.isCancelled, try read()[id]?.revision == plugin.revision else {
                throw WorkspaceError.conflict
            }
            return page
        } onCancel: { task.cancel() }
    }
}
