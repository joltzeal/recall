import Foundation

/// Static actions in registration order.
public struct PluginCatalog: Sendable {
    public private(set) var tools = [CollaborationTool]()

    init() {}

    init(_ tools: [CollaborationTool]) throws {
        var seen = Set<String>()
        for tool in tools {
            guard !tool.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(tool.name).inserted, !tool.arguments.keys.contains(""),
                  tool.required.isSubset(of: tool.arguments.keys) else {
                throw WorkspaceError.invalidRegistration(tool.name)
            }
        }
        self.tools = tools
    }

    public subscript(name: String) -> CollaborationTool? {
        tools.first { $0.name == name }
    }

    public func excluding(_ disabled: Set<String>) -> Self {
        guard !disabled.isEmpty else { return self }
        var result = self
        result.tools.removeAll { disabled.contains($0.name) }
        return result
    }
}

extension Workspace {
    /// Route a tool proposal through the same editor regardless of how the action was invoked.
    public func pluginDraft(_ draft: Draft, context: WorkspaceRecord?) throws -> Draft {
        guard let owner = self[draft.id.feature], owner.writer != nil else { throw WorkspaceError.unavailable }
        var pending = draft
        if let context, pending.expectedRevision == nil, pending.values["projectID"] == nil,
           owner.fields.contains(where: { $0.kind == .project }) {
            let project = self[context.id.feature]?.layout == .projects ? context.id.key : context.projectID
            pending.values["projectID"] = project?.uuidString
        }
        return pending
    }
}
