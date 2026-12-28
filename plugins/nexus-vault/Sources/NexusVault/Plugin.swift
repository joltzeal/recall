import Foundation

struct Plugin {
    let api: Service
    let signedIn: Bool
    let collections: Bool
    var wire: Wire { api.wire }

    init(wire: Wire, params: Object) throws {
        guard let version = params["protocol"] as? Object, version["major"] as? Int == 2,
              let minor = version["minor"] as? Int, minor >= 0 else {
            throw Failure("incompatible_version", "需要 Recall 外部插件协议 2。")
        }
        api = Service(wire: wire, grants: Set(params["granted"] as? [String] ?? []))
        collections = params["collections"] as? Bool == true
        signedIn = params["signedIn"] as? Bool == true
    }

    var actions: [String] {
        guard api.grants.contains("extension.page") else { return [] }
        var ids = ["home"]
        if api.grants.isSuperset(of: ["network.request", "secrets.private"]) {
            ids += ["login", "session", "logout"]
        }
        guard api.grants.contains("storage.private") else { return ids }
        ids += ["detail", "copy", "search", "cached", "clear-cache"]
        if api.grants.contains("url.open") { ids.append("open") }
        if api.grants.contains("note.propose") { ids.append("draft-note") }
        if api.grants.contains("bookmark.propose") { ids.append("draft-bookmark") }
        if canAccessService {
            if collections { ids += ["overview", "shared", "recent", "load-more"] }
            ids += ["stash", "vaults", "spaces", "resources", "stars", "read-later", "capture",
                    "save", "star", "later", "targets", "move", "online-search", "sync",
                    "metadata", "annotation", "save-annotation", "batch-select", "batch-targets", "batch-move"]
            if api.grants.contains("record.read") { ids += ["send-bookmark", "save-bookmark"] }
        }
        return ids
    }

    var capabilities: Object {
        ["plugin": "dev.ameno.nexus-vault", "protocol": ["major": 2, "minor": 0],
         "actions": actions, "search": api.grants.isSuperset(of: ["search.provide", "storage.private"])]
    }

    func handle(_ method: String, _ params: Object) throws -> Object {
        if method == "search" {
            guard api.grants.isSuperset(of: ["search.provide", "storage.private"]) else { throw Failure.denied }
            let query = params.string("query").trimmingCharacters(in: .whitespacesAndNewlines)
            guard signedIn, !query.isEmpty else { return ["items": []] }
            let limit = min(50, max(0, params["limit"] as? Int ?? 10))
            let matches = try cache().search(query).prefix(limit)
            return ["source": "Nexus Vault", "items": matches.map(\.item)]
        }

        let id = params.string("action")
        let values = params["values"] as? Object ?? [:]
        guard actions.contains(id) else { throw Failure.denied }
        if params["project"] != nil || (params["record"] != nil && !["send-bookmark", "save-bookmark"].contains(id)) {
            throw Failure.invalid
        }
        if id == "login" {
            let email = values.string("email").trimmingCharacters(in: .whitespacesAndNewlines)
            let handle = values.string("password")
            guard !email.isEmpty, handle.hasPrefix("secret-"), handle.count > 7 else { throw Failure.invalid }
            _ = try api.call("/api/auth/sign-in/email", method: "POST", body: ["email": email],
                             secretFields: ["password": handle])
            _ = try api.call("/api/auth/get-session")
            return home()
        }
        if id == "logout" {
            return view("text", "Nexus Vault", ["text": try api.logout()])
        }
        if id == "session" {
            _ = try api.call("/api/auth/get-session")
            return home()
        }
        guard signedIn else {
            if id != "home" { throw Failure.expired }
            return form("登录 Nexus Vault", fields: [field("email", "邮箱"), field("password", "密码", "secret")],
                        submit: action("login", "登录"))
        }
        switch id {
        case "home": return home()
        case "overview", "shared": return try overview(id)
        case "recent", "load-more": return try recent(id, values)
        case "search", "online-search": return try search(id, values)
        case "cached": return try cached(values)
        case "clear-cache":
            let snapshot = try cache()
            guard values["revision"] as? Int == snapshot.revision else {
                throw Failure("conflict", "缓存已更新，请重新查看后确认。")
            }
            try snapshot.clear()
            return view("text", "最近缓存", ["text": "已清除当前账户的资源缓存。"])
        case "capture": return try captureForm(values)
        case "send-bookmark":
            let bookmark = try SelectedBookmark(params)
            return try captureForm(bookmark.fields, revision: bookmark.revision)
        case "save", "save-bookmark":
            let source: Object?
            if id == "save-bookmark" {
                source = try SelectedBookmark(params).confirmedSource(values)
            } else {
                guard values["expectedRevision"] == nil else { throw Failure.invalid }
                source = nil
            }
            let snapshot = try cache()
            let resource = try api.capture(values, source: source)
            return try committed(resource, snapshot, message: "已保存到闪存")
        case "draft-note", "draft-bookmark":
            return try draft(id, values, selection: params.string("selection"))
        case "vaults", "spaces", "targets", "batch-targets": return try directories(id, values)
        case "batch-select": return try batchForm(values)
        case "batch-move": return try batchMove(values)
        case "stash", "stars", "read-later", "resources": return try browse(id, values)
        case "sync": return try syncResources(values)
        default: return try resourceAction(id, values)
        }
    }

