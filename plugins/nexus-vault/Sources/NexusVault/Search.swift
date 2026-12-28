import Foundation

extension Plugin {
    var canAccessService: Bool {
        api.grants.isSuperset(of: ["storage.private", "network.request", "secrets.private"])
    }

    func cached(_ values: Object) throws -> Object {
        let snapshot = try cache()
        let paging = try pagingValues(values, snapshot)
        var actions = [Object]()
        if !snapshot.rows.isEmpty {
            var clear = action("clear-cache", "清除缓存", ["revision": snapshot.revision])
            clear["confirm"] = "清除当前账户的 \(snapshot.rows.count) 条本地缓存？远端资源会保留。"
            actions.append(clear)
        }
        let bytes = try JSONSerialization.data(withJSONObject: snapshot.rows.map(\.stored)).count
        let title = "最近缓存 · \(snapshot.rows.count) 条 · \(bytes) 字节"
        return try page(title, snapshot.rows.map(\.item), "cached", paging, actions: actions)
    }

    // Only an explicit page action can submit a query to the service.
    func search(_ id: String, _ values: Object) throws -> Object {
        let online = id == "online-search"
        let title = online ? "在线搜索 Nexus Vault" : "搜索缓存"
        guard values["query"] != nil else {
            return form(title, fields: [field("query", "关键词")],
                        submit: action(id, online ? "在线搜索" : "搜索"))
        }
        let query = values.string("query").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.utf8.count <= 512 else { throw Failure.invalid }
        let snapshot = try cache()
        if online {
            let result = try api.call("/api/v1/search", query: ["q": query])
            guard let hits = result["resources"] as? [Object], hits.count <= 24 else {
                throw Failure.malformed
            }
            var seen = Set<String>()
            let resources = try hits.map { try Resource($0) }.filter { seen.insert($0.id).inserted }
            try snapshot.merge(resources)
            return list("在线搜索结果", collections ? resources.map(\.onlineItem) : resources.map(\.item))
        }
        var paging = try pagingValues(values, snapshot)
        paging["query"] = query
        let matches = try snapshot.search(query)
        return try page("缓存搜索结果", matches.map(\.item), id, paging)
    }

    private func pagingValues(_ values: Object, _ snapshot: Cache) throws -> Object {
        let offset = values["offset"] as? Int ?? 0
        if offset != 0, values["revision"] as? Int != snapshot.revision {
            throw Failure("conflict", "缓存已更新，请从第一页重新查看。")
        }
        return ["revision": snapshot.revision, "offset": offset]
    }
}
