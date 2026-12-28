import Testing
import RecallComposition

@Test func liveComposition() throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    #expect(workspace["projects"] != nil)
}
