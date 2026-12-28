import Foundation

func webURL(_ raw: String) -> URL? {
    guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
          ["https", "http"].contains(scheme), url.host?.isEmpty == false,
          url.user == nil, url.password == nil else { return nil }
    return url
}

struct Resource {
    let id: String
    let title: String
    let address: String
    let summary: String
    let status: String
    let type, created, image, descriptionImage: String
    let gallery: [[String: String]]
    var vaultID: String
    var starred: Bool
    var later: Bool
    var stash: Bool
    var vaultTitle: String
    var spaceName: String

    init(_ item: Object, collection: String = "") throws {
        let row = item["resource"] as? Object ?? item
        let key = collection == "resource-stars" ? "sourceResourceId" : "id"
        guard let uuid = UUID(uuidString: row.string(key)) else { throw Failure.malformed }
        id = uuid.uuidString.lowercased()
        address = displayAddress(row.string("url"))
        let name = row.string("title").trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = address.hasPrefix("magnet:?") ? "磁力链接" : (webURL(address)?.host ?? "未命名资源")
        title = name.isEmpty ? fallback : (name == row.string("url") ? address : name)
        summary = row.string("description")
        status = row.string("metadataStatus")
        type = row.string("type")
        created = row.string("createdAt")
        image = row.string("thumbnail")
        descriptionImage = row.string("descriptionImage")
        gallery = row["gallery"] as? [[String: String]] ?? []
        vaultID = [row, item].compactMap { entry in
            (try? entry.identifier("sourceVaultId")) ?? (try? entry.identifier("vaultId"))
        }.first ?? ""
        starred = collection == "resource-stars" || row["isStarred"] as? Bool == true
        later = collection == "resource-read-later" || row["isReadLater"] as? Bool == true
        stash = collection == "resource-stash" || row["stash"] as? Bool == true
            || row.string("sourceVaultId") == "flash-stash" || item.string("vaultId") == "flash-stash"
        switch collection {
        case "resource-stars":
            vaultTitle = item.string("sourceVaultTitle")
            spaceName = item.string("sourceSpaceName")
        case "resource-read-later":
            vaultTitle = item.string("vaultName")
            spaceName = item.string("spaceName")
        default:
            vaultTitle = item.string("vaultTitle")
            spaceName = item.string("spaceName")
        }
        if stash {
            vaultTitle = ""
            spaceName = ""
        }
    }

    var location: String {
        if stash { return "闪存" }
        return [vaultTitle, spaceName].filter { !$0.isEmpty }.joined(separator: " / ")
    }

    var stored: Object {
        ["id": id, "title": title, "url": address, "description": summary,
         "metadataStatus": status, "type": type, "createdAt": created, "thumbnail": image,
         "descriptionImage": descriptionImage, "gallery": gallery, "vaultId": vaultID, "isStarred": starred, "isReadLater": later, "stash": stash,
         "vaultTitle": vaultTitle, "spaceName": spaceName]
    }

    var subtitle: String {
        var labels = ["Nexus Vault"]
        if !location.isEmpty { labels.append(String(location.prefix(100))) }
        if let host = webURL(address)?.host { labels.append(host) }
        if starred { labels.append("星标") }
        if later { labels.append("稍后查看") }
        return labels.joined(separator: " · ")
    }

    func match(_ terms: [String]) -> Int? {
        let fields = [title, location, address.removingPercentEncoding ?? address, address, summary]
        var score = 0
        for term in terms {
            guard let index = fields.firstIndex(where: {
                $0.range(of: term, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) != nil
            }) else { return nil }
            score += index
        }
        return score
    }
}

// The host binds storage and its revision to one plugin, origin and signed-in account.
struct Cache {
    private let wire: Wire
    let revision: Int
    let rows: [Resource]

    init(_ wire: Wire) throws {
        self.wire = wire
        let reply = try wire.request("host.storage.get", ["key": "resources.v1"])
        guard let revision = reply["revision"] as? Int, revision >= 0,
              let items = reply["value"] as? [Object] else { throw Failure.frame }
        self.revision = revision
        var seen = Set<String>()
        rows = try items.map { try Resource($0) }.filter { seen.insert($0.id).inserted }
    }

    func find(_ id: String) throws -> Resource {
        guard let resource = rows.first(where: { $0.id == id }) else { throw Failure.missing }
        return resource
    }

    func search(_ raw: String) throws -> [Resource] {
        guard raw.utf8.count <= 512 else { throw Failure.invalid }
        let terms = raw.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }
        let ranked = rows.enumerated().compactMap { offset, row -> (Int, Int, Resource)? in
            guard let rank = row.match(terms) else { return nil }
            return (rank, offset, row)
        }
        return ranked.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2)
    }

    // Partial lists, including the 200-item stash, are never deletion signals.
    @discardableResult
    func merge(_ fresh: [Resource]) throws -> Int? {
        guard !fresh.isEmpty else { return revision }
        var seen = Set<String>()
        var value = [Object]()
        var bytes = 0
        for resource in fresh + rows where !seen.contains(resource.id) {
            let entry = resource.stored
            bytes += try JSONSerialization.data(withJSONObject: entry).count + 1
            if bytes > 768 * 1024 || value.count >= 500 { break }
            seen.insert(resource.id)
            value.append(entry)
        }
        guard fresh.allSatisfy({ seen.contains($0.id) }) else {
            throw Failure("cache_limit", "本页过大，请缩小资源范围。")
        }
        return try replace(value)
    }

    func clear() throws {
        _ = try replace([])
    }

    private func replace(_ value: [Object]) throws -> Int? {
        let result = try wire.request("host.storage.set", [
            "key": "resources.v1", "expectedRevision": revision, "value": value
        ])
        return result["revision"] as? Int
    }
}
