import Foundation
import GRDB
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem
import Testing

@MainActor @Test func collectionImportKeepsBatchWhenStacksChangeAndUndo() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "trial.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file, embedding: nil)
    let model = Workbench(workspace)
    model.select(try #require(workspace.feature(.bookmarks)), grouped: false)
    model.route.collectionFilters.folder = "插画/构图"
    let importer = model.collectionImporter
    importer.submit((1...100).map { CollectionInput.text("海报草稿 \($0)") }, model: model)
    while importer.pending > 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(importer.failed.isEmpty)
    let rows = try await workspace.list("bookmarks", query: "")
    #expect(rows.count == 100)
    #expect(Set(rows.compactMap { $0.values["batchID"] }).count == 1)
    #expect(rows.allSatisfy { $0.value("collectionFolder") == "插画/构图" })
    let groups = CollectionGroup.make(rows, all: rows)
    let group = try #require(groups.first)
    #expect(group.members.count == 100)
    #expect(group.cover.value("body") == "海报草稿 1")
    #expect(groups.count == 1 && group.stackID != nil)
    #expect(group.countLabel == L10n.text("共 %@ 项", "100"))
    let partial = try #require(CollectionGroup.make([group.members[2]], all: rows).first)
    #expect(partial.partial && partial.total == 100)
    #expect(partial.countLabel == L10n.text("命中 %@ / %@ 项", "1", "100") && partial.stackID == group.stackID)
    #expect(partial.cover == group.members[2])
    let edits = CollectionChange.rating(5).drafts(partial.members)
    try await model.applyCollectionEdits(edits)
    let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: nil)
    let stored = try await reopened.list("bookmarks", query: "")
    let reloaded = try #require(CollectionGroup.make(stored, all: stored).first)
    #expect(reloaded.members.count == 100)
    #expect(reloaded.members.filter { $0.value("rating") == "5" }.map(\.id) == [partial.id])
    model.undoCollectionEdit()
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.collectionUndo.isEmpty)
    let updated = try await workspace.list("bookmarks", query: "")
    #expect(updated.allSatisfy { $0.values["rating"] == nil })
    let second = try await workspace.save(workspace.collectionDraft(.text("另一张")))
    let combined = try await model.updateStack([second] + updated, name: "海报配色")
    #expect(combined.first?.id == second.id)
    #expect(combined.last?.value("batchID") == group.cover.value("batchID"))
    #expect(try await workspace.collaborationSources(matching: "海报配色").isEmpty == false)
    let remaining = try await model.updateStack(combined, name: "装帧", removing: [second.id])
    #expect(remaining.count == 100)
    #expect(try await workspace.collectionReader?.records(keys: [second.id.key]).first?.values["stackID"] == nil)
}

