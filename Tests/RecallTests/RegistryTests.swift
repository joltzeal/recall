import Foundation
import RecallContracts
import RecallPlatform
import RecallComposition
import RecallProjects
import Testing

private struct Empty: RecordReader {
    func list(query: String) async throws -> [WorkspaceRecord] { [] }
}

private func module(_ id: FeatureID, requires: [FeatureID] = []) -> Module {
    Module(id: id, dependencies: requires) { services in
        #expect(Set(services.readers.keys) == Set(requires))
        return Feature(id: id, title: id.value, symbol: .folder, reader: Empty())
    }
}

@Test func dependenciesResolvedBeforeNavigation() throws {
    let modules = [module("today", requires: ["projects"]), Projects.module]
    let workspace = try Composition.assemble(modules, file: nil)
    #expect(workspace.features.map(\.id) == ["today", "projects"])
}

@Test func invalidCompositionFails() {
    let a = module("a", requires: ["b"])
    let b = module("b", requires: ["a"])
    for modules in [[a], [a,b], [b,b], [module("")], [module("a.b")]] {
        #expect(throws: WorkspaceError.self) { try Composition.assemble(modules, file: nil) }
    }
    let broken = Module(id: "other") { _ in
        Feature(id: "invalid", title: "", symbol: .task, reader: Empty())
    }
    #expect(throws: WorkspaceError.self) { try Composition.assemble([broken], file: nil) }
}

@Test func writerValidation() async throws {
    let workspace = try Composition.assemble([Projects.module, module("read-only")], file: nil)
    for id: FeatureID in ["read-only", "unavailable", "projects"] {
        await #expect(throws: WorkspaceError.self) {
            try await workspace.save(Draft(new: id, values: ["name": "  "]))
        }
    }
}

@Test func aiNeedsModel() {
    #expect(throws: WorkspaceError.self) { try Magpie(model: " ") }
}
