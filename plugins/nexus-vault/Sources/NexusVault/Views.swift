import Foundation

func action(_ id: String, _ title: String, _ values: Object = [:]) -> Object {
    ["action": id, "title": String(title.prefix(160)), "values": values]
}

func view(_ kind: String, _ title: String, _ contents: Object) -> Object {
    var result = contents
    result["kind"] = kind
    result["title"] = String(title.prefix(160))
    return ["view": result]
}

func list(_ title: String, _ items: [Object], more: [Object] = []) -> Object {
    view("list", title, ["items": items, "actions": more])
}

func form(_ title: String, fields: [Object], submit: Object) -> Object {
    view("form", title, ["fields": fields, "submit": submit, "retainOnError": true])
}

func field(_ id: String, _ title: String, _ kind: String = "text", required: Bool = true) -> Object {
    ["id": id, "label": title, "kind": kind, "required": required]
}

extension Resource {
    var onlineItem: Object {
        var entry = item
        entry["values"] = ["id": id, "includeMetadata": true] as Object
        return entry
    }

    var item: Object {
        var entry = action("detail", title, ["id": id])
        entry["subtitle"] = subtitle
        entry["icon"] = "bookmark"
        entry["preview"] = preview
        entry["id"] = id
        return entry
    }

    func detail(actions allowed: [String], revision: Int?) -> Object {
        var actions = [Object]()
        let hasLink = webURL(address) != nil
        if hasLink {
            actions.append(action("open", "打开链接", ["id": id]))
            actions.append(action("copy", "复制链接", ["id": id]))
        } else if Magnet(address) != nil {
            actions.append(action("copy", "复制磁力链接", ["id": id]))
        }
        actions.append(action("metadata", "元数据与 AI 摘要", ["id": id]))
        actions.append(action("annotation", "批注与评分", ["id": id]))
        if let revision {
            let source: Object = ["id": id, "expectedRevision": revision]
            actions.append(action("draft-note", "保存为 Recall 笔记", source))
            if hasLink { actions.append(action("draft-bookmark", "保存为 Recall 收藏", source)) }
        } else if allowed.contains("draft-note") || (hasLink && allowed.contains("draft-bookmark")) {
            actions.append(action("detail", "在 Recall 中使用", ["id": id]))
        }
        actions.append(action("star", starred ? "取消星标" : "添加星标", ["id": id, "enabled": !starred]))
        actions.append(action("later", later ? "移出稍后查看" : "稍后查看", ["id": id, "enabled": !later]))
        if stash { actions.append(action("targets", "整理到资源库", ["id": id])) }
        let text = [subtitle, address, summary, status].filter { !$0.isEmpty }.joined(separator: "\n")
        let visible = actions.filter { allowed.contains($0.string("action")) }
        return view("detail", title, ["text": text, "actions": visible, "preview": preview.merging(["address": address, "description": summary]) { _, new in new }])
    }
}
