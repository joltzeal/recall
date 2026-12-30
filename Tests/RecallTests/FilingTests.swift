import Foundation
import RecallComposition
@testable import RecallContracts
@testable import RecallDesignSystem
@testable import RecallPlatform
import Testing

private final class FilingDefaults: UserDefaults {
    private var value: Data?
    private let lock = NSLock()
    override func set(_ value: Any?, forKey key: String) { lock.withLock { self.value = value as? Data } }
    override func data(forKey key: String) -> Data? { lock.withLock { value } }
}

private actor FilingModel: TextGeneration, SemanticFolderJudging, FilingVision, LocalEmbedding {
    nonisolated let version = "test-v1"
    var vectors = 0
    var previews = 0
    var requests = 0
    var malformed = false
    var ambiguous = false
    func breakReplies(_ value: Bool) { malformed = value }
    func overlap() { ambiguous = true }

    func vector(for text: String) -> [Float]? {
        vectors += 1
        return text.contains("鸟") ? [1, 0] : [0, 1]
    }

    func describe(preview: Data, request: WritingRequest) -> String {
        previews += 1
        return String(decoding: preview, as: UTF8.self)
    }

    func generate(_ text: String) throws -> String {
        requests += 1
        #expect(!text.contains("禁止发送"))
        if malformed { return "invalid" }
        guard let last = text.split(separator: "\n").last,
              let input = try? JSONSerialization.jsonObject(with: Data(last.utf8)) as? [String: Any],
              let items = input["items"] as? [[String: Any]] else {
            return #"{"summary":"候鸟记录","topics":["迁徙"]}"#
        }
        var groups = [[String: Any]]()
        for (keyword, name) in [("鸟", "湿地观鸟"), ("糕", "甜品烘焙")] {
            let found = items.filter { ($0["text"] as? String)?.contains(keyword) == true }
            if !found.isEmpty {
                groups.append(["name": name, "detail": name, "items": found.compactMap { $0["index"] as? Int }])
            }
        }
        if ambiguous {
            groups.append(["name": "观鸟照片", "detail": "摄影", "items": Array(items.indices)])
        }
        let data = try JSONSerialization.data(withJSONObject: ["groups": groups])
        return String(decoding: data, as: UTF8.self)
    }

    func membership(topic: String, examples: [String], summaries: [String]) -> [Double] {
        #expect(!examples.contains { $0.contains("禁止发送") })
        #expect(summaries.count <= 8)
        return summaries.map { $0.contains("模糊") ? 0.72 : 0.96 }
    }

    func evaluate(_ input: DecisionInput) throws -> WebVerdict { throw WorkspaceError.unavailable }
    func decideFolders(_ input: FolderDecisionInput) throws -> [FolderDecision] {
        Issue.record("Unexpected legacy ranking")
        throw WorkspaceError.unavailable
    }
}

private func filingWorkspace(_ model: FilingModel, file: URL? = nil) throws -> Workspace {
    try Composition.assemble(Composition.builtins, file: file, ai: model, embedding: model,
                             providers: [], decision: model, collectionAI: CollectionAI(defaults: FilingDefaults()))
}

@discardableResult
private func addFiling(_ w: Workspace, _ text: String, path: String? = nil) async throws -> WorkspaceRecord {
    var draft = try await w.collectionDraft(.text(text))
    draft.values["collectionFolder"] = path
    return try await w.save(draft)
}

private func birdPlan(_ w: Workspace) async throws -> FilingPlan {
    for title in ["候鸟日记", "湿地水鸟", "飞鸟摄影"] { try await addFiling(w, title) }
    w.collectionAI.settings.analyzeFiles = true
    return try await w.intelligence.preview { _ in }
}

