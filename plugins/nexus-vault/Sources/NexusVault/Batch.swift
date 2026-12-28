import Foundation

extension Cache {
    func selected(_ values: Object) throws -> [Resource] {
        guard values["revision"] as? Int == revision else { throw Failure.changed }
        guard let ids = values["ids"] as? [String], (1...50).contains(ids.count) else { throw Failure.invalid }
        var seen = Set<String>()
        let selected = try ids.map { try find($0.lowercased()) }.filter { seen.insert($0.id).inserted }
        guard let first = selected.first, selected.allSatisfy({ $0.stash == first.stash }) else {
            throw Failure("invalid_params", "请分别整理闪存和资源库中的资源。")
        }
        return selected
    }
}

extension Plugin {
    func batchForm(_ values: Object) throws -> Object {
        let snapshot = try cache()
        var selection = values
        // Older hosts return no revision from storage.set. Bind it when the picker opens.
        if selection["revision"] == nil { selection["revision"] = snapshot.revision }
        let rows = try snapshot.selected(selection)
        var picker = field("ids", "选择资源", "multiSelect")
        picker["options"] = rows.map { ["id": $0.id, "title": String($0.title.prefix(160))] }
        return form("批量整理", fields: [picker],
                    submit: action("batch-targets", "选择目标空间", ["revision": snapshot.revision]))
    }

    func batchMove(_ values: Object) throws -> Object {
        let snapshot = try cache()
        let rows = try snapshot.selected(values)
        let destination = try ["targetVaultId": values.identifier("vaultId"), "targetSpaceId": values.identifier("spaceId")]
        var moved = [Resource]()
        var reports = [Object]()

        if rows[0].stash {
            // The service only supports individual moves out of a stash.
            organize: for row in rows {
                let path = "/api/v1/resource-stash/resources/\(row.id)/organize"
                do {
                    let result = try api.call(path, method: "POST", body: destination)
                    guard result.string("id").lowercased() == row.id else { throw Failure.malformed }
                    moved.append(row)
                } catch let error as Failure {
                    switch error.code {
                    case "permission_denied", "unauthorized", "cancelled", "invalid_frame": throw error
                    case "conflict", "invalid_params", "not_found":
                        reports.append(["title": String(row.title.prefix(160)), "subtitle": error.message])
                    default:
                        reports.append(["title": String(row.title.prefix(160)), "subtitle": "移动结果待核对，请刷新闪存。"])
                        let skipped = rows.count - moved.count - reports.count
                        if skipped > 0 { reports.append(["title": "剩余 \(skipped) 条尚未提交"]) }
                        break organize
                    }
                }
            }
        } else {
            var body: Object = destination
            body["action"] = "move"
            body["resourceIds"] = rows.map(\.id)
            let response = try api.call("/api/v1/resources/transfer", method: "POST", body: body)
            guard response.string("action") == "move", let items = response["items"] as? [Object],
                  items.count == rows.count,
                  Set(items.map { $0.string("id").lowercased() }) == Set(rows.map(\.id)) else {
                throw Failure("provider_unavailable", "请刷新目标空间，核对实际移动结果。")
            }
            moved = rows
        }

        for index in moved.indices {
            moved[index].stash = false
            moved[index].vaultTitle = values.string("vaultTitle")
            moved[index].spaceName = values.string("spaceName")
        }
        do {
            try snapshot.merge(moved)
        } catch let error as Failure where error == .denied || error == .cancelled {
            throw error
        } catch {
            reports.append(["title": "远端已移动，请刷新本地缓存。"])
        }
        let message = "已移动 \(moved.count) / \(rows.count) 条资源"
        if reports.isEmpty { return view("text", "批量整理", ["text": message]) }
        return list(message, reports)
    }
}
