import Foundation
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem
@testable import RecallPlatform
import Testing

private final class FolderPreferences: UserDefaults {
    private var data = [String: Data]()
    private let lock = NSLock()
    override func set(_ value: Any?, forKey key: String) { lock.withLock { data[key] = value as? Data } }
    override func data(forKey key: String) -> Data? { lock.withLock { data[key] } }
}

private struct FolderFixture: ContentProvider, CollectionMediaAnalyzing {
    let name = "测试资料"
    let options = CollectionProcessingOptions()
    func supports(_ url: URL) -> Bool { true }
    func read(_ url: URL) async throws -> SourceMaterial {
        let text = url.path.contains("cake") ? "烘焙面包" : "观测鸟类"
        return SourceMaterial(title: "资料", description: text, text: text, keywords: [])
    }
    func resolve(_ input: CollectionInput) async throws -> CollectionMaterial? {
        guard case .data(let bytes, let name) = input else { return nil }
        let fields = ["collectionKind": "image", "assetName": name, "mediaPending": "1"]
        return CollectionMaterial(fields: fields, original: .bytes(bytes), preview: .init(data: bytes, aspect: 1))
    }
    func recognize(_ preview: Data, ocr: Bool, visual: Bool) async throws -> Values {
        ["assetText": String(decoding: preview, as: UTF8.self)]
    }
}

private actor FolderJudge: TextGeneration, FolderDecisionServing {
    private(set) var decisions = [FolderDecisionInput]()
    private(set) var generations = 0
    var unavailable = false
    func fail() { unavailable = true }

    func generate(_ text: String) throws -> String {
        #expect(!text.contains("私人"))
        generations += 1
        if text.contains("面包") {
            return #"{"summary":"面包发酵","category":"烘焙","tags":["教程"],"topics":["面包发酵"]}"#
        }
        return #"{"summary":"湿地候鸟的迁徙路线","category":"研究","tags":["教程"],"topics":["候鸟迁徙"]}"#
    }

    func evaluate(_ input: DecisionInput) throws -> WebVerdict {
        Issue.record("未授权项目匹配")
        throw WorkspaceError.unavailable
    }

    func decideFolders(_ input: FolderDecisionInput) throws -> [FolderDecision] {
        decisions.append(input)
        if unavailable { throw WorkspaceError.unavailable }
        #expect(input.candidates.count <= 8)
        #expect(Set(input.candidates + [input.summary]).isSubset(of: ["湿地候鸟的迁徙路线", "面包发酵"]))
        return input.topics.map { topic in
            let related = input.candidates.map { $0 == input.summary ? 0.98 : 0.01 }
            return FolderDecision(value: topic == "候鸟迁徙" && input.summary.contains("候鸟") ? 0.97 : 0.02,
                                  relevance: related)
        }
    }
}

private func folderSpace(_ judge: FolderJudge, file: URL? = nil, files: Bool = false) throws -> Workspace {
    let policy = CollectionAI(defaults: FolderPreferences())
    policy.settings.analyzeFiles = files
    return try Composition.assemble(Composition.builtins, file: file, ai: judge, embedding: nil,
                                    providers: [FolderFixture()], media: FolderFixture(), decision: judge,
                                    collectionAI: policy, webSettings: WebPreferences(defaults: FolderPreferences()))
}

private func addWeb(_ w: Workspace, _ url: String, analyze: Bool = true) async throws -> WorkspaceRecord {
    var draft = try w.quickDraft(url)
    draft.values["thought"] = "私人备注"
    draft.values["collectionFolder"] = "工作/资料"
    draft.analyzeWebPage = analyze
    // The web record commits before the reading queue starts its folder worker.
    let changes = await w.reading.changes()
    let saved = try await w.save(draft)
    for await change in changes where change.id == saved.id {
        if change.state == .failed { throw WorkspaceError.unavailable }
        if change.state == .finished { break }
    }
    await w.intelligence.waitUntilIdle()
    return try await completedWeb(w, saved.id)
}