@MainActor @Test func collectionFolderDropsPreserveStacksAndSupportRenameUndoAndConflicts() async throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: file) }
    let db = file.appending(path: "library.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: db, embedding: nil)
    let model = Workbench(workspace)
    let first = try await workspace.save(workspace.collectionDraft(.text("茶杯")))
    let second = try await workspace.save(workspace.collectionDraft(.text("茶壶")))
    let third = try await workspace.save(workspace.collectionDraft(.text("茶盘")))
    let extra = try await workspace.save(workspace.collectionDraft(.text("木勺")))
    let base = L10n.text("新建文件夹")
    let old = try await model.applyCollectionEdits(CollectionChange.folder(base + "/草稿").drafts([extra]))
    #expect(try CollectionFolder.newPath(parent: base, name: " 新样式 ", all: old) == base + "/新样式")
    #expect(try CollectionFolder.newPath(parent: "", name: "草稿", all: old) == "草稿")
    for invalid in [" ", "样式/蓝色", " 草稿 "] {
        #expect(throws: WorkspaceError.self) {
            try CollectionFolder.newPath(parent: base, name: invalid, all: old)
        }
    }
    let stack = try await model.updateStack([first, second], name: "陶瓷")
    let rows = [third] + stack + old
    let groups = CollectionGroup.make(rows, all: rows, browsing: "")
    let target = try #require(groups.first)
    let path = CollectionFolder.destination(for: target, all: rows)
    #expect(path == base + " 2")
    #expect(CollectionFolder.drop([third], onto: target, path: path).isEmpty)
    let drafts = CollectionFolder.drop([third] + stack, onto: target, path: path)
    #expect(drafts.count == 3)
    let saved = try await model.applyCollectionEdits(drafts)
    let folder = try #require(CollectionGroup.make(saved, all: saved, browsing: "").first)
    #expect(folder.folder == path && folder.total == 3 && !folder.stacked)
    let inside = CollectionGroup.make(saved, all: saved, browsing: path)
    #expect(inside.count == 2 && inside.last?.stackID == stack.first?.values["stackID"])
    #expect(inside.last?.title == "陶瓷")
    #expect(throws: WorkspaceError.self) {
        try CollectionFolder.rename(folder, to: base, all: saved + old)
    }
    let rename = try CollectionFolder.rename(folder, to: " 茶具参考 ", all: saved + old)
    let renamed = try await model.applyCollectionEdits(rename)
    let reopened = try Composition.assemble(Composition.builtins, file: db, embedding: nil)
    let found = try await reopened.collaborationSources(matching: "茶具参考")
    #expect(found.count == 3)
    let existing = try #require(CollectionGroup.make(renamed, all: renamed, browsing: "").first)
    let destination = CollectionFolder.destination(for: existing, all: renamed)
    #expect(destination == "茶具参考")
    let add = CollectionFolder.drop(old, onto: existing, path: destination)
    #expect(add.map(\.id) == [extra.id])
    try await model.applyCollectionEdits(add)
    model.undoCollectionEdit()
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    let restored = try await workspace.list("bookmarks", query: "")
    #expect(restored.first { $0.id == extra.id }?.value("collectionFolder") == base + "/草稿")
    let current = try #require(CollectionGroup.make(renamed, all: restored, browsing: destination).first)
    let stale = CollectionFolder.drop(old, onto: current, path: "另一个文件夹")
    await #expect(throws: WorkspaceError.conflict) { try await model.applyCollectionEdits(stale) }
    #expect(try await workspace.list("bookmarks", query: "") == restored)
    let nested = try #require(CollectionGroup.make(old, all: restored, browsing: "").first)
    let changed = try CollectionFolder.rename(nested, to: "其他", all: restored)
    #expect(changed.first?.values["collectionFolder"] == "其他/草稿")
}

@Test func collectionFolderShelfFitsAndLiftsOneToThreeCovers() {
    for (available, expected) in [(160, 1), (450, 2), (680, 3), (845, 4)] {
        let layout = CollectionFolderLayout(available: CGFloat(available))
        #expect(layout.columns == expected)
        let gaps = CGFloat(expected - 1) * ControlMetrics.collectionCardGap
        #expect(layout.width * CGFloat(expected) + gaps <= CGFloat(available) + 0.001)
    }
    for count in 1...3 {
        let rest = (0..<count).map { CollectionFolderLayout.thumbnail(at: $0, count: count, raised: false) }
        for index in rest.indices {
            let lifted = CollectionFolderLayout.thumbnail(at: index, count: count, raised: true)
            #expect(lifted.y < rest[index].y)
            #expect(lifted.x == rest[index].x)
        }
        if count == 2 {
            #expect(rest[0].x < 0.5 && rest[1].x > 0.5)
        } else {
            #expect(rest.last?.x == 0.5)
        }
    }
}

@Test func mosaicFitsPortraitLandscapeAndPartialMatches() {
    let size = CGSize(width: 232, height: 200)
    let portrait = CollectionMosaicLayout(aspects: [0.5, 0.6])
    let landscape = CollectionMosaicLayout(aspects: [1.8, 1.6])
    #expect(portrait.cardAspect != landscape.cardAspect)
    #expect(portrait.frames(in: size).allSatisfy { $0.height == size.height })
    #expect(landscape.frames(in: size).allSatisfy { $0.width == size.width })
    let single = CollectionMosaicLayout(aspects: [0.2])
    #expect(single.frames(in: size) == [CGRect(origin: .zero, size: size)])
    for ratios: [CGFloat] in [[0.45, 0.45, 0.45], [1.8, 1.8, 1.8], [0.1, 4, 1], [0, .nan, .infinity]] {
        let layout = CollectionMosaicLayout(aspects: ratios)
        let frames = layout.frames(in: size)
        #expect(frames.count == 3)
        for (index, frame) in frames.enumerated() {
            #expect(frame.width > 0 && frame.height > 0)
            #expect(frame.maxX <= size.width + 0.001 && frame.maxY <= size.height + 0.001)
            #expect(frames.prefix(index).allSatisfy { !$0.intersects(frame) })
        }
    }
}