@Test func filingPreviewGroupsWithoutTagsCachesAndUndoesAfterRestart() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let db = directory.appending(path: "test.sqlite")
    let model = FilingModel()
    let workspace = try filingWorkspace(model, file: db)
    let plan = try await birdPlan(workspace)
    #expect(plan.selectedCount == 3)
    #expect(try await workspace.list("bookmarks", query: "").allSatisfy { $0.filingPath.isEmpty })
    _ = try await workspace.intelligence.preview { _ in }
    #expect(await model.vectors == 3)
    try await workspace.intelligence.apply(plan)
    let reopened = try filingWorkspace(model, file: db)
    let matches = try await reopened.list("bookmarks", query: "湿地观鸟")
    #expect(matches.count == 3)
    #expect(try await reopened.intelligence.filingState().folders["湿地观鸟"]?.generated == true)
    let run = try #require(try await reopened.intelligence.filingHistory().first)
    try await reopened.intelligence.undoFiling(run.id)
    #expect(try await reopened.list("bookmarks", query: "").allSatisfy { $0.filingPath.isEmpty })
    #expect(try await reopened.intelligence.filingHistory().first?.undone == true)
    await #expect(throws: WorkspaceError.conflict) { try await reopened.intelligence.undoFiling(run.id) }
}

@Test func filingLateEditRollsBackMetadataAndAllMoves() async throws {
    let w = try filingWorkspace(FilingModel())
    let plan = try await birdPlan(w)
    let last = try #require(plan.moves.last)
    var edit = Draft(editing: last.row)
    edit.values["body"] = "修订"
    _ = try await w.save(edit)
    await #expect(throws: WorkspaceError.conflict) { try await w.intelligence.apply(plan) }
    #expect(try await w.intelligence.filingHistory().isEmpty)
    #expect(try await w.intelligence.filingState().folders.isEmpty)
    #expect(try await w.list("bookmarks", query: "").allSatisfy { $0.filingPath.isEmpty })
}

@Test func filingSettingsKeepUnauthorizedContentLocalAndUncertainResultsPending() async throws {
    let model = FilingModel()
    let w = try filingWorkspace(model)
    try await addFiling(w, "禁止发送")
    let empty = try await w.intelligence.preview { _ in }
    #expect(empty.groups.isEmpty && empty.missing == 1)
    #expect(await model.requests == 0)
    let second = try filingWorkspace(model)
    await model.overlap()
    let ambiguous = try await birdPlan(second)
    #expect(ambiguous.selectedCount == 0)
    #expect(ambiguous.groups.flatMap(\.items).allSatisfy { $0.review })
    await model.breakReplies(true)
    await #expect(throws: WorkspaceError.self) { try await second.intelligence.preview { _ in } }
    #expect(try await second.intelligence.filingHistory().isEmpty)
}

@Test func filingAutomaticCreatesAppendsRespectsLockAndManualRemoval() async throws {
    let model = FilingModel()
    let w = try filingWorkspace(model)
    w.collectionAI.settings.analyzeFiles = true
    w.collectionAI.settings.filing.automatic = true
    for number in 0..<4 {
        try await addFiling(w, "水鸟\(number)")
        await w.intelligence.waitUntilIdle()
        let filed = try await w.list("bookmarks", query: "").filter { $0.filingPath == "湿地观鸟" }
        #expect(filed.count == (number < 2 ? 0 : number + 1))
    }
    let row = try #require(try await w.list("bookmarks", query: "").first)
    _ = try await w.organizeCollection(CollectionChange.folder("").drafts([row]))
    let state = try await w.intelligence.filingState()
    #expect(state.held.contains(row.id.key))
    #expect(state.folders["湿地观鸟"]?.excluded.contains(row.id.key) == true)
    try await w.intelligence.editFolder("湿地观鸟", locked: true, detail: "自然观察", version: state.version)
    try await addFiling(w, "鸟类手册")
    await w.intelligence.waitUntilIdle()
    let records = try await w.list("bookmarks", query: "")
    #expect(records.filter { $0.filingPath.isEmpty }.count == 2)
    #expect(try await w.intelligence.filingHistory().count == 2)
}