@Test func smartFoldersGroupBySummaryAndPersistMemberExclusions() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = dir.appending(path: "library.sqlite")
    let judge = FolderJudge()
    let w = try folderSpace(judge, file: db)
    let first = try await addWeb(w, "https://github.com/team/ios-bird")
    #expect(try await w.intelligence.folders().isEmpty)
    let other = try await addWeb(w, "https://github.com/team/ios-cake")
    #expect(try await w.intelligence.folders().isEmpty)
    let second = try await addWeb(w, "https://example.org/observatory")
    let third = try await addWeb(w, "https://example.org/routes")
    let group = try #require(try await w.intelligence.folders().first)
    #expect(group.name == "候鸟迁徙")
    #expect(group.members == [first.id.key, second.id.key, third.id.key])
    #expect(await judge.decisions.count == 3)
    let store = try #require(w.collectionReader as? any SmartFolderStoring)
    await #expect(throws: WorkspaceError.conflict) {
        try await store.exclude([first.id.key, other.id.key], from: group.id)
    }
    #expect(try await w.intelligence.folders() == [group])
    try await w.intelligence.remove([first.id.key], from: group)
    let reopened = try folderSpace(FolderJudge(), file: db)
    let extra = try await addWeb(reopened, "https://example.org/migration")
    let updated = try #require(try await reopened.intelligence.folders().first)
    #expect(updated.members == [second.id.key, third.id.key, extra.id.key])
    #expect(try await reopened.collectionReader?.records(keys: [first.id.key]).first == first)
    try await reopened.intelligence.remove(updated.members, from: updated)
    await reopened.intelligence.start(including: group.members)
    await reopened.intelligence.waitUntilIdle()
    #expect(try await reopened.intelligence.folders().isEmpty)
    #expect(try await reopened.list("bookmarks", query: "").count == 5)
}

@Test func smartFoldersWaitForOCRAndRespectFilePermissionAndModelRefusal() async throws {
    let judge = FolderJudge()
    let w = try folderSpace(judge)
    _ = try await w.save(w.collectionDraft(.text("私人文字")))
    _ = try await addWeb(w, "https://example.org/unread", analyze: false)
    #expect(await judge.generations == 0)
    w.collectionAI.settings.analyzeFiles = true
    var images = [WorkspaceRecord]()
    for text in ["观测鸟类", "烘焙面包", "面包教程", ""] {
        var draft = try await w.collectionDraft(.data(Data(text.utf8), name: "私人图片.png"))
        draft.values["batchID"] = "同一批"
        images.append(try await w.save(draft))
    }
    await w.intelligence.waitUntilIdle()
    #expect(await judge.generations == 0)
    await w.processing.start()
    await w.processing.waitUntilIdle()
    await w.intelligence.waitUntilIdle()
    #expect(await judge.generations == 3)
    #expect(try await w.intelligence.folders().isEmpty)
    let note = try await w.save(w.collectionDraft(.text("观测鸟类的工具")))
    await w.intelligence.waitUntilIdle()
    let group = try #require(try await w.intelligence.folders().first)
    #expect(group.members == [note.id.key, images[0].id.key])
    let record = try #require(try await w.collectionReader?.records(keys: [note.id.key]).first)
    #expect(record.cardExcerpt == "湿地候鸟的迁徙路线")
    #expect(record.values["body"] == note.values["body"] && record.updated == note.updated)
    #expect(try await w.search("迁徙路线", type: "bookmarks").contains { $0.id == record.id })
    var edit = Draft(editing: record)
    edit.values["body"] = "已经换了内容"
    let changed = try await w.save(edit)
    #expect(changed.values["insight"] == nil)
    #expect(try await w.intelligence.folders().isEmpty)
}

@Test func smartFoldersResumeFailedDecisionsWithoutRewritingBookmarks() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = dir.appending(path: "retry.sqlite")
    let judge = FolderJudge()
    let w = try folderSpace(judge, file: db)
    await judge.fail()
    let first = try await addWeb(w, "https://example.org/one")
    let second = try await addWeb(w, "https://example.org/two")
    #expect(await w.intelligence.status.failed)
    #expect(second.webFailureStage == nil && second.values["insight"] != nil)
    let reopened = try folderSpace(FolderJudge(), file: db)
    await reopened.intelligence.start()
    await reopened.intelligence.waitUntilIdle()
    let group = try #require(try await reopened.intelligence.folders().first)
    #expect(group.members == [first.id.key, second.id.key])
    #expect(try await reopened.collectionReader?.records(keys: [second.id.key]).first == second)
}

