import Foundation
import Testing
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem

private actor NoteModel: TextGeneration {
    private(set) var calls = 0
    private(set) var usedOnlyBody = true
    var offline = false

    func disconnect() { offline = true }

    func generate(_ text: String) throws -> String {
        calls += 1
        usedOnlyBody = usedOnlyBody && text.contains("正文材料") && !text.contains("私有")
        if offline { throw WorkspaceError.unavailable }
        return ##"{"summary":"整理后的摘要","keywords":["临时","计划","计划","#书架索引"]}"##
    }
}

@Test @MainActor func explicitNoteOrganizationIsAtomicAndKeepsPersonalMetadata() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let ai = NoteModel()
    let workspace = try Composition.assemble(Composition.builtins, file: file, ai: ai, embedding: nil)
    let body = "正文材料" + String(repeating: "甲", count: NoteOrganization.minimum - 4)
    var draft = try workspace.capture(body, kind: .notes)
    draft.values["title"] = "私有标题"
    draft.values["tags"] = "临时 私有分类"
    draft.values["summary"] = "私有摘要"
    let session = NoteEditSession(draft)
    let saved = try #require(await session.save(in: workspace, organize: true))
    #expect(await ai.usedOnlyBody)
    #expect(saved.revision == 1)
    #expect(saved.tags == ["临时", "私有分类"])
    #expect(saved.noteTags == ["临时", "私有分类", "计划", "书架索引"])
    #expect(saved.values["body"] == body)
    #expect(saved.values["summary"] == "私有摘要")
    #expect(saved.values["insight"] == "整理后的摘要")
    #expect(Route(feature: saved.id.feature, noteTag: "计划").filtered([saved]) == [saved])
    session.accept(saved)
    session.draft.values["tags"] = "临时 私有分类 新标签"
    let retagged = try #require(await session.save(in: workspace))
    #expect(retagged.values["insight"] == saved.values["insight"])
    #expect(await ai.calls == 1)
    session.accept(retagged)
    session.draft.values["body"] = body + "修改"
    let updated = try #require(await session.save(in: workspace, organize: true))
    #expect(updated.revision == 3 && updated.values["insight"] == "整理后的摘要")
    #expect(await ai.calls == 2)
    let restarted = try Composition.assemble(Composition.builtins, file: file, embedding: nil)
    #expect(try await restarted.search("书架索引").map(\.id) == [saved.id])
    let archive = try #require(restarted.noteArchive)
    #expect(try await archive.revisions(for: saved.id, before: 4, limit: 5).map(\.revision) == [2, 1])

    let stale = NoteEditSession(Draft(editing: retagged))
    stale.draft.values["body"] = body + "并发"
    #expect(await stale.save(in: workspace) == nil)
    #expect(stale.conflicted && stale.draft.values["body"] == body + "并发")
    #expect(try await restarted.search("并发").isEmpty)
    session.accept(updated)
    await ai.disconnect()
    session.draft.values["body"] = body + "离线"
    let offline = try #require(await session.save(in: workspace, organize: true))
    #expect(offline.values["body"] == body + "离线")
    #expect(offline.values["insight"] == nil && offline.values["insightTags"] == nil)
    #expect(offline.tags == updated.tags && offline.values["summary"] == "私有摘要")
    #expect(try await restarted.search("书架索引").isEmpty)
    let restore = NoteEditSession(try offline.restoring(saved), restoredFrom: 1, current: offline)
    let restored = try #require(await restore.save(in: workspace))
    #expect(restored.values == saved.values)
    #expect(await ai.calls == 3)
}

@Test @MainActor func quickNoteKeepsManualTagsAndRespectsOrganizationChoice() async throws {
    let ai = NoteModel()
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: ai, embedding: nil)
    var input = QuickCaptureInput(text: "临时记录" + String(repeating: " ", count: 350), selection: .notes, tags: "#临时，私有")
    input.organizeNote = true
    let short = try await input.save(in: workspace)
    #expect(short.tags == ["临时", "私有"] && short.values["insight"] == nil)
    input.text = String(repeating: "正文材料", count: 100)
    #expect(!input.organizeNote)
    _ = try await input.save(in: workspace)
    _ = try await workspace.save(workspace.capture(input.text, kind: .notes))
    #expect(await ai.calls == 0)
    input.organizeNote = true
    let long = try await input.save(in: workspace)
    #expect(await ai.calls == 1)
    #expect(long.tags == short.tags && long.noteTags.contains("书架索引"))
    #expect(await ai.usedOnlyBody)
}

@Test @MainActor func ordinaryNoteSavesNeverRequestAnalysis() async throws {
    let ai = NoteModel()
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: ai, embedding: nil)
    let body = String(repeating: "正文材料", count: 100)
    let session = NoteEditSession(try workspace.capture(body, kind: .notes))
    let first = try #require(await session.save(in: workspace))
    #expect(first.values["insight"] == nil)
    session.accept(first)
    session.draft.values["body"] = body + "追加"
    let second = try #require(await session.save(in: workspace))
    #expect(second.values["insight"] == nil)
    #expect(await ai.calls == 0)
    var quick = QuickCaptureInput(text: body, selection: .notes)
    quick.organizeNote = true
    quick.selection = .tasks
    quick.selection = .notes
    _ = try await quick.save(in: workspace)
    #expect(await ai.calls == 0)
}