@Test func filingFoldersKeepIdentityOnRenameMergeAndDissolve() async throws {
    let w = try filingWorkspace(FilingModel())
    let plan = try await birdPlan(w)
    try await w.intelligence.apply(plan)
    let original = try await w.intelligence.filingState()
    let rows = try await w.list("bookmarks", query: "")
    let folder = try #require(CollectionGroup.make(rows, all: rows, browsing: "").first)
    _ = try await w.organizeCollection(CollectionFolder.rename(folder, to: "候鸟", all: rows))
    let renamed = try await w.intelligence.filingState()
    #expect(renamed.folders["候鸟"]?.id == original.folders["湿地观鸟"]?.id)
    try await addFiling(w, "风景", path: "摄影")
    await w.intelligence.waitUntilIdle()
    try await w.intelligence.relocateFolder("候鸟", to: "摄影", version: renamed.version)
    #expect(try await w.list("bookmarks", query: "").allSatisfy { $0.filingPath == "摄影" })
    let merged = try await w.intelligence.filingState()
    try await w.intelligence.relocateFolder("摄影", to: nil, version: merged.version)
    #expect(try await w.list("bookmarks", query: "").allSatisfy { $0.filingPath.isEmpty })
    let receipt = try #require(try await w.intelligence.filingHistory().first)
    try await w.intelligence.undoFiling(receipt.id)
    #expect(try await w.list("bookmarks", query: "").allSatisfy { $0.filingPath == "摄影" })
}

@Test func filingMixedMediaUsesContentAndReusesImageEvidenceAfterFiling() async throws {
    let model = FilingModel()
    let w = try filingWorkspace(model)
    func addImage(_ subject: String) async throws {
        var draft = Draft(new: "bookmarks", values: ["collectionKind": "image", "assetName": "sample.png"])
        draft.original = .bytes(Data(subject.utf8))
        draft.preview = CollectionPreview(data: Data(subject.utf8), aspect: 1)
        _ = try await w.save(draft)
    }
    try await addImage("水鸟的迁徙路线")
    try await addFiling(w, "观鸟笔记")
    var web = try w.quickDraft("https://example.org/wetland")
    web.values["sourceURL"] = web.values["url"]
    web.values["sourceDescription"] = "候鸟栖息地"
    web.values["thought"] = "禁止发送"
    web.values["tags"] = "禁止发送"
    _ = try await w.save(web)
    w.collectionAI.settings.analyzeFiles = true
    w.collectionAI.settings.filing.images = true
    let plan = try await w.intelligence.preview { _ in }
    #expect(plan.groups.map(\.name) == ["湿地观鸟"])
    #expect(plan.selectedCount == 3)
    try await w.intelligence.apply(plan)
    #expect(await model.previews == 1)
    try await addImage("历史蛋糕")
    w.collectionAI.settings.filing.automatic = true
    try await addImage("新水鸟照片")
    await w.intelligence.waitUntilIdle()
    #expect(await model.previews == 2)
    #expect(try await w.list("bookmarks", query: "").filter { $0.filingPath == "湿地观鸟" }.count == 4)
    _ = try await w.intelligence.preview { _ in }
    #expect(await model.previews == 3)
}

