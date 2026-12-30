import Foundation
import RecallContracts
import RecallPlatform

/// A single execution owns its resources, process handles and file references.
struct ToolSession {
    let work: Assignment
    let service: AssistantService
    let processes = AssistantProcesses()
    let resources: ResourceReader
    private let readers: [AssistantFunction]
    private var references: [String: BotFile]

    init(work: Assignment, service: AssistantService) {
        self.work = work
        self.service = service
        resources = ResourceReader(run: work.run, workspace: service.workspace)
        readers = (service.lookups + resources.tools).map(AssistantFunction.observation)
        var files = [String: BotFile]()
        if work.run.localFolder == nil {
            for run in work.history where !run.remote && !run.automatic && !run.sharesNames && !run.sharesText {
                for tool in run.toolCards {
                    for file in tool.files ?? [] { files[file.id] = file }
                }
            }
        }
        references = files
    }

    var functions: [AssistantFunction] {
        (service.enabledFunctions + readers).filter(ToolRegistry(run: work.run).permits)
    }

    func parse(_ calls: [ModelCall], available: [AssistantFunction]) throws -> [ToolInvocation] {
        try calls.map { call in
            guard let function = available.first(where: { $0.rawValue == call.name }) else {
                throw WorkspaceError.invalid(L10n.text("模型请求了不可用的工具，请检查本次授权。"))
            }
            return try function.parse(call)
        }
    }

    mutating func execute(_ invocation: ToolInvocation, previous: [BotTool],
                          progress: @escaping @Sendable (String) async -> Void) async throws -> BotTool {
        let action = invocation.action
        if let read = invocation.read {
            var item = BotTool(action)
            item.receipt = try await read()
            item.state = .completed
            return item
        }
        let item = try await service.prepareTool(action, run: work.run, references: references, proposals: previous,
                                                 processes: processes, progress: progress)
        if case .trash = action, let target = item.files?.first,
           previous.contains(where: { $0.state == .pending && $0.files?.first?.url == target.url }) {
            throw WorkspaceError.invalid(L10n.text("该对象已有操作等待确认。"))
        }
        if case .file(let op, _) = action, work.run.executionMode == .create, op.creates {
            return try await service.store.create(item, work: work)
        }
        for file in item.files ?? [] { references[file.id] = file }
        return item
    }
}
