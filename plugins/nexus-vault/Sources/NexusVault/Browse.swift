import Foundation

extension Plugin {
    func directories(_ id: String, _ values: Object) throws -> Object {
        var entries = [Object]()
        let title: String
        switch id {
        case "vaults":
            title = "资源库"
            let response = try api.call("/api/v1/vaults")
            guard let vaults = response["items"] as? [Object] else { throw Failure.malformed }
            for vault in vaults {
                entries.append(action("spaces", vault.string("title"), ["vaultId": try vault.identifier("id")]))
            }
        case "spaces":
            title = "空间"
            let vaultID = try values.identifier("vaultId")
            let response = try api.call("/api/v1/vaults/" + vaultID)
            guard let spaces = response["spaces"] as? [Object] else { throw Failure.malformed }
            let vaultTitle = (response["vault"] as? Object)?.string("title") ?? values.string("vaultTitle")
            if collections {
                return try spacePage(vaultID, title: vaultTitle, spaces: spaces, values: values)
            }
            entries.append(action("resources", "全部资源", ["vaultId": vaultID, "vaultTitle": vaultTitle]))
            for space in spaces {
                entries.append(action("resources", space.string("name"), [
                    "spaceId": try space.identifier("id"), "vaultTitle": vaultTitle, "spaceName": space.string("name")
                ]))
            }
        default:
            title = "移动到"
            let snapshot = try cache()
            let moving: [Resource]
            if id == "batch-targets" {
                moving = try snapshot.selected(values)
            } else {
                let resource = try snapshot.find(values.identifier("id"))
                guard resource.stash else { throw Failure.missing }
                moving = [resource]
            }
            let targets = try api.call("/api/v1/resources/transfer-targets")
            guard let vaults = targets["items"] as? [Object] else { throw Failure.malformed }
            for vault in vaults {
                guard let spaces = vault["spaces"] as? [Object] else { throw Failure.malformed }
                for space in spaces {
                    let label = vault.string("title") + " / " + space.string("name")
                    var target: Object = [
                        "vaultId": try vault.identifier("id"), "spaceId": try space.identifier("id"),
                        "vaultTitle": vault.string("title"), "spaceName": space.string("name")
                    ]
                    let batch = id == "batch-targets"
                    if batch {
                        target["ids"] = moving.map(\.id)
                        target["revision"] = snapshot.revision
                    } else {
                        target["id"] = moving[0].id
                    }
                    var move = action(batch ? "batch-move" : "move", label, target)
                    move["confirm"] = "确认将 \(moving.count) 条资源移动到「\(label)」？"
                    entries.append(move)
                }
            }
        }
        return try page(title, entries, id, values)
    }

    func resourcePage(_ id: String, _ values: Object) throws
        -> (title: String, resources: [Resource], cursor: String) {
        let collection: String
        let title: String
        var query = [String: String]()
        switch id {
        case "stash": (collection, title) = ("resource-stash", "闪存")
        case "stars": (collection, title) = ("resource-stars", "星标")
        case "read-later": (collection, title) = ("resource-read-later", "稍后查看")
        case "resources", "recent", "load-more":
            (collection, title) = ("resources", "资源")
            if id == "resources" {
                let key = values["spaceId"] == nil ? "vaultId" : "spaceId"
                query[key] = try values.identifier(key)
            } else {
                let scope = values.string("scope")
                guard ["owned", "shared"].contains(scope),
                      (id == "load-more") == !values.string("cursor").isEmpty else { throw Failure.invalid }
                query = ["scope": scope, "sort": "createdAt", "order": "desc"]
            }
            query["limit"] = "24"
            let cursor = values.string("cursor")
            guard cursor.utf16.count <= 1000 else { throw Failure.invalid }
            if !cursor.isEmpty { query["cursor"] = cursor }
        default: throw Failure.invalid
        }
        let result = try api.call("/api/v1/" + collection, query: query)
        guard let items = result["items"] as? [Object] else { throw Failure.malformed }
        let resources = try items.map { item in
            var resource = try Resource(item, collection: collection)
            if id == "resources" {
                if resource.vaultTitle.isEmpty { resource.vaultTitle = values.string("vaultTitle") }
                if let vault = (try? values.identifier("vaultId")) ?? (try? values.identifier("parentVault")) {
                    resource.vaultID = vault
                }
                if !values.string("spaceName").isEmpty { resource.spaceName = values.string("spaceName") }
            }
            return resource
        }
        if let next = result["nextCursor"], !(next is String || next is NSNull) { throw Failure.malformed }
        let cursor = result.string("nextCursor")
        guard cursor.utf16.count <= 1000 else { throw Failure.malformed }
        return (title, resources, cursor)
    }