@MainActor @Test func coverTagsApplyOnlyDeltasToMatchesAndUndoTogether() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let model = Workbench(workspace)
    var rows = [WorkspaceRecord]()
    for (index, tags) in ["海报 竖版", "海报 横版", "海报 参考"].enumerated() {
        var draft = try await workspace.collectionDraft(.text(["JPEG", "PDF", "SVG"][index]))
        draft.values["tags"] = tags
        draft.values["stackID"] = "test"
        draft.values["stackOrder"] = String(index)
        rows.append(try await workspace.save(draft))
    }
    let group = try #require(CollectionGroup.make(Array(rows.prefix(2)), all: rows).first)
    let selection = CollectionTagSelection(group.members)
    #expect(selection.counts["海报"] == 2)
    #expect(selection.counts["jpeg"] == 1)
    #expect(selection.drafts(input: "海报", removing: []).isEmpty)
    #expect(selection.drafts(input: "", removing: ["jpeg"]).map(\.id) == [rows[0].id])
    let drafts = selection.drafts(input: "构图 #构图", removing: ["海报", "jpeg"])
    let updated = try await model.applyCollectionEdits(drafts)
    #expect(updated[0].collectionTags == ["竖版", "构图"])
    #expect(updated[1].collectionTags == ["横版", "构图", "PDF"])
    #expect(!updated[1].value("excludedTags").lowercased().contains("jpeg"))
    #expect(try await workspace.list("bookmarks", query: "构图").count == 2)
    model.undoCollectionEdit()
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    let restored = try await workspace.list("bookmarks", query: "")
    for original in rows {
        #expect(restored.first { $0.id == original.id }?.collectionTags == original.collectionTags)
    }
}

@Test func collectionOrganizeConflictRollsBackEveryIndexAndChange() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let a = try await workspace.save(workspace.collectionDraft(.text("第一份")))
    let b = try await workspace.save(workspace.collectionDraft(.text("第二份")))
    let stale = CollectionChange.tags("构图", remove: false).drafts([a, b])
    _ = try await workspace.organizeCollection(CollectionChange.folder("设计 / 样本").drafts([b]))
    await #expect(throws: WorkspaceError.conflict) { try await workspace.organizeCollection(stale) }
    #expect(try await workspace.collaborationSources(matching: "构图").isEmpty)
    let reader = try #require(workspace.collectionReader)
    #expect(try await reader.records(keys: [a.id.key]).first?.revision == a.revision)
    #expect(try await reader.records(keys: [b.id.key]).first?.values["collectionFolder"] == "设计/样本")
    let tagged = try await workspace.organizeCollection([stale[0]])
    #expect(tagged.first?.collectionTags.contains("构图") == true)
    let cleaned = try await workspace.organizeCollection(CollectionChange.tags("构图", remove: true).drafts(tagged))
    #expect(cleaned.first?.collectionTags.contains("构图") == false)
    var disallowed = Draft(editing: cleaned[0])
    disallowed.values["body"] = "改写正文"
    await #expect(throws: WorkspaceError.self) { try await workspace.organizeCollection([disallowed]) }
}

@Test func collectionSharesVerifiedOriginalAcrossTrashAndExport() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "shared.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file, embedding: nil)
    let bytes = Data(repeating: 0, count: 1_100_000) + Data([7])
    let a = try await workspace.save(workspace.collectionDraft(.data(bytes, name: "原件.bin")))
    let b = try await workspace.save(workspace.collectionDraft(.data(bytes, name: "副本.bin")))
    #expect(a.id != b.id)
    let queue = try DatabaseQueue(path: file.path)
    #expect(try await queue.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM bookmarks_originals") } == 2)
    var mismatch = try await workspace.collectionDraft(.data(Data([1]), name: "其他.bin"))
    mismatch.values["assetHash"] = a.values["assetHash"]
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(mismatch) }
    #expect(try await workspace.list("bookmarks", query: "").count == 2)
    try await workspace.moveToTrash([a])
    let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: nil)
    let reader = try #require(reopened.collectionReader)
    #expect(try await CollectionExport.write([b], reader: reader, to: folder) == 1)
    let dirs = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    let export = try #require(dirs.first { $0.lastPathComponent.hasPrefix("Recall-") })
    #expect(try Data(contentsOf: export.appending(path: "副本.bin")) == bytes)
    // Records created before shared attachments had only the original chunks.
    _ = try await reopened.restoreFromTrash(reopened.trashContents())
    try await queue.write { db in
        try db.execute(sql: "DELETE FROM bookmarks_file_links WHERE record = ?", arguments: [a.id.key.uuidString])
    }
    let destination = folder.appending(path: "legacy.bin")
    try await reader.export(a.id, to: destination)
    #expect(try Data(contentsOf: destination) == bytes)
}