    private func home() -> Object {
        var entries = [
            action("stash", "闪存"), action("capture", "保存到闪存"), action("vaults", "资源库"),
            action("stars", "星标"), action("read-later", "稍后查看"), action("search", "搜索缓存")
        ]
        entries.append(action("online-search", "在线搜索 Nexus Vault"))
        entries += [
            action("cached", "最近缓存"), action("session", "检查会话"), action("logout", "退出登录")
        ]
        let allowed = Set(actions)
        if collections && canAccessService {
            entries.append(action("shared", "与我共享"))
            entries.insert(action("overview", "全部资源"), at: 0)
        }
        return list("Nexus Vault", entries.filter { allowed.contains($0.string("action")) })
    }

    func cache() throws -> Cache {
        guard api.grants.contains("storage.private") else { throw Failure.denied }
        return try Cache(wire)
    }

    private func resourceAction(_ id: String, _ values: Object) throws -> Object {
        let snapshot = try cache()
        var resource = try snapshot.find(values.identifier("id"))
        let path = "/api/v1/resources/" + resource.id
        switch id {
        case "detail":
            var result = resource.detail(actions: actions, revision: snapshot.revision)
            guard collections, values["includeMetadata"] as? Bool == true, canAccessService else { return result }
            do {
                let row = try api.call(path)
                guard row.string("id").lowercased() == resource.id else { throw Failure.malformed }
                try enrich(&result, with: row, resource: resource)
            } catch let failure as Failure where [.missing, .unavailable, .malformed, .denied].contains(failure) {
                // Keep the cached record accessible when enrichment is unavailable.
                return result
            }
            return result
        case "metadata", "annotation", "save-annotation":
            return try remoteDetail(id, values, resource: resource)
        case "copy", "open":
            if id == "copy", let magnet = Magnet(resource.address) {
                return view("text", "磁力链接", ["text": magnet.address, "copyable": true])
            }
            guard webURL(resource.address) != nil else { throw Failure.invalid }
            if id == "copy" { return view("text", "链接", ["text": resource.address, "copyable": true]) }
            _ = try wire.request("host.openURL", ["url": resource.address])
            return resource.detail(actions: actions, revision: snapshot.revision)
        case "star", "later":
            guard let enabled = values["enabled"] as? Bool else { throw Failure.invalid }
            let suffix = id == "star" ? "/star" : "/read-later"
            _ = try api.call(path + suffix, method: enabled ? "POST" : "DELETE")
            if id == "star" { resource.starred = enabled } else { resource.later = enabled }
        case "move":
            guard resource.stash else { throw Failure.missing }
            let target = try ["targetVaultId": values.identifier("vaultId"), "targetSpaceId": values.identifier("spaceId")]
            _ = try api.call("/api/v1/resource-stash/resources/\(resource.id)/organize", method: "POST", body: target)
            resource.stash = false
            resource.vaultTitle = values.string("vaultTitle")
            resource.spaceName = values.string("spaceName")
        default: throw Failure.invalid
        }
        return try committed(resource, snapshot, message: "远端已更新")
    }

    // After a confirmed remote write a stale local revision must not trigger a second POST.
    private func committed(_ resource: Resource, _ snapshot: Cache, message: String) throws -> Object {
        do {
            let version = try snapshot.merge([resource])
            return resource.detail(actions: actions, revision: version)
        } catch let error as Failure where error == .cancelled || error == .denied {
            throw error
        } catch {
            return view("text", "Nexus Vault", ["text": message + "，请刷新本地缓存。"])
        }
    }
}