    func browse(_ id: String, _ values: Object) throws -> Object {
        let snapshot = try cache()
        let result = try resourcePage(id, values)
        let resources = result.resources
        let offset = values["offset"] as? Int ?? 0
        guard offset >= 0, offset <= resources.count else { throw Failure.invalid }
        let visible = Array(resources.dropFirst(offset).prefix(50))
        let revision = try snapshot.merge(visible)
        var actions = [Object]()
        if ["stash", "resources"].contains(id), !visible.isEmpty {
            var selection: Object = ["ids": visible.map(\.id)]
            selection["revision"] = revision
            actions.append(action("batch-select", "批量整理", selection))
        }
        var scope = values
        scope.removeValue(forKey: "offset")
        scope.removeValue(forKey: "cursor")
        scope["collection"] = id
        actions.append(action("sync", "同步此列表到搜索缓存", scope))
        var output = try page(result.title, collections ? resources.map(\.onlineItem) : resources.map(\.item),
                              id, values, cursor: result.cursor, actions: actions)
        if collections, var content = output["view"] as? Object {
            let paths = ["stash": "/dashboard/flash-stash", "read-later": "/dashboard/watch-later",
                         "stars": "/dashboard/starred"]
            let vault = values.string("vaultId").isEmpty ? values.string("parentVault") : values.string("vaultId")
            content["webPath"] = paths[id] ?? vaultPath(vault, space: values.string("spaceId"))
            output["view"] = content
        }
        return output
    }

    // Commit once per explicit batch. A partial list cannot establish that a resource was deleted.
    func syncResources(_ values: Object) throws -> Object {
        let id = values.string("collection")
        guard ["stash", "stars", "read-later", "resources"].contains(id) else { throw Failure.invalid }
        if id == "resources" {
            guard (values["vaultId"] == nil) != (values["spaceId"] == nil) else { throw Failure.invalid }
        } else if values["cursor"] != nil {
            throw Failure.invalid
        }
        let snapshot = try cache()
        var scope = values
        var cursors = Set([values.string("cursor")])
        var seen = Set<String>()
        var rows = [Resource]()
        var entries = [Object]()
        for index in 1...3 {
            let result = try resourcePage(id, scope)
            rows += result.resources.filter { seen.insert($0.id).inserted }
            if result.cursor.isEmpty { break }
            guard id == "resources", !result.resources.isEmpty,
                  cursors.insert(result.cursor).inserted else { throw Failure.malformed }
            scope["cursor"] = result.cursor
            if index == 3 {
                entries.append(action("sync", "继续同步下一批", scope))
            }
        }
        try snapshot.merge(rows)
        entries.append(action("cached", "查看缓存"))
        entries.append(action("search", "搜索缓存"))
        return list("本批已同步 \(rows.count) 条资源", entries)
    }

    func page(_ title: String, _ entries: [Object], _ id: String, _ values: Object,
              cursor: String = "", actions: [Object] = []) throws -> Object {
        let offset = values["offset"] as? Int ?? 0
        guard offset >= 0, offset <= entries.count else { throw Failure.invalid }
        var next = values
        var more = [Object]()
        if offset + 50 < entries.count {
            next["offset"] = offset + 50
            more.append(action(id, "下一页", next))
        } else if !cursor.isEmpty, cursor != values.string("cursor") {
            next["cursor"] = cursor
            next["offset"] = 0
            more.append(action(id, "下一页", next))
        }
        return list(title, Array(entries.dropFirst(offset).prefix(50)), more: more + actions)
    }
}
