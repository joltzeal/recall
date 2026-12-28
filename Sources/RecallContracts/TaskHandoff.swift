import Foundation

public protocol TaskHandoff: RecordReader {
    func authorizeCompletion(of task: WorkspaceRecord) async throws -> URL
    func revokeCompletion(of task: WorkspaceRecord) async throws
    func complete(using url: URL) async throws -> WorkspaceRecord
}

public extension Workspace {
    var handoff: (any TaskHandoff)? { feature(.tasks)?.reader as? any TaskHandoff }
}
