import Foundation

package struct ProjectProperty: Codable, Equatable, Identifiable, Sendable {
    package enum Kind: String, Codable, CaseIterable, Sendable {
        case text = "文本", number = "数字", date = "日期", option = "单选", choices = "多选"
        case flag = "布尔", url = "网址", file = "文件或目录", project = "关联项目"
    }

    package var id = UUID()
    package var name = ""
    package var value = ""
    package var kind = Kind.text
    package static let manualSource = "手动"
    package var source: String
    package var options: String?

    package init(name: String = "", value: String = "", kind: Kind = .text, source: String = Self.manualSource) {
        self.name = name
        self.value = value
        self.kind = kind
        self.source = source
    }

    package var localOnly: Bool { kind == .file || kind == .project }

    package static func selections(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.components(separatedBy: CharacterSet(charactersIn: "、，,\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    package func validate() throws {
        let valid: Bool
        switch kind {
        case .number: valid = Double(value)?.isFinite == true
        case .date: valid = LocalDay.date(value) != nil
        case .flag: valid = ["是", "否"].contains(value)
        case .url:
            let url = URL(string: value)
            valid = ["http", "https"].contains(url?.scheme?.lowercased()) && url?.host?.isEmpty == false
        case .project: valid = UUID(uuidString: value) != nil
        case .file: valid = value.hasPrefix("/") || value.hasPrefix("~/")
        case .option, .choices:
            let available = Self.selections(options ?? value)
            let selected = Self.selections(value)
            valid = !selected.isEmpty && available.count <= 64 && (options?.count ?? 0) <= 2048
                && Set(selected).isSubset(of: available) && (kind == .choices || available.contains(value))
        case .text: valid = true
        }
        guard valid, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.count <= 64, value.count <= 1024, source.count <= 64 else {
            throw WorkspaceError.invalid(L10n.text("请检查属性「%@」的名称和%@值。", "\(name.prefix(64))", "\(kind.rawValue)"))
        }
    }
}

package extension Dictionary where Key == String, Value == String {
    var projectProperties: [ProjectProperty] {
        get { webDecoded("projectProperties") ?? [] }
        set { try? webEncode("projectProperties", newValue) }
    }

    var additionalRoots: [String] {
        get { webDecoded("additionalRoots") ?? [] }
        set { try? webEncode("additionalRoots", newValue) }
    }

    var projectRoots: [String] {
        ([self["path"] ?? ""] + additionalRoots).filter { !$0.isEmpty }
    }

    var projectSources: Self {
        get { webDecoded("projectSources") ?? [:] }
        set { try? webEncode("projectSources", newValue) }
    }

    var projectTopics: String {
        let standard = ["projectKind", "aliases", "tags", "summary"].compactMap { self[$0] }
        let properties = projectProperties.filter { !$0.localOnly }.map { $0.name + " " + $0.value }
        return (standard + properties).joined(separator: "\n")
    }

    func validatedProfile() throws -> Self {
        let fields: Set<String> = ["projectKind", "summary", "tags", "aliases", "projectProperties",
                                   "additionalRoots", "projectAccess", "projectSources"]
        let profile = filter { fields.contains($0.key) && !$0.value.isEmpty }
        guard profile.values.reduce(0, { $0 + $1.utf8.count }) <= 131072 else {
            throw WorkspaceError.invalid(L10n.text("项目属性过长，请精简后保存。"))
        }
        let decoder = JSONDecoder()
        if let raw = profile["additionalRoots"] { _ = try decoder.decode([String].self, from: Data(raw.utf8)) }
        if let raw = profile["projectSources"] { _ = try decoder.decode(Self.self, from: Data(raw.utf8)) }
        if let raw = profile["projectProperties"] {
            let items = try decoder.decode([ProjectProperty].self, from: Data(raw.utf8))
            let names = items.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            guard Set(names).count == items.count, Set(items.map(\.id)).count == items.count else {
                throw WorkspaceError.invalid(L10n.text("项目属性重复，请修改属性名。"))
            }
            for item in items { try item.validate() }
        }
        return profile
    }
}

package enum ProjectLocation {
    package static func canonical(_ path: String) -> String? {
        guard !path.isEmpty, !path.utf8.contains(0) else { return nil }
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
    }

    package static func roots(_ values: Values) throws -> Set<String> {
        let paths = values.projectRoots
        let result = Set(paths.compactMap(canonical))
        guard result.count == paths.count, !values.additionalRoots.contains("") else {
            throw WorkspaceError.invalid(L10n.text("请选择有效的本地目录，并移除重复路径。"))
        }
        return result
    }

    // Resolve the innermost registered root before checking its sharing preference.
    package static func match(_ path: String, in projects: [WorkspaceRecord], exact: Bool = false) throws -> WorkspaceRecord? {
        guard let target = canonical(path) else { throw WorkspaceError.invalid(L10n.text("请选择本地文件夹。")) }
        var matches = [RecordID: WorkspaceRecord]()
        var longest = 0
        for project in projects {
            for root in project.values.projectRoots.compactMap(canonical) {
                guard root == target || (!exact && target.hasPrefix(root == "/" ? "/" : root + "/")),
                      root.count >= longest else { continue }
                if root.count > longest {
                    matches.removeAll()
                    longest = root.count
                }
                matches[project.id] = project
            }
        }
        guard matches.count <= 1 else { throw WorkspaceError.invalid(L10n.text("多个旧项目使用此目录，请先重新关联。")) }
        return matches.values.first
    }
}

package extension Workspace {
    func projectForImport(_ directory: URL) async throws -> WorkspaceRecord? {
        guard directory.isFileURL, let path = ProjectLocation.canonical(directory.path),
              (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
            throw WorkspaceError.invalid(L10n.text("请拖入一个本地文件夹。"))
        }
        return try await project(at: path, exact: true)
    }

    func project(at path: String, exact: Bool = false) async throws -> WorkspaceRecord? {
        guard let owner = feature(.projects) else { throw WorkspaceError.unavailable }
        return try ProjectLocation.match(path, in: await owner.reader.list(query: ""), exact: exact)
    }
}

package struct ProjectProposal: Identifiable, Sendable {
    package let id: String
    package let title: String
    package let value: String
    package let previous: String?
    package let property: ProjectProperty?

    private struct Response: Decodable {
        struct Attribute: Decodable {
            let name: String
            let value: String
            let kind: String?
        }
        let summary: String?
        let kind: String?
        let goal: String?
        let tags: [String]?
        let aliases: [String]?
        let properties: [Attribute]?
    }

    package static func decode(_ text: String, current: Values, source: String) throws -> [Self] {
        let bad = WorkspaceError.invalid(L10n.text("未获得可用的项目属性，请调整材料后重试。"))
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let result = try? JSONDecoder().decode(Response.self, from: Data(text[start...end].utf8)) else { throw bad }
        let fields = [
            ("summary", L10n.text("摘要"), result.summary), ("projectKind", L10n.text("类型"), result.kind), ("goal", L10n.text("目标"), result.goal),
            ("tags", L10n.text("标签"), result.tags?.joined(separator: " ")), ("aliases", L10n.text("别名"), result.aliases?.joined(separator: "、"))
        ]
        var options = [Self]()
        for (key, title, candidate) in fields {
            guard let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                  value.count <= 2048, value != current[key] else { continue }
            options.append(Self(id: key, title: title, value: value, previous: current[key], property: nil))
        }
        var seen = Set<String>()
        let existing = current.projectProperties
        for attribute in (result.properties ?? []).prefix(32) {
            let name = attribute.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let kind = ProjectProperty.Kind(rawValue: attribute.kind ?? "") ?? .text
            var item = ProjectProperty(name: name, value: attribute.value, kind: kind, source: source)
            guard !item.localOnly, (try? item.validate()) != nil, seen.insert(name.lowercased()).inserted else { continue }
            let old = existing.first { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name.lowercased() }
            guard old?.value != item.value, old?.localOnly != true else { continue }
            if let old {
                item.id = old.id
                if old.kind == kind, let options = old.options {
                    item.options = options
                    guard (try? item.validate()) != nil else { continue }
                }
            }
            options.append(Self(id: item.id.uuidString, title: name, value: item.value, previous: old?.value, property: item))
        }
        guard !options.isEmpty else { throw bad }
        return options
    }

    package func adopt(in values: inout Values, source: String) {
        if let property {
            var items = values.projectProperties
            if let index = items.firstIndex(where: { $0.id == property.id }) {
                items[index] = property
            } else { items.append(property) }
            values.projectProperties = items
        } else {
            values[id] = value
            values.projectSources[id] = source
        }
    }
}

package extension Notification.Name {
    static let recallProjectReported = Notification.Name("Recall.project.reported")
}
