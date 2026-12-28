import Foundation

private struct Annotation {
    let version: String
    let checked: Bool
    let rating: Int
    let comment: String

    init(_ raw: Any?) throws {
        if raw is NSNull {
            version = "none"
            checked = false
            rating = 0
            comment = ""
            return
        }
        guard let row = raw as? Object, !row.string("updatedAt").isEmpty,
              let checked = row["checked"] as? Bool, let comment = row["comment"] as? String else {
            throw Failure.malformed
        }
        version = row.string("updatedAt")
        self.checked = checked
        self.comment = comment
        rating = row["rating"] as? Int ?? 0
        guard (0...5).contains(rating) else { throw Failure.malformed }
    }

    func editor(_ resource: Resource) -> Object {
        var check = field("checked", "已查看", "toggle", required: false)
        check["value"] = checked
        var score = field("rating", "评分（0 清除，1–5 星）", "integer")
        score["value"] = rating
        score["min"] = 0
        score["max"] = 5
        var text = field("comment", "批注", "multiline", required: false)
        text["value"] = comment
        text["maxLength"] = 5000
        return form(resource.title, fields: [check, score, text],
                    submit: action("save-annotation", "保存批注", ["id": resource.id, "version": version]))
    }

    func changes(_ values: Object) throws -> Object {
        guard values.string("version") == version else { throw Failure.changed }
        guard let newComment = values["comment"] as? String, newComment.utf16.count <= 5000,
              let flag = values["checked"] as? NSNumber, String(cString: flag.objCType) == "c",
              let newRating = Int(String(describing: values["rating"] ?? "")), (0...5).contains(newRating) else {
            throw Failure("invalid_params", "请输入 0 至 5 的整数评分，批注最多 5000 个字符。")
        }
        var patch = Object()
        if newComment != comment { patch["comment"] = newComment }
        if flag.boolValue != checked { patch["checked"] = flag.boolValue }
        if newRating != rating {
            if newRating == 0 { patch["rating"] = NSNull() }
            else { patch["rating"] = newRating }
        }
        return patch
    }
}

extension Plugin {
    func remoteDetail(_ id: String, _ values: Object, resource: Resource) throws -> Object {
        let path = "/api/v1/resources/" + resource.id
        let row = try api.call(path)
        guard row.string("id").lowercased() == resource.id else { throw Failure.malformed }
        if id == "metadata" { return try metadata(row, resource: resource) }
        let current = try Annotation(row["annotation"])
        if id == "annotation" { return current.editor(resource) }
        let patch = try current.changes(values)
        if patch.isEmpty { return view("text", resource.title, ["text": "批注已是最新版本。"]) }
        _ = try api.call(path + "/annotation", method: "PATCH", body: patch)
        return view("text", resource.title, ["text": "批注已保存。"])
    }

    func enrich(_ result: inout Object, with row: Object, resource: Resource) throws {
        guard var page = result["view"] as? Object, var preview = page["preview"] as? [String: String] else {
            throw Failure.frame
        }
        let metadata = row["metadata"] as? Object
        let data = metadata?["data"] as? Object
        let extra = data?["extra"] as? Object
        let summary = extra?["aiSummary"] as? Object
        if let media = row["gallery"] as? [[String: String]], !media.isEmpty {
            preview = preview.filter { !$0.key.hasPrefix("image.") && !$0.key.hasPrefix("full.") && $0.key != "ratio" }
            preview.merge(Resource.artwork(media, thumbnail: row.string("thumbnail"))) { _, new in new }
        }
        if let vault = try? row.identifier("vaultId") {
            preview["webPath"] = vaultPath(vault) + "#resource-" + resource.id
        }
        preview["summary"] = summary.map { String($0.string("text").prefix(16000)) }
        preview["provider"] = metadata?.string("provider")
        if !row.string("description").isEmpty {
            preview["description"] = row.string("description")
        }
        if let data {
            if preview["description"]?.isEmpty != false { preview["description"] = data.string("description") }
            if let bytes = data["size"] as? NSNumber {
                preview["size"] = ByteCountFormatter.string(fromByteCount: bytes.int64Value, countStyle: .file)
            }
            if let files = data["files"] as? [String] { preview["files"] = files.joined(separator: "\n") }
        }
        if let note = row["annotation"] as? Object {
            preview["rating"] = String(note["rating"] as? Int ?? 0)
            preview["comment"] = note.string("comment")
        }
        page["preview"] = preview
        result["view"] = page
    }

    private func metadata(_ row: Object, resource: Resource) throws -> Object {
        let metadata = row["metadata"] as? Object ?? [:]
        let data = metadata["data"] as? Object ?? [:]
        let extra = data["extra"] as? Object
        let summary = extra?["aiSummary"] as? Object
        let states = ["pending": "等待处理", "processing": "处理中", "completed": "已完成", "failed": "处理失败"]
        var lines = ["解析状态　" + (states[row.string("metadataStatus")] ?? "未知")]
        for (label, value) in [
            ("来源", metadata.string("provider")), ("类型", row.string("type")),
            ("标题", data.string("title")), ("文件类型", data.string("fileType")),
            ("更新时间", metadata.string("updatedAt"))
        ] where !value.isEmpty {
            lines.append(label + "　" + value)
        }
        if let bytes = data["size"] as? Int64, bytes >= 0 {
            lines.append("大小　" + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        if let count = data["fileCount"] as? Int, count >= 0 { lines.append("文件数　\(count)") }
        if !data.string("description").isEmpty { lines.append("\n" + data.string("description")) }

        let status = summary?.string("status") ?? ""
        lines.append("\nAI 摘要　" + (states[status] ?? "暂无摘要"))
        if let summary, ["completed", "processing"].contains(status), !summary.string("text").isEmpty {
            lines.append(summary.string("text"))
        }
        let text = lines.joined(separator: "\n")
        guard text.utf8.count <= 65536 else {
            throw Failure("invalid_params", "元数据超过 64 KiB，请在 Nexus Vault 中查看。")
        }
        return view("detail", resource.title, [
            "text": text, "actions": [action("metadata", "刷新状态", ["id": resource.id])]
        ])
    }
}
