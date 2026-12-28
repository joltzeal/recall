import Foundation
import RecallContracts

actor PluginRuntime {
    private let makeSession: @Sendable () -> URLSession
    private var session: URLSession?
    private var publicImages: URLSession?
    private var images = [String: VaultImage]()
    private var account: String?
    private var rows = [PluginObject]()
    private var revision = 0
    private var restored = false
    private var accountVerified = false
    private var profileGeneration: UUID?
    private var dirty = false
    var signedIn: Bool { account != nil && accountVerified }

    func restore(_ profile: PluginProfile?, server: String) throws {
        guard !restored else {
            guard profileGeneration == profile?.generation else { throw WorkspaceError.conflict }
            return
        }
        restored = true
        guard let profile else { return }
        profileGeneration = profile.generation
        let candidate = makeSession()
        guard profile.restore(into: candidate, server: server) else {
            candidate.invalidateAndCancel()
            dirty = true
            return
        }
        guard profile.cache.count <= 768 * 1024,
              let entries = try JSONSerialization.jsonObject(with: profile.cache) as? [PluginObject],
              entries.count <= 500, profile.revision >= 0, profile.revision < Int.max - 1 else {
            candidate.invalidateAndCancel()
            throw WorkspaceError.unavailable
        }
        session = candidate
        account = profile.account
        rows = entries
        revision = profile.revision
    }

    func pendingProfile(server: String) throws -> (previous: UUID?, profile: PluginProfile?)? {
        guard dirty else { return nil }
        guard signedIn, let session, let account else { return (profileGeneration, nil) }
        let data = try JSONSerialization.data(withJSONObject: rows)
        return (profileGeneration, PluginProfile(server: server, account: account, session: session,
                                                cache: data, revision: revision))
    }

    func persisted(_ generation: UUID?) {
        profileGeneration = generation
        dirty = false
    }

    init(makeSession: @escaping @Sendable () -> URLSession) {
        self.makeSession = makeSession
    }

    private func registerImage(_ raw: String, plugin: InstalledPlugin) -> String? {
        guard let image = VaultImage(raw, server: plugin.server, mediaServer: plugin.mediaServer) else { return nil }
        if images.count >= 1500, images[image.key] == nil, let expired = images.keys.first {
            images.removeValue(forKey: expired)
        }
        images[image.key] = image
        return image.key
    }

    private func anonymousSession(_ session: URLSession) -> URLSession {
        if let publicImages { return publicImages }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = session.configuration.protocolClasses
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 8
        let result = URLSession(configuration: config, delegate: PluginHTTP(), delegateQueue: nil)
        publicImages = result
        return result
    }

    func thumbnail(_ path: String, server: String, mediaServer: String) async throws -> Data? {
        guard signedIn, let session else { return nil }
        let image: VaultImage
        let candidate = VaultImage(path, server: server, mediaServer: mediaServer)
        if let registered = images[candidate?.key ?? path] {
            image = registered
        } else {
            let cachedPath = rows.contains { row in
                if row["thumbnail"] as? String == path { return true }
                if let description = row["description"] as? String, description.contains("!["),
                   description.contains(path), let parsed = try? AttributedString(markdown: description),
                   parsed.runs.contains(where: { $0.imageURL?.absoluteString == path }) { return true }
                let gallery = row["gallery"] as? [Values] ?? []
                return gallery.contains { $0["image"] == path || $0["full"] == path }
            }
            guard cachedPath, let cached = candidate else { return nil }
            image = cached
        }
        var target = image
        for hop in 0...1 {
            var request = URLRequest(url: target.url)
            request.setValue("image/*", forHTTPHeaderField: "Accept")
            request.httpShouldHandleCookies = target.authenticated
            let client = target.authenticated ? session : anonymousSession(session)
            // Inspect the redirect before creating a fresh anonymous request. Never forward login headers.
            let (stream, response) = try await client.bytes(for: request, delegate: PluginHTTP())
            defer { stream.task.cancel() }
            guard self.session === session, signedIn, let http = response as? HTTPURLResponse else { return nil }
            if http.statusCode == 307, hop == 0, target.authenticated, target.url.path.hasPrefix("/api/v1/media/"),
               let location = http.value(forHTTPHeaderField: "Location"),
               let next = VaultImage(location, server: server, mediaServer: mediaServer), !next.authenticated {
                target = next
                continue
            }
            let limit = 16 * 1024 * 1024
            guard http.statusCode == 200, response.expectedContentLength <= limit,
                  response.mimeType?.hasPrefix("image/") == true || response.mimeType == "application/octet-stream"
            else { return nil }
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in stream {
                guard data.count < limit else { return nil }
                data.append(byte)
            }
            guard self.session === session, signedIn else { return nil }
            return data
        }
        return nil
    }

    deinit {
        session?.invalidateAndCancel()
        publicImages?.invalidateAndCancel()
    }

    private func clear() {
        session?.invalidateAndCancel()
        publicImages?.invalidateAndCancel()
        publicImages = nil
        images.removeAll()
        session = nil
        account = nil
        accountVerified = false
        dirty = true
        rows = []
        revision += 1
    }

    func run(binary: Data, plugin: InstalledPlugin, action: PluginAction, input: Values,
             bookmark: PluginBookmark?, lookup: Bool) async throws -> PluginPage {
        // Verify a restored account on explicit entry, never during global search or installation.
        if action.action == "home", account != nil, !accountVerified {
            do {
                return try await run(binary: binary, plugin: plugin, action: PluginAction("session"),
                                     input: [:], bookmark: nil, lookup: false)
            } catch where account == nil && !Task.isCancelled {
                // An expired session returns to the login form.
            }
        }
        let id = action.action
        let selection = "sel-" + UUID().uuidString
        let secret = "secret-" + UUID().uuidString
        let grants: Set<String> = lookup ? ["storage.private", "search.provide"]
            : Set(plugin.manifest.permissions).union(plugin.grants).subtracting(["search.provide"])
        let channel = try PluginChannel(binary: binary)
        defer { channel.close() }
        let version = ["major": 2, "minor": 0]
        let handshake: PluginObject = ["protocol": version, "granted": grants.sorted(), "signedIn": signedIn, "collections": true]
        try await channel.send(["id": "h-1", "method": "initialize", "params": handshake])
        let hello = try response(await channel.receive(), id: "h-1")
        guard hello["plugin"] as? String == plugin.id, hello["protocol"] as? [String: Int] == version,
              let declared = hello["actions"] as? [String], hello["search"] as? Bool == lookup else {
            throw WorkspaceError.invalid(L10n.text("插件身份或协议不匹配。"))
        }
        let allowed = PluginRenderer.supported.intersection(declared)
        channel.beginAction()
        var args: PluginObject
        if lookup {
            guard declared.isEmpty, signedIn, plugin.grants.contains("search.provide") else {
                throw WorkspaceError.unavailable
            }
            args = ["query": input["query"] ?? "", "limit": 10]
        } else {
            guard allowed.contains(id), var values = try JSONSerialization.jsonObject(with: action.parameters) as? PluginObject
            else { throw WorkspaceError.unavailable }
            for (key, value) in input {
                if ["password", "extractionCode"].contains(key) {
                    values[key] = value.isEmpty ? "" : secret
                } else if id == "save-annotation", key == "checked" {
                    values[key] = value == "1"
                } else { values[key] = value }
            }
            args = ["action": id, "selection": selection, "values": values]
            if ["send-bookmark", "save-bookmark"].contains(id) {
                guard grants.contains("record.read"), let bookmark else { throw WorkspaceError.unavailable }
                try await bookmark.validate()
                args["record"] = ["type": "bookmark", "revision": bookmark.revision,
                                  "title": bookmark.title, "url": bookmark.url] as PluginObject
            }
        }
        if id == "login" {
            clear()
            session = makeSession()
        }
        defer {
            if id == "logout" || (id == "login" && !signedIn) { clear() }
        }
        try await channel.send(["id": "h-2", "method": lookup ? "search" : "invoke", "params": args])
        var link: URL?
        var requested = Set<String>()
        var batch: [URL: (Int, Data)]?
        for index in 1...12 {
            let message = try await channel.receive()
            guard let method = message["method"] as? String else {
                let result = try response(message, id: "h-2")
                return try PluginRenderer.page(result, lookup: lookup, allowed: allowed, selection: selection,
                                               revision: revision, action: id, link: link)
            }
            guard message["id"] as? String == "p-\(index)", let params = message["params"] as? PluginObject,
                  params["invocation"] as? String == "h-2", message["result"] == nil, message["error"] == nil,
                  !lookup || method == "host.storage.get" else { throw WorkspaceError.unavailable }
            let reply: PluginObject
            switch method {
            case "host.storage.get", "host.storage.set":
                guard signedIn, grants.contains("storage.private"), params["key"] as? String == "resources.v1"
                else { throw WorkspaceError.unavailable }
                if method == "host.storage.get" {
                    reply = ["revision": revision, "value": rows]
                } else {
                    guard params["expectedRevision"] as? Int == revision, let fresh = params["value"] as? [PluginObject],
                          fresh.count <= 500, try JSONSerialization.data(withJSONObject: fresh).count <= 768 * 1024
                    else { throw WorkspaceError.conflict }
                    rows = fresh
                    dirty = true
                    revision += 1
                    reply = ["revision": revision]
                }
            case "host.session.clear":
                guard grants.contains("secrets.private") else { throw WorkspaceError.unavailable }
                clear()
                reply = [:]
            case "host.openURL":
                guard id == "open", grants.contains("url.open"), let raw = params["url"] as? String,
                      let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      url.host != nil, url.user == nil, url.password == nil else { throw WorkspaceError.unavailable }
                link = url
                reply = [:]
            case "host.network.request":
                guard grants.isSuperset(of: ["network.request", "secrets.private"]), let session,
                      let path = params["path"] as? String else {
                    throw WorkspaceError.unavailable
                }
                let request = try VaultService.request(params, action: id, origin: plugin.server, input: input,
                                                       secret: secret, selection: selection, bookmark: bookmark,
                                                       parameters: action.parameters)
                let key = (request.httpMethod ?? "") + (request.url?.absoluteString ?? path)
                guard requested.insert(key).inserted else { throw WorkspaceError.unavailable }
                if id == "save-bookmark" { try await bookmark?.validate() }
                try channel.check()
                let status: Int
                let data: Data
                do {
                    if id == "recent", plugin.manifest.version == "0.11.0", let url = request.url {
                        if batch == nil {
                            batch = try await VaultService.recentPages(parameters: action.parameters,
                                                                       origin: plugin.server, session: session)
                        }
                        guard let result = batch?.removeValue(forKey: url) else { throw WorkspaceError.unavailable }
                        (status, data) = result
                    } else {
                        (status, data) = try await VaultService.fetch(request, session: session)
                    }
                } catch where id == "logout" && !Task.isCancelled {
                    // Let the plugin finish local sign-out and report remote status as unknown.
                    status = 503
                    data = Data()
                }
                try channel.check()
                if path == VaultService.sessionPath && status == 200 &&
                    (data.isEmpty || (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) is NSNull) {
                    clear()
                    throw WorkspaceError.invalid(L10n.text("登录已过期，请重新登录。"))
                }
                var network: PluginObject = ["status": status]
                if ["star", "later", "save-annotation"].contains(id), request.httpMethod != "GET",
                   (200...299).contains(status) {
                    network["body"] = ["success": true, "data": PluginObject()] as PluginObject
                } else if !data.isEmpty {
                    let body = try VaultService.filtered(data, path: path) { raw in
                        registerImage(raw, plugin: plugin)
                    }
                    if path == VaultService.sessionPath {
                        guard let user = body["user"] as? Values, let uid = user["id"], !uid.isEmpty,
                              account == nil || account == uid else {
                            clear()
                            throw WorkspaceError.invalid(L10n.text("会话已变化，请重新登录。"))
                        }
                        account = uid
                        accountVerified = true
                        dirty = true
                    }
                    network["body"] = body
                }
                reply = network
            default: throw WorkspaceError.unavailable
            }
            try await channel.send(["id": "p-\(index)", "result": reply])
        }
        throw WorkspaceError.invalid(L10n.text("插件请求次数超限。"))
    }

    private func response(_ message: PluginObject, id: String) throws -> PluginObject {
        guard message["id"] as? String == id, message["method"] == nil,
              (message["result"] == nil) != (message["error"] == nil) else { throw WorkspaceError.unavailable }
        if let error = message["error"] as? PluginObject, let reason = error["message"] as? String {
            throw WorkspaceError.invalid(String(reason.prefix(240)))
        }
        guard let result = message["result"] as? PluginObject else { throw WorkspaceError.unavailable }
        return result
    }
}
