import Foundation

func vaultPath(_ vault: String, space: String = "") -> String {
    guard let id = UUID(uuidString: vault) else { return "/dashboard" }
    let base = "/dashboard/vault/" + id.uuidString.lowercased()
    guard let section = UUID(uuidString: space) else { return base }
    return base + "#space-" + section.uuidString.lowercased()
}

extension Resource {
    var webPath: String {
        if stash { return "/dashboard/flash-stash#resource-" + id }
        if vaultID.isEmpty { return "/dashboard" }
        return vaultPath(vaultID) + "#resource-" + id
    }

    static func artwork(_ media: [[String: String]], thumbnail: String) -> [String: String] {
        var result = ["image": media.first?["image"] ?? thumbnail]
        result["ratio"] = media.first?["ratio"]
        for (index, item) in media.enumerated() {
            result["image.\(index)"] = item["image"]
            result["full.\(index)"] = item["full"]
        }
        return result
    }

    var preview: [String: String] {
        let host = webURL(address)?.host ?? ""
        let category: String
        switch type {
        case "magnet": category = "磁力链接"
        case "github", "github_repository", "github_release": category = "代码仓库"
        case "youtube", "video", "bilibili", "social_video": category = "视频"
        case "local_media": category = "媒体"
        case "mega", "gofile", "onedrive", "dropbox", "google_drive", "pikpak": category = "网盘"
        case "douyin": category = "抖音"
        case "wechat_mp": category = "微信公众号"
        case "twitter": category = "X"
        case "telegram": category = "Telegram"
        case "reddit": category = "Reddit"
        default:
            if address.hasPrefix("magnet:") { category = "磁力链接" }
            else if let url = webURL(address), isDriveShare(url) { category = "网盘" }
            else if host == "github.com" { category = "代码仓库" }
            else { category = ["", "link", "http", "other"].contains(type) ? "网页" : type }
        }
        var result = ["category": category, "description": summary, "location": location,
                "source": host, "date": created, "webPath": webPath, "status": status, "starred": String(starred),
                "later": String(later), "id": id]
        result.merge(Self.artwork(gallery, thumbnail: image)) { _, new in new }
        return result
    }
}

extension Plugin {
    func overview(_ id: String) throws -> Object {
        let shared = id == "shared"
        let data = try api.call(shared ? "/api/v1/vaults/shared" : "/api/v1/vaults")
        guard let vaults = data["items"] as? [Object], vaults.count <= 50 else { throw Failure.malformed }
        let folders = try vaults.map { row -> Object in
            let title = row.string("title")
            let key = try row.identifier("id")
            var folder = action("spaces", title, ["vaultId": key, "vaultTitle": title])
            if let count = row["resourceCount"] as? Int { folder["subtitle"] = "\(count) 项资源" }
            folder["preview"] = [
                "id": key, "webPath": vaultPath(key), "image": row.string("cardBackgroundImage"), "avatar": row.string("avatar"),
                "symbol": row.string("cover"), "description": String(row.string("description").prefix(240)),
                "owner": row.string("ownerName"), "role": row.string("role")
            ]
            return folder
        }
        let first = action("recent", "最近添加", ["scope": shared ? "shared" : "owned"])
        return view("list", shared ? "与我共享" : "最近添加", [
            "folders": folders, "actions": [first], "webPath": shared ? "/dashboard/shared" : "/dashboard"
        ])
    }

    func recent(_ id: String, _ values: Object) throws -> Object {
        let page = try resourcePage(id, values)
        guard page.resources.count <= 24, page.cursor.isEmpty ||
                (!page.resources.isEmpty && page.cursor != values.string("cursor")) else { throw Failure.malformed }

        // Preserve server ordering, including its tie-breaker for equal creation times.
        var seen = Set<String>()
        let rows = page.resources.filter { seen.insert($0.id).inserted }
        var covers = [String: String]()
        for resource in rows where !resource.vaultID.isEmpty && covers[resource.vaultID] == nil {
            let cover = resource.image.isEmpty ? resource.descriptionImage : resource.image
            guard !cover.isEmpty else { continue }
            covers[resource.vaultID] = cover
            covers["alternate." + resource.vaultID] = resource.gallery.first?["full"]
                ?? resource.gallery.dropFirst().first?["image"]
        }
        if !rows.isEmpty { try cache().merge(rows) }
        var body: Object = ["items": rows.map(\.onlineItem), "preview": covers]
        if !page.cursor.isEmpty {
            body["actions"] = [action("load-more", "加载更多", [
                "scope": values.string("scope"), "cursor": page.cursor
            ])]
        }
        return view("list", "最近添加", body)
    }

    func spacePage(_ vault: String, title: String, spaces: [Object], values: Object) throws -> Object {
        let offset = values["offset"] as? Int ?? 0
        guard offset >= 0, offset <= spaces.count else { throw Failure.changed }
        let scope: Object = ["vaultId": vault, "vaultTitle": title]
        var filters = [action("resources", "全部空间", scope)]
        for space in spaces.dropFirst(offset).prefix(50) {
            filters.append(action("resources", space.string("name"), [
                "spaceId": try space.identifier("id"), "parentVault": vault, "vaultTitle": title, "spaceName": space.string("name")
            ]))
        }
        if offset > 0 {
            filters.append(action("spaces", "上一组空间", ["vaultId": vault, "offset": max(0, offset - 50)]))
        }
        if offset + 50 < spaces.count {
            filters.append(action("spaces", "下一组空间", ["vaultId": vault, "offset": offset + 50]))
        }
        var result = try browse("resources", scope)
        guard var page = result["view"] as? Object else { throw Failure.frame }
        page["filters"] = filters
        page["title"] = title
        result["view"] = page
        return result
    }
}