@Test func smartFoldersCheckJevQuestionsAndRejectMalformedVerdicts() throws {
    let input = FolderDecisionInput(summary: "观鸟", candidates: ["迁徙地图"], topics: ["候鸟"])
    let provider = try Magpie(model: "typesafe/jev-latest")
    let payload = try #require(try JSONSerialization.jsonObject(with: provider.encodeFolders(input)) as? [String: Any])
    let questions = try #require(payload["questions"] as? [String: Any])
    #expect(Set(questions.keys) == ["group0", "member0_0"])
    let json = #"{"answers":{"group0":{"type":"noul","noul":0.96},"member0_0":{"type":"noul","noul":0.95}}}"#
    #expect(try Magpie.decodeFolders(Data(json.utf8), input: input).first?.relevance == [0.95])
    for bad in [json.replacingOccurrences(of: "0.95", with: "1.2"), #"{"answers":{}}"#] {
        #expect(throws: (any Error).self) { try Magpie.decodeFolders(Data(bad.utf8), input: input) }
    }
}

@Test func smartFoldersReconsiderAuthorizedHistoryAndRejectLateEdits() async throws {
    let judge = FolderJudge()
    let w = try folderSpace(judge)
    w.collectionAI.settings.smartFolders = false
    let original = try await addWeb(w, "https://example.org/bird")
    let candidate = try await addWeb(w, "https://github.com/demo/flight")
    #expect(await judge.decisions.isEmpty)
    let store = try #require(w.collectionReader as? any SmartFolderStoring)
    var draft = Draft(editing: candidate)
    draft.values["thought"] = "私人更新"
    let revised = try await w.save(draft)
    await #expect(throws: WorkspaceError.conflict) {
        try await store.finishAnalysis(original, topic: "迟到的判断", related: [candidate])
    }
    #expect(try await w.intelligence.folders().isEmpty)
    w.collectionAI.settings.smartFolders = true
    await w.intelligence.organizeHistory()
    await w.intelligence.waitUntilIdle()
    let folder = try #require(try await w.intelligence.folders().first)
    async let remove: Void = w.intelligence.remove([revised.id.key], from: folder)
    async let late: Void = store.finishAnalysis(original, topic: folder.name, related: [revised])
    _ = try await (remove, late)
    #expect(try await w.intelligence.folders().isEmpty)
    #expect(try await store.records(keys: [revised.id.key]).first == revised)
}

@Test func smartFoldersPrioritizeSharedTopicsOverUnrelatedExistingGroups() async throws {
    let w = try folderSpace(FolderJudge())
    w.collectionAI.settings.smartFolders = false
    var rows = [WorkspaceRecord]()
    for index in 0...10 {
        let row = try await addWeb(w, "https://example.org/bird-\(index)")
        var draft = Draft(editing: row)
        draft.values["webTopics"] = "观测\(index)" + (index < 2 ? " · 候鸟迁徙" : "")
        draft.values["insightTags"] = "地点\(index)"
        rows.append(try await w.save(draft))
    }
    let store = try #require(w.collectionReader as? any SmartFolderStoring)
    try await store.finishAnalysis(rows[2], topic: "其他主题", related: Array(rows[3...]))
    w.collectionAI.settings.smartFolders = true
    await w.intelligence.start(including: [rows[0].id.key])
    await w.intelligence.waitUntilIdle()
    let folders = try await w.intelligence.folders()
    let group = try #require(folders.first { $0.name == "候鸟迁徙" })
    #expect(group.members.isSuperset(of: [rows[0].id.key, rows[1].id.key]))
}

@MainActor @Test func smartFoldersNewBookmarkKeepsCurrentPageAndSearch() async throws {
    let w = try folderSpace(FolderJudge())
    let model = Workbench(w, defaults: FolderPreferences())
    model.select(try #require(w.feature(.bookmarks)), grouped: false)
    model.route.collectionQuery = "观测"
    model.route.collectionFilters.rating = 3
    model.create(.bookmarks)
    let saved = try await w.save(w.collectionDraft(.text("观测鸟类")))
    model.didSave(saved)
    #expect(model.rows.first == saved)
    #expect(model.sheet == nil && model.route.detail == nil && model.route.feature == "bookmarks")
    #expect(model.route.collectionQuery == "观测" && model.route.collectionFilters.rating == 3)
    await model.load(model.request)
    #expect(model.rows.map(\.id) == [saved.id])
}
