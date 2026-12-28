import Foundation
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem
import Testing

@MainActor @Test func collectionAnnotationBelongsToOneMemberAndRemainsSearchableAfterRestart() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "trial.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file, embedding: nil)
    let model = Workbench(workspace)
    let bytes = Data([0, 1, 2, 3])
    var draft = try await workspace.collectionDraft(.data(bytes, name: "原稿.v1.bin"))
    draft.values["title"] = "定稿"
    draft.values["thought"] = "校对"
    draft.values["tags"] = "春季"
    draft.values["stackID"] = "same"
    draft.values["batchDate"] = "1740000000"
    let item = try await workspace.save(draft)
    var other = try await workspace.collectionDraft(.text("第二项"))
    other.values["stackID"] = "same"
    let sibling = try await workspace.save(other)
    #expect(item.annotationDraft("  ") == nil)
    let note = try #require(item.annotationDraft("  复核装订线\n留白  "))
    let saved = try await model.applyCollectionEdits([note])
    let changed = try #require(saved.first)
    #expect(changed.filterDate == item.filterDate)
    #expect(changed.annotationDraft("复核装订线\n留白") == nil)
    let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: nil)
    let found = try await reopened.recall("装订线")
    #expect(found.records.map(\.id) == [item.id])
    #expect(found.reasons[item.id]?.hasPrefix(L10n.text("批注")) == true)
    let row = try #require(found.records.first)
    #expect(row.displayCollectionTitle == "原稿.v1.bin")
    #expect(row.title == "定稿" && row.tags == ["春季"] && row.value("thought") == "校对")
    #expect(row.value("annotation") == "复核装订线\n留白")
    #expect(try await reopened.list("bookmarks", query: "装订线").map(\.id) == [item.id])
    let target = folder.appending(path: "原稿.v1.bin")
    try await reopened.collectionReader?.export(row.id, to: target)
    #expect(try Data(contentsOf: target) == bytes)

    let stale = try #require(item.annotationDraft("过期批注"))
    let second = try #require(sibling.annotationDraft("意外写入"))
    await #expect(throws: WorkspaceError.conflict) {
        try await reopened.organizeCollection([second, stale])
    }
    #expect(try await reopened.list("bookmarks", query: "意外写入").isEmpty)
    let edit = try #require(row.annotationDraft("需要出血"))
    let result = try await reopened.organizeCollection([edit])
    #expect(try await reopened.recall("装订线").records.isEmpty)
    let clear = try #require(result.first?.annotationDraft("\n"))
    let cleared = try await reopened.organizeCollection([clear])
    #expect(cleared.first?.values["annotation"] == nil)
    #expect(try await reopened.recall("需要出血").records.isEmpty)
}
