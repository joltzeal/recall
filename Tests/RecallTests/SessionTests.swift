import Foundation
import Testing
import RecallContracts
import RecallComposition
import RecallProjects
@testable import RecallShell

@Test @MainActor func startupFailureCanRetry() async throws {
    let session = Session()
    await session.load { throw WorkspaceError.unavailable }
    #expect(session.failure != nil)
    #expect(session.workspace == nil)
    #expect(!session.loading)
    await session.load { try Composition.assemble([Projects.module], file: nil) }
    #expect(session.failure == nil)
    #expect(session.workspace?["projects"] != nil)
    await session.load { throw WorkspaceError.conflict }
    #expect(session.failure == nil)
}

@Test func cancellationStopsSearch() async throws {
    let workspace = try Composition.assemble([Projects.module], file: nil)
    let search = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await workspace.list("projects", query: "cancel")
    }
    await #expect(throws: CancellationError.self) { try await search.value }
}

@Test func metadataEditsPreserveHistory() async throws {
    let workspace = try Composition.assemble([Projects.module], file: nil)
    let draft = Draft(new: "projects", values: ["name": "One", "last": "已处理", "next": "继续"])
    let first = try await workspace.save(draft)
    var edit = Draft(editing: first)
    edit.values["document"] = "多行\n文档"
    let changed = try await workspace.save(edit)
    #expect(changed.values["last"] == "已处理")
    #expect(changed.values["next"] == "继续")
    #expect(changed.values["document"] == "多行\n文档")
}
