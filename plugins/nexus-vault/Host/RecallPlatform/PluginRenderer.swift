import Foundation
import RecallContracts

enum PluginRenderer {
    static let supported: Set<String> = [
        "overview", "shared", "recent", "load-more", "metadata", "annotation", "save-annotation", "star", "later",
        "home", "login", "session", "logout", "stash", "vaults", "spaces", "resources", "stars", "read-later",
        "search", "online-search", "cached", "clear-cache", "detail", "copy", "open", "capture", "save",
        "send-bookmark", "save-bookmark", "draft-note", "draft-bookmark"
    ]

    static func page(_ result: PluginObject, lookup: Bool, allowed: Set<String>, selection: String,
                     revision: Int, action: String, link: URL?) throws -> PluginPage {
        let view = lookup ? result : result["view"] as? PluginObject ?? [:]
        let items = view["items"] as? [PluginObject] ?? []
        let extras = view["actions"] as? [PluginObject] ?? []
        let folders = view["folders"] as? [PluginObject] ?? []
        let filters = view["filters"] as? [PluginObject] ?? []
        guard let form = (view["fields"] ?? [PluginObject]()) as? [PluginObject] else {
            throw WorkspaceError.invalid(L10n.text("插件表单格式有误。"))
        }
        let rawFields = form.map { field in
            var normalized = field
            if let value = field["value"] as? NSNumber {
                normalized["value"] = value.stringValue
            }
            return normalized
        }
        let fields = try JSONDecoder().decode([PluginPage.Input].self, from:
            JSONSerialization.data(withJSONObject: rawFields))
        let title = view["title"] as? String ?? ""
        guard lookup || ["form", "text", "list", "detail"].contains(view["kind"] as? String ?? ""),
              title.count <= 256, items.count <= (lookup ? 10 : 50), extras.count <= 24,
              folders.count <= 50, filters.count <= 53, fields.count <= 12, Set(fields.map(\.id)).count == fields.count,
              fields.allSatisfy({ ["secret", "text", "multiline", "toggle", "integer"].contains($0.kind) }) else {
            throw WorkspaceError.invalid(L10n.text("插件页面格式有误。"))
        }
        func button(_ object: PluginObject) throws -> PluginAction? {
            guard let key = object["action"] as? String, let label = object["title"] as? String,
                  lookup ? key == "detail" : allowed.contains(key) else { return nil }
            let data = try JSONSerialization.data(withJSONObject: object["values"] ?? PluginObject(), options: .sortedKeys)
            return PluginAction(key, title: label, subtitle: object["subtitle"] as? String,
                                confirm: object["confirm"] as? String, preview: object["preview"] as? Values ?? [:],
                                parameters: data)
        }
        var draft: Draft?
        if let proposals = result["proposals"] as? [PluginObject] {
            guard !lookup, proposals.count == 1, let proposal = proposals.first,
                  proposal["selection"] as? String == selection, proposal["expectedRevision"] as? Int == revision,
                  let values = proposal["values"] as? Values, allowed.contains(action) else {
                throw WorkspaceError.conflict
            }
            switch (action, proposal["kind"] as? String) {
            case ("draft-note", "note.create") where Set(values.keys) == ["title", "body"]:
                draft = Draft(new: "notes", values: values)
            case ("draft-bookmark", "bookmark.create") where Set(values.keys) == ["title", "url"]:
                draft = Draft(new: "bookmarks", values: values)
            default: throw WorkspaceError.unavailable
            }
        }
        return try PluginPage(title: title, text: view["text"] as? String, fields: fields,
                              submit: (view["submit"] as? PluginObject).flatMap(button),
                              actions: (items + extras).compactMap(button), draft: draft, link: link,
                              folders: folders.compactMap(button), filters: filters.compactMap(button),
                              preview: view["preview"] as? Values ?? [:], scope: view["scope"] as? String,
                              webPath: view["webPath"] as? String)
    }
}
