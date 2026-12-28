import Foundation

struct Service {
    let wire: Wire
    let grants: Set<String>

    func call(_ path: String, method: String = "GET", query: [String: String] = [:],
              body: Object = [:], secretFields: [String: String] = [:], source: Object? = nil) throws -> Object {
        guard grants.isSuperset(of: ["network.request", "secrets.private"]) else { throw Failure.denied }
        var args: Object = ["originSetting": "server", "method": method, "path": path,
                            "session": "private", "query": query]
        if method == "POST" || method == "PATCH" { args["body"] = body }
        if !secretFields.isEmpty { args["secretFields"] = secretFields }
        if let source { args["source"] = source }
        let reply = try wire.request("host.network.request", args)
        guard let status = reply["status"] as? Int else { throw Failure.frame }
        switch status {
        case 200..<300: break
        case 400, 422: throw Failure.invalid
        case 401:
            if secretFields["password"] == nil, path != "/api/auth/sign-out" { try clearSession() }
            throw Failure.expired
        case 403: throw Failure.denied
        case 404: throw Failure.missing
        case 409: throw Failure("conflict", "目标位置已有该链接，或资源状态已变化。请刷新后核对。")
        default: throw Failure.unavailable
        }

        if path.hasPrefix("/api/auth/") {
            if path.hasSuffix("get-session") {
                guard let body = reply["body"] as? Object, let user = body["user"] as? Object,
                      !user.string("id").isEmpty else {
                    try clearSession()
                    throw Failure.expired
                }
                return user
            }
            return [:]
        }
        guard let envelope = reply["body"] as? Object, envelope["success"] as? Bool == true,
              let data = envelope["data"] as? Object else { throw Failure.malformed }
        return data
    }

    func clearSession() throws {
        guard grants.contains("secrets.private") else { throw Failure.denied }
        _ = try wire.request("host.session.clear", ["clearStorage": true])
    }

    func logout() throws -> String {
        do {
            _ = try call("/api/auth/sign-out", method: "POST")
        } catch let error as Failure where error == .cancelled {
            throw Failure.cancelled
        } catch {
            try clearSession()
            return "本地会话和缓存已清除，远端退出状态待确认。"
        }
        try clearSession()
        return "已退出，插件缓存已清除。"
    }

    func capture(_ values: Object, source: Object? = nil) throws -> Resource {
        let address = values.string("url").trimmingCharacters(in: .whitespacesAndNewlines)
        var title = values.string("title").trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = values.string("description")
        guard address.utf16.count <= 4096, summary.utf8.count <= 65536 else { throw Failure.invalid }
        let magnet = Magnet(address)
        let web = webURL(address)
        guard web != nil || magnet != nil else { throw Failure.invalid }
        if title.isEmpty { title = magnet?.name ?? "" }
        guard title.utf16.count <= 200 else { throw Failure.invalid }
        var secrets = [String: String]()
        let code = values.string("extractionCode")
        if !code.isEmpty {
            guard let web, isDriveShare(web), code.hasPrefix("secret-"), code.count > 7 else {
                throw Failure("invalid_params", "请为支持的网盘分享链接填写提取码。")
            }
            secrets["extractionCode"] = code
        }
        var body: Object = ["url": magnet?.address ?? address, "description": summary]
        if !title.isEmpty { body["title"] = title }
        let result = try call("/api/v1/resource-stash", method: "POST", body: body,
                              secretFields: secrets, source: source)
        body["id"] = result.string("id")
        body["metadataStatus"] = result.string("metadataStatus")
        return try Resource(body, collection: "resource-stash")
    }
}
