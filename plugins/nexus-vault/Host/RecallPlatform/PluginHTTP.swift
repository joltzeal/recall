import Foundation
import CryptoKit
import RecallContracts

final class PluginHTTP: NSObject, URLSessionTaskDelegate {
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 7
        return URLSession(configuration: config, delegate: PluginHTTP(), delegateQueue: nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// Only media returned by the service may be requested. Signed URLs stay in this session.
struct VaultImage {
    let url: URL
    let authenticated: Bool
    let key: String

    init?(_ raw: String, server: String, mediaServer: String = "") {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 4096, !value.contains("\\"),
              let origin = URL(string: server), origin.host != nil,
              let parts = URLComponents(string: value), parts.fragment == nil,
              parts.user == nil, parts.password == nil,
              !parts.path.contains("\\"), !parts.path.split(separator: "/").contains(".."),
              !parts.path.contains("%"), !parts.path.contains("//"),
              let url = URL(string: value, relativeTo: origin)?.absoluteURL,
              url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return nil }
        let local = host == origin.host?.lowercased() && (url.port ?? 443) == (origin.port ?? 443)
        if local {
            let path = parts.percentEncodedPath
            let stream = path.wholeMatch(of: /\/api\/v1\/resources\/[a-fA-F0-9-]{36}\/media\/[0-9]+\/stream/) != nil
            guard path.hasPrefix("/api/v1/media/") || (stream && (parts.query == nil || parts.query == "variant=thumbnail"))
                    || (path == "/api/v1/social-video/media" && parts.queryItems?.first?.name == "url") else { return nil }
        } else {
            let sources = ["twimg.com", "redd.it", "redditmedia.com", "ytimg.com", "ggpht.com",
                           "githubusercontent.com", "qpic.cn", "hdslb.com", "douyinpic.com", "douyinstatic.com",
                           "tiktokcdn.com", "tiktokcdn-us.com", "telegram-cdn.org", "telesco.pe", "unsplash.com",
                           "r2.dev", "r2.cloudflarestorage.com", "aliyuncs.com", "myqcloud.com", "whatslink.info"]
            let configured = URL(string: mediaServer)
            let custom = host == configured?.host?.lowercased() && (url.port ?? 443) == (configured?.port ?? 443)
            let known = sources.contains { host == $0 || host.hasSuffix("." + $0) }
                || host.hasSuffix(".amazonaws.com") && host.split(separator: ".").contains("s3")
            guard parts.scheme?.lowercased() == "https", custom || (known && (url.port ?? 443) == 443)
            else { return nil }
        }
        self.url = url
        authenticated = local
        if local && parts.query == nil {
            key = parts.percentEncodedPath
        } else {
            key = "image-" + Data(SHA256.hash(data: Data(url.absoluteString.utf8))).base64EncodedString()
        }
    }
}

/// Paths and response fields are scoped to the reviewed Nexus Vault release.
enum VaultService {
    static let sessionPath = "/api/auth/get-session"
    static let loginPath = "/api/auth/sign-in/email"
    static let logoutPath = "/api/auth/sign-out"
    static let stashPath = "/api/v1/resource-stash"

    private static func allowsRecent(_ action: String, query: Values, values: PluginObject) -> Bool {
        guard ["recent", "load-more"].contains(action), let scope = values["scope"] as? String,
              ["owned", "shared"].contains(scope) else { return false }
        var expected = ["scope": scope, "sort": "createdAt", "order": "desc", "limit": "24"]
        if action == "load-more" {
            guard let cursor = values["cursor"] as? String, !cursor.isEmpty,
                  cursor.utf16.count <= 1000 else { return false }
            expected["cursor"] = cursor
        } else if values["cursor"] != nil { return false }
        return query == expected
    }

