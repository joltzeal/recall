import Foundation

private func validSelection(_ handle: String) -> Bool {
    !handle.isEmpty && handle.utf8.count <= 128 && !handle.contains(where: \.isWhitespace)
}

struct SelectedBookmark {
    let selection: String
    let revision: Int
    let address: String
    let title: String

    init(_ params: Object) throws {
        selection = params.string("selection")
        guard validSelection(selection), let record = params["record"] as? Object,
              record.string("type") == "bookmark",
              let revision = record["revision"] as? Int, revision > 0 else {
            throw Failure.invalid
        }
        self.revision = revision
        address = record.string("url").trimmingCharacters(in: .whitespacesAndNewlines)
        guard webURL(address) != nil, address.utf16.count <= 4096 else { throw Failure.invalid }
        title = record.string("title")
    }

    var fields: Object { ["url": address, "title": title] }

    // The host reissues a selection for the same record and checks it again at dispatch.
    func confirmedSource(_ values: Object) throws -> Object {
        guard values["expectedRevision"] as? Int == revision,
              values.string("url").utf8.elementsEqual(address.utf8) else { throw Failure.changed }
        return ["selection": selection, "expectedRevision": revision]
    }
}

extension Plugin {
    func captureForm(_ values: Object, revision: Int? = nil) throws -> Object {
        let address = values.string("url").trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.utf16.count <= 4096, address.isEmpty || webURL(address) != nil || Magnet(address) != nil,
              values.string("title").utf8.count <= 65536 else { throw Failure.invalid }
        var url = field("url", revision == nil ? "网页、网盘或磁力链接" : "链接")
        url["value"] = address
        var title = field("title", "标题", required: false)
        title["value"] = values.string("title")
        var submit = action("save", "保存到闪存")
        if let revision {
            url["readOnly"] = true
            submit = action("save-bookmark", "发送到闪存", ["expectedRevision": revision])
        }
        var fields = [url, title, field("description", "描述", "multiline", required: false)]
        if revision == nil || webURL(address).map(isDriveShare) == true {
            var code = field("extractionCode", "网盘提取码", "secret", required: false)
            code["maxLength"] = 200
            fields.append(code)
        }
        return form("保存到 Nexus Vault 闪存", fields: fields, submit: submit)
    }

    func draft(_ actionID: String, _ values: Object, selection: String) throws -> Object {
        guard validSelection(selection) else { throw Failure.invalid }
        let id = try values.identifier("id")
        let snapshot = try cache()
        guard values["expectedRevision"] as? Int == snapshot.revision else { throw Failure.changed }
        let resource = try snapshot.find(id)
        guard resource.title.count <= 160 else {
            throw Failure("invalid_params", "资源标题超过 160 个字符，请缩短后重试。")
        }

        let kind: String
        let fields: [String: String]
        let preview: String
        let link = webURL(resource.address) == nil ? "" : resource.address
        if actionID == "draft-bookmark" {
            guard !link.isEmpty, link.utf16.count <= 4096 else { throw Failure.invalid }
            kind = "bookmark.create"
            fields = ["title": resource.title, "url": link]
            preview = link
        } else {
            let parts = [resource.summary, link].filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            let body = parts.isEmpty ? resource.title : parts.joined(separator: "\n\n")
            guard body.utf8.count <= 65536 else {
                throw Failure("invalid_params", "笔记正文超过 64 KiB，请缩短后重试。")
            }
            kind = "note.create"
            fields = ["title": resource.title, "body": body]
            preview = body
        }
        let proposal: Object = [
            "id": actionID, "kind": kind, "selection": selection,
            "expectedRevision": snapshot.revision, "values": fields
        ]
        var result = view("text", resource.title, ["text": preview])
        result["proposals"] = [proposal]
        return result
    }
}
