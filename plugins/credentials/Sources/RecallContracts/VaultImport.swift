import Foundation

public struct VaultImport: Sendable {
    public enum Choice: String, CaseIterable, Sendable {
        case skip = "保留原值", replace = "替换", copy = "另存", add = "新增", ignore = "跳过"
    }

    public struct Row: Identifiable, Sendable {
        public let field: CredentialField
        public let matches: [UUID]
        public var choice: Choice
        public var id: UUID { field.id }
        public var choices: [Choice] {
            switch matches.count {
            case 0: [.add, .ignore]
            case 1: [.skip, .replace, .copy]
            default: [.skip, .copy]
            }
        }
    }

    public var rows: [Row]
    private let projects: Set<UUID>
    private let environment: String

    public init(fields: [CredentialField], items: [Credential], projects: Set<UUID>, environment: String) {
        self.projects = projects
        self.environment = environment.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = self.environment
        var ownersByName = [String: [UUID]]()
        for item in items where item.environment == scope {
            guard item.projects == projects || !item.projects.isDisjoint(with: projects) else { continue }
            for field in item.fields where !field.variable.isEmpty {
                ownersByName[field.variable, default: []].append(item.id)
            }
        }
        rows = fields.map { field in
            let owners = ownersByName[field.variable] ?? []
            return Row(field: field, matches: owners, choice: owners.isEmpty ? .add : .skip)
        }
    }

    public func changes(in items: [Credential], group: String) throws -> [Credential] {
        var updates = [UUID: Credential]()
        let originals = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        var added = [CredentialField]()
        for row in rows {
            switch row.choice {
            case .ignore, .skip: continue
            case .add, .copy:
                added.append(row.field)
            case .replace:
                guard row.matches.count == 1, let id = row.matches.first,
                      var entry = updates[id] ?? originals[id],
                      let index = entry.fields.firstIndex(where: { $0.variable == row.field.variable }) else {
                    throw WorkspaceError.conflict
                }
                entry.fields[index].value = row.field.value
                entry.fields[index].kind = .secret
                entry.modified = Date()
                updates[id] = entry
            }
        }
        var result = Array(updates.values)
        let title = group.trimmingCharacters(in: .whitespacesAndNewlines)
        if !added.isEmpty {
            let groups = title.isEmpty ? added.map { [$0] } : [added]
            for fields in groups {
                var item = Credential(kind: .environment, projects: projects)
                item.name = title.isEmpty ? fields[0].variable : title
                item.fields = fields
                item.environment = environment
                result.append(item)
            }
        }
        guard !result.isEmpty else { throw WorkspaceError.invalid(L10n.text("请选择需要导入的变量。")) }
        return result
    }
}