@Test func filingVisionKeepsImageStacksIntactAndRequiresExplicitSplits() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let db = directory.appending(path: "upgrade.sqlite")
    let model = FilingModel()
    let legacyModules = Composition.builtins.map { module in
        guard module.id == "bookmarks" else { return module }
        return Module(id: module.id, dependencies: module.dependencies,
                      migrations: module.migrations.filter { $0.name != "bookmarks.011" }, make: module.make)
    }
    let legacy = try Composition.assemble(legacyModules, file: db, embedding: nil, providers: [],
                                          collectionAI: CollectionAI(defaults: FilingDefaults()))
    for index in 0..<10 {
        let input = index < 6 ? "观鸟" : "蛋糕"
        var draft = Draft(new: "bookmarks", values: ["collectionKind": "image", "assetName": "sample.png",
                                                     "stackID": "album", "stackOrder": String(index)])
        draft.original = .bytes(Data(input.utf8))
        draft.preview = CollectionPreview(data: Data(input.utf8), aspect: 1)
        _ = try await legacy.save(draft)
    }
    let original = try await legacy.list("bookmarks", query: "")
    let w = try filingWorkspace(model, file: db)
    let rows = try await w.list("bookmarks", query: "")
    #expect(rows == original)
    #expect(CollectionGroup.make(rows, all: rows, browsing: "").first?.isImageAlbum == true)
    _ = try await w.intelligence.preview { _ in }
    #expect(await model.previews == 0)
    w.collectionAI.settings.filing.images = true
    var plan = try await w.intelligence.preview { _ in }
    #expect(await model.previews == 10)
    #expect(plan.groups.count == 2 && plan.selectedCount == 0)
    #expect(plan.groups.flatMap(\.items).allSatisfy { $0.split })
    let index = try #require(plan.groups.firstIndex { $0.name == "甜品烘焙" })
    for item in plan.groups[index].items.indices { plan.groups[index].items[item].selected = true }
    try await w.intelligence.apply(plan)
    let filed = try await w.list("bookmarks", query: "")
    #expect(filed.filter { $0.values["stackID"] == "album" }.count == 6)
    let receipt = try #require(try await w.intelligence.filingHistory().first)
    try await w.intelligence.undoFiling(receipt.id)
    let restored = try await w.list("bookmarks", query: "")
    #expect(restored.allSatisfy { $0.values["stackID"] == "album" })
    #expect(Set(restored.compactMap { $0.values["stackOrder"] }).count == 10)
}

@Test func filingRechecksStackSizeBeforeCommitting() async throws {
    let w = try filingWorkspace(FilingModel())
    func save(_ index: Int, stack: String?) async throws {
        var draft = try await w.collectionDraft(.text("观鸟 \(index)"))
        draft.values["stackID"] = stack
        draft.values["stackOrder"] = stack == nil ? nil : String(index)
        _ = try await w.save(draft)
    }
    try await save(1, stack: "album")
    try await save(2, stack: "album")
    try await save(3, stack: nil)
    try await save(4, stack: nil)
    w.collectionAI.settings.analyzeFiles = true
    let plan = try await w.intelligence.preview { _ in }
    #expect(plan.selectedCount == 3 && plan.moves.count == 4)
    w.collectionAI.settings.analyzeFiles = false
    try await save(5, stack: "album")
    await #expect(throws: WorkspaceError.conflict) { try await w.intelligence.apply(plan) }
    #expect(try await w.intelligence.filingHistory().isEmpty)
    #expect(try await w.list("bookmarks", query: "").allSatisfy { $0.filingPath.isEmpty })
}

@Test func filingBatchWaitsForImportAndRetriesFailedJob() async throws {
    let model = FilingModel()
    let w = try filingWorkspace(model)
    w.collectionAI.settings.analyzeFiles = true
    w.collectionAI.settings.filing.automatic = true
    await w.intelligence.beginImport()
    for index in 0..<3 { try await addFiling(w, "观鸟 \(index)") }
    #expect(await model.requests == 0)
    await model.breakReplies(true)
    await w.intelligence.finishImport()
    await w.intelligence.waitUntilIdle()
    #expect(await w.intelligence.status.failed)
    #expect(try await w.intelligence.filingHistory().isEmpty)
    await model.breakReplies(false)
    await w.intelligence.retry()
    await w.intelligence.waitUntilIdle()
    #expect(try await w.intelligence.filingHistory().count == 1)
    #expect(try await w.list("bookmarks", query: "").allSatisfy { $0.filingPath == "湿地观鸟" })
}

@Test func filingLocalClusteringAndJevRequestUseContent() throws {
    let clusters = try FilingClusters.group([[1, 0], [0, 1], [1, 0], []])
    #expect(clusters == [[0, 2], [1], [3]])
    let model = try Magpie(model: "test")
    let body = try model.encodeMembership(topic: "湿地", examples: ["芦苇"], summaries: ["候鸟", "甜品"])
    let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    let questions = try #require(json["questions"] as? [String: [String: String]])
    #expect(questions.count == 2 && questions["item0"]?["type"] == "noul")
}