    static func request(_ params: PluginObject, action: String, origin: String, input: Values,
                        secret: String, selection: String, bookmark: PluginBookmark?, parameters: Data = Data("{}".utf8)) throws -> URLRequest {
        guard params["originSetting"] as? String == "server", params["session"] as? String == "private",
              let method = params["method"] as? String, let path = params["path"] as? String,
              let query = params["query"] as? Values, var parts = URLComponents(string: origin) else {
            throw WorkspaceError.unavailable
        }
        let get = ["login": sessionPath, "session": sessionPath, "vaults": "/api/v1/vaults",
                   "resources": "/api/v1/resources", "stash": stashPath, "stars": "/api/v1/resource-stars",
                   "read-later": "/api/v1/resource-read-later", "online-search": "/api/v1/search"]
        let post = ["login": loginPath, "logout": logoutPath, "save": stashPath, "save-bookmark": stashPath]
        let values = try JSONSerialization.jsonObject(with: parameters) as? PluginObject ?? [:]
        let resource = (values["id"] as? String).flatMap(UUID.init(uuidString:))
            .map { "/api/v1/resources/" + $0.uuidString.lowercased() }
        let remoteRead = path == resource && (["metadata", "annotation", "save-annotation"].contains(action)
            || (action == "detail" && values["includeMetadata"] as? Bool == true))
        let flag = action == "star" ? "/star" : "/read-later"
        let changeFlag = ["star", "later"].contains(action) && path == resource.map { $0 + flag }
            && values["enabled"] as? Bool == (method == "POST") && ["POST", "DELETE"].contains(method)
        let annotate = action == "save-annotation" && path == resource.map { $0 + "/annotation" } && method == "PATCH"
        let wall = query.isEmpty && ((action == "overview" && path == "/api/v1/vaults")
            || (action == "shared" && path == "/api/v1/vaults/shared"))
        let vaultPage = ["overview", "shared", "spaces", "recent"].contains(action)
            && values["scope"] == nil && query["vaultId"].flatMap(UUID.init(uuidString:)) != nil
            && query["limit"] == "24" && Set(query.keys).isSubset(of: ["vaultId", "limit", "cursor"])
        let library = wall || (path == "/api/v1/resources" &&
            (vaultPage || allowsRecent(action, query: query, values: values)))
        let space = action == "spaces" && path.wholeMatch(of: /\/api\/v1\/vaults\/[0-9a-f-]{36}/) != nil
        let standardRead = get[action] == path && (action != "resources" || query["scope"] == nil)
        guard (method == "GET" && (standardRead || space || library || remoteRead)) ||
              ((changeFlag || annotate || (method == "POST" && post[action] == path)) && query.isEmpty) else { throw WorkspaceError.unavailable }
        parts.path = path
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let endpoint = parts.url else { throw WorkspaceError.unavailable }
        var request = URLRequest(url: endpoint)
        request.httpMethod = method
        request.setValue(origin, forHTTPHeaderField: "Origin")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if annotate {
            guard let patch = params["body"] as? PluginObject, !patch.isEmpty,
                  Set(patch.keys).isSubset(of: ["checked", "rating", "comment"]) else { throw WorkspaceError.unavailable }
            if let checked = patch["checked"] as? Bool, checked != (input["checked"] == "1") { throw WorkspaceError.conflict }
            if let rating = patch["rating"], (rating as? Int ?? 0) != Int(input["rating"] ?? "") { throw WorkspaceError.conflict }
            if let comment = patch["comment"] as? String, comment != input["comment"] { throw WorkspaceError.conflict }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: patch)
        } else if method == "POST" {
            var body = Values()
            let handles = params["secretFields"] as? Values ?? [:]
            if path == loginPath {
                guard handles == ["password": secret], let password = input["password"], !password.isEmpty,
                      let email = input["email"] else { throw WorkspaceError.unavailable }
                body = ["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "password": password]
            } else if path == stashPath {
                guard let fields = params["body"] as? Values, fields["url"] != nil,
                      Set(fields.keys).isSubset(of: ["url", "title", "description"]) else { throw WorkspaceError.unavailable }
                if action == "save-bookmark" {
                    guard let bookmark, let source = params["source"] as? PluginObject,
                          source["selection"] as? String == selection,
                          source["expectedRevision"] as? Int == bookmark.revision,
                          fields["url"] == bookmark.url else { throw WorkspaceError.conflict }
                }
                body = fields
                if !handles.isEmpty {
                    guard handles == ["extractionCode": secret], let code = input["extractionCode"] else {
                        throw WorkspaceError.unavailable
                    }
                    body["extractionCode"] = code
                }
            }
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return request
    }

    // The sandbox exchanges one reply at a time. Fetch only the declared four-page
    // batch concurrently and still validate each request before delivering its response.
    static func recentPages(parameters: Data, origin: String, session: URLSession) async throws -> [URL: (Int, Data)] {
        guard let values = try JSONSerialization.jsonObject(with: parameters) as? PluginObject,
              let scopes = values["vaults"] as? [PluginObject] else { return [:] }
        var requests = [URL: URLRequest]()
        for scope in scopes.prefix(4) {
            guard let id = scope["id"] as? String, let uuid = UUID(uuidString: id) else { continue }
            var query = ["vaultId": uuid.uuidString.lowercased(), "limit": "24"]
            if let cursor = scope["cursor"] as? String, !cursor.isEmpty, cursor.utf16.count <= 1000 {
                query["cursor"] = cursor
            }
            let params: PluginObject = ["method": "GET", "path": "/api/v1/resources", "query": query,
                                        "originSetting": "server", "session": "private"]
            let page = try request(params, action: "recent", origin: origin, input: [:],
                                   secret: "", selection: "", bookmark: nil)
            if let url = page.url { requests[url] = page }
        }
        return await withTaskGroup(of: (URL, Int, Data).self) { group in
            for (url, page) in requests {
                group.addTask {
                    do {
                        let (status, data) = try await fetch(page, session: session)
                        return (url, status, data)
                    } catch {
                        return (url, 503, Data())
                    }
                }
            }
            var result = [URL: (Int, Data)]()
            for await (url, status, data) in group { result[url] = (status, data) }
            return result
        }
    }

    static func fetch(_ request: URLRequest, session: URLSession) async throws -> (Int, Data) {
        let (stream, response) = try await session.bytes(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw WorkspaceError.unavailable }
        defer { stream.task.cancel() }
        guard (200...299).contains(status), request.url?.path != loginPath, request.url?.path != logoutPath
        else { return (status, Data()) }
        var data = Data()
        for try await byte in stream {
            guard data.count < 4 * 1024 * 1024 else { throw WorkspaceError.invalid(L10n.text("服务响应过大。")) }
            data.append(byte)
        }
        return (status, data)
    }

    // Preserve display order across normalized media, provider cards and older starred rows.
    private static func gallery(_ row: PluginObject, image: (String) -> String?, budget: inout Int) -> [Values] {
        let metadata = row["metadata"] as? PluginObject
        let data = metadata?["data"] as? PluginObject ?? row["metadataDataJson"] as? PluginObject ?? [:]
        let preview = (data["preview"] as? PluginObject)?["data"] as? PluginObject
        let telegram = (data["extra"] as? PluginObject)?["telegram"] as? PluginObject
        let id = (row["sourceResourceId"] ?? row["id"]) as? String
        var result = [Values]()
        var seen = Set<String>()
        func append(_ item: PluginObject, index: Int) {
            let kind = item["kind"] as? String
            let thumbnail = (item["previewUrl"] as? String).flatMap(image)
                ?? (item["thumbnailUrl"] as? String).flatMap(image)
            let full: String?
            if item["provider"] as? String == "gofile", let id, UUID(uuidString: id) != nil,
               kind == "image" || (kind == "video" && item["thumbnailUrl"] is String) {
                let variant = kind == "video" ? "?variant=thumbnail" : ""
                full = image("/api/v1/resources/\(id)/media/\(index)/stream" + variant)
            } else {
                full = kind == "image" ? (item["url"] as? String).flatMap(image) : nil
            }
            guard let cover = thumbnail ?? full, seen.insert(full ?? cover).inserted else { return }
            var entry = ["image": cover]
            if let full, full != cover { entry["full"] = full }
            if let width = item["width"] as? Double, let height = item["height"] as? Double,
               width > 0, height > 0 {
                entry["ratio"] = String(width / height)
            }
            let cost = entry.values.reduce(64) { $0 + $1.utf8.count }
            guard cost <= budget else { return }
            budget -= cost
            result.append(entry)
        }
        let initialBudget = budget
        var best = [Values]()
        var remaining = budget
        for source in [data, preview, telegram] {
            guard let items = source?["media"] as? [Any], items.count > best.count else { continue }
            result = []
            seen.removeAll()
            budget = initialBudget
            for (index, item) in items.enumerated() {
                if budget <= 0 || result.count == 200 { break }
                if let media = item as? PluginObject { append(media, index: index) }
            }
            if result.count > best.count {
                best = result
                remaining = budget
            }
        }
        budget = remaining
        if !best.isEmpty { return best }
        if result.isEmpty, let preview { append(preview, index: 0) }
        if result.isEmpty { append(data, index: 0) }
        return result
    }

    static func filtered(_ data: Data, path: String, image: (String) -> String? = { _ in nil }) throws -> PluginObject {
        guard let body = try JSONSerialization.jsonObject(with: data) as? PluginObject else {
            throw WorkspaceError.unavailable
        }
        if path == sessionPath {
            let user = body["user"] as? PluginObject
            return ["user": ["id": user?["id"] as? String ?? ""]]
        }
        guard body["success"] as? Bool == true, let payload = body["data"] as? PluginObject else {
            throw WorkspaceError.invalid(L10n.text("服务没有返回有效的资源数据。"))
        }
        let keys: Set<String> = ["id", "title", "url", "description", "metadataStatus", "isStarred",
                                 "isReadLater", "stash", "sourceVaultId", "sourceResourceId", "sourceVaultTitle",
                                 "sourceSpaceName", "vaultName", "spaceName", "vaultTitle", "vaultId", "name",
                                 "createdAt", "type", "resourceCount"]
        var mediaBudget = 256 * 1024
        func fields(_ row: PluginObject) -> PluginObject {
            var clean = row.filter { keys.contains($0.key) && ($0.value is String || $0.value is Bool || ($0.key == "resourceCount" && $0.value is Int)) }
            if path == "/api/v1/vaults" || path == "/api/v1/vaults/shared" {
                if let background = row["cardBackgroundImage"] as? String {
                    clean["cardBackgroundImage"] = image(background)
                }
                if let cover = row["cover"] as? String, !cover.isEmpty {
                    if cover.count <= 4, cover.utf8.count <= 64, !cover.contains("/") {
                        clean["cover"] = cover
                    } else { clean["avatar"] = image(cover) }
                }
                clean["ownerName"] = row["ownerName"] as? String
                clean["role"] = row["role"] as? String
            }
            if path != "/api/v1/vaults", path != "/api/v1/vaults/shared" {
                let metadata = row["metadata"] as? PluginObject
                let data = metadata?["data"] as? PluginObject ?? row["metadataDataJson"] as? PluginObject
                let description = [row["description"], data?["description"]].compactMap { $0 as? String }
                    .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if let description {
                    clean["description"] = description
                    if description.contains("!["),
                       let parsed = try? AttributedString(markdown: description) {
                        for url in parsed.runs.compactMap(\.imageURL).prefix(200) {
                            if let key = image(url.absoluteString), clean["descriptionImage"] == nil {
                                clean["descriptionImage"] = key
                            }
                        }
                    }
                }
            }
            let media = gallery(row, image: image, budget: &mediaBudget)
            if let first = media.first {
                clean["thumbnail"] = first["image"]
                clean["gallery"] = media
            }
            return clean
        }
        var result = fields(payload)
        if path.hasPrefix("/api/v1/resources/") {
            if let annotation = payload["annotation"] as? PluginObject {
                result["annotation"] = annotation.filter { ["checked", "comment", "rating", "updatedAt"].contains($0.key) }
            } else if payload["annotation"] is NSNull { result["annotation"] = NSNull() }
            if let metadata = payload["metadata"] as? PluginObject, let data = metadata["data"] as? PluginObject {
                var clean = data.filter { ["title", "description", "fileType", "size", "fileCount"].contains($0.key) }
                if let extra = data["extra"] as? PluginObject, let summary = extra["aiSummary"] as? PluginObject {
                    clean["extra"] = ["aiSummary": summary.filter { ["status", "text"].contains($0.key) }]
                }
                if let tree = data["tree"] as? [PluginObject] {
                    var files = [String]()
                    func collect(_ nodes: [PluginObject], depth: Int) {
                        guard depth < 12 else { return }
                        for node in nodes {
                            if files.count >= 120 { return }
                            let name = node["name"] as? String ?? node["path"] as? String ?? ""
                            files.append(String(repeating: "  ", count: depth) + String(name.prefix(160)))
                            if let children = node["children"] as? [PluginObject] { collect(children, depth: depth + 1) }
                        }
                    }
                    collect(tree, depth: 0)
                    clean["files"] = files
                }
                var details = metadata.filter { ["provider", "updatedAt"].contains($0.key) }
                details["data"] = clean
                result["metadata"] = details
            }
        }
        for key in ["items", "resources", "spaces"] {
            if let rows = payload[key] as? [PluginObject] {
                result[key] = rows.map { row in
                    var clean = fields(row)
                    if let resource = row["resource"] as? PluginObject { clean["resource"] = fields(resource) }
                    return clean
                }
            }
        }
        if let vault = payload["vault"] as? PluginObject { result["vault"] = fields(vault) }
        result["nextCursor"] = payload["nextCursor"] as? String
        return ["success": true, "data": result]
    }
}
