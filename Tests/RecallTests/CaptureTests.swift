import Foundation
import GRDB
import RecallComposition
import RecallContracts
@testable import RecallPlatform
import Testing

private let link = "https://github.com/example/Orchid-Display"

private actor SampleContent: ContentProvider {
    nonisolated let name = "示例"
    private(set) var count = 0
    let failures: Int
    init(failures: Int = 0) { self.failures = failures }
    nonisolated func supports(_ url: URL) -> Bool { url.absoluteString == link }
    func read(_ url: URL) async throws -> SourceMaterial {
        count += 1
        if count <= failures { throw WorkspaceError.unavailable }
        return SourceMaterial(title: "Orchid Display", description: "跨平台显示，支持多台设备，适合课堂演示", keywords: ["真机同屏", "Swift"])
    }
}

private actor CaptureModel: TextGeneration {
    private(set) var calls = 0
    private(set) var hasContext = false
    func generate(_ text: String) -> String {
        calls += 1
        hasContext = text.contains("课堂演示") && text.contains("界面参考") && !text.contains("保密材料")
        return #"{"summary":"可演示设备画面","keywords":["手机投屏","屏幕共享"],"question":"想比较哪些设计？"}"#
    }
}

@Test func enrichedCapturePersistsAndFindsOriginalRecord() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "test.sqlite")
    let provider = SampleContent()
    let ai = CaptureModel()
    let w = try Composition.assemble(Composition.builtins, file: file, ai: ai, embedding: nil, providers: [provider])
    let input = "  界面参考\n" + link + "\n"
    var draft = try w.quickDraft(input)
    draft.analyzeWebPage = false
    let saved = try await w.save(draft)
    #expect(saved.title == "example/Orchid-Display")
    #expect(saved.values["captureText"] == input)
    #expect(saved.values["thought"] == "界面参考")
    #expect(try w.quickDraft(link + " https://example.org", defaultKind: .notes).id.feature == "notes")
    #expect(saved.values["fetchPending"] == link)
    let note = try await w.save(w.capture("Orchid 资料", kind: .notes))
    _ = try await w.save(w.capture("保密材料", kind: .notes))
    let other = try await w.save(w.quickDraft("https://github.com/another/repo"))
    let current = try #require(w.collaborationSource(for: saved))
    let related = try await w.relatedSources(to: current)
    #expect(related.contains { $0.id == note.id })
    #expect(!related.contains { $0.id == other.id })
    let expanded = try await completedWeb(w, saved.id)
    #expect(await ai.calls == 0)
    let analyzed = try await w.organize(expanded)
    #expect(await ai.hasContext)
    #expect(analyzed.values["thought"] == "界面参考")
    #expect(analyzed.values["summary"] == nil)
    let restarted = try Composition.assemble(Composition.builtins, file: file, embedding: nil, providers: [])
    for term in ["课堂演示", "真机同屏", "手机投屏", "界面参考", "Orchid Display"] {
        #expect(try await restarted.search(term).map(\.id) == [saved.id])
    }
    let found = try await restarted.recall("之前收藏的那个可以手机投屏的 GitHub 项目")
    #expect(found.records.first?.id == saved.id)
    #expect(found.reasons[saved.id]?.contains("手机投屏") == true)
    #expect(try await restarted.recall("今天的手机投屏", type: "notes").records.isEmpty)
    var change = Draft(editing: analyzed)
    change.values["url"] = "https://example.org/new"
    change.values["title"] = "自己的标题"
    let edited = try await restarted.save(change)
    #expect(edited.values["sourceText"] == nil && edited.values["insight"] == nil)
    #expect(try await restarted.search("手机投屏").isEmpty)
    #expect(try await restarted.search("课堂演示").isEmpty)
    await #expect(throws: WorkspaceError.conflict) { try await w.readSource(saved) }
}

@Test func linkIdentityIsCheckedInsideWriteAndKeepsOriginal() async throws {
    let w = try Composition.assemble(Composition.builtins, file: nil, providers: [])
    let variants = [link, link.lowercased() + ".git", link + "/"]
    let ids = try await withThrowingTaskGroup(of: RecordID.self) { group in
        for variant in variants {
            group.addTask {
                do { return try await w.save(w.quickDraft(variant)).id }
                catch let duplicate as DuplicateBookmark { return duplicate.existing.id }
            }
        }
        var saved = Set<RecordID>()
        for try await id in group { saved.insert(id) }
        return saved
    }
    #expect(ids.count == 1)
    let second = try await w.save(w.quickDraft(link + "#example"))
    var draft = Draft(editing: second)
    draft.values["url"] = link
    let edit = draft
    await #expect(throws: DuplicateBookmark.self) { try await w.save(edit) }
    #expect(try await w.search("#example") == [second])
    #expect(try await w.list("bookmarks", query: "").count == 2)
}

@Test func publicReadersExtractWithoutLoadingPageAssets() async throws {
    let web = WebProvider(client: PublicReader { _, _ in
        let markup = """
        <html><head><title>目录</title><meta name="description" content="中文页面">
        <meta property="og:image" content="/cover.jpg"><meta name="keywords" content="苹果,橙子"></head>
        <body><nav>导航</nav><article>内容 &amp; 说明<script>忽略</script></article></body></html>
        """
        return PublicResponse(status: 200, data: Data(markup.utf8), mime: "text/html")
    })
    for address in ["http://example.org", "https://localhost", "https://127.0.0.1", "https://[::1]",
                    "https://example.local", "https://user:pass@example.org"] {
        #expect(!web.supports(try #require(URL(string: address))))
    }
    let page = try await web.read(#require(URL(string: "https://example.org/demo")))
    #expect(page.title == "目录" && page.description == "中文页面")
    #expect(page.text.contains("内容 & 说明") && !page.text.contains("忽略") && !page.text.contains("导航"))
    #expect(page.keywords == ["苹果", "橙子"])
    #expect(page.image?.absoluteString == "https://example.org/cover.jpg")
    let github = RepositoryProvider(client: PublicReader { url, _ in
        if url.host == "github.com" {
            return PublicResponse(status: 503, data: Data(), mime: "text/html")
        }
        #expect(url.host == "api.github.com")
        #expect(url.path == "/repos/example/Orchid-Display")
        let body = #"{"name":"Orchid","language":"Swift","license":{"spdx_id":"MIT"},"topics":["ios"]}"#
        return PublicResponse(status: 200, data: Data(body.utf8), mime: "application/json")
    })
    let repo = try await github.read(#require(URL(string: link)))
    #expect(repo.title == "Orchid" && repo.text.isEmpty)
    #expect(repo.keywords == ["Swift", "MIT", "ios"])
}

@Test func automaticReadRetriesAndDoesNotCallAI() async throws {
    let provider = SampleContent(failures: 1)
    let ai = CaptureModel()
    let w = try Composition.assemble(Composition.builtins, file: nil, ai: ai, providers: [provider])
    var draft = try w.quickDraft(link)
    draft.analyzeWebPage = false
    let original = try await w.save(draft)
    #expect(original.values["fetchPending"] == link)
    for _ in 0..<80 {
        if try await !w.search("课堂演示").isEmpty { break }
        try await Task.sleep(for: .milliseconds(50))
    }
    let loaded = try #require(try await w.search("课堂演示").first)
    #expect(loaded.id == original.id && loaded.values["fetchPending"] == nil)
    #expect(await provider.count == 2)
    #expect(await ai.calls == 0)
}

@Test func dialogueSearchReturnsOnlyItsOwnerAndClearsWithSession() async throws {
    let w = try Composition.assemble(Composition.builtins, file: nil, ai: CaptureModel(), providers: [])
    let row = try await w.save(w.quickDraft(link))
    let session = try #require(w.sessions)
    let turn = try archivedTurn()
    let saved = try await session.save(AgentSession(turns: [turn]), for: row.id)
    #expect(try await w.recall("论文批注").reasons[row.id] == "对话记录")
    #expect(try await w.collaborationSources(matching: "论文批注").isEmpty)
    let entries = try await w.moveToTrash([row])
    #expect(try await w.recall("论文批注").records.isEmpty)
    try await w.restoreFromTrash(entries)
    #expect(try await w.recall("论文批注").reasons[row.id] == "对话记录")
    _ = try await session.save(AgentSession(revision: saved.revision), for: row.id)
    #expect(try await w.recall("论文批注").records.isEmpty)
}

@Test func trashRejectsLateBookmarkReadsEvenAfterUndo() async throws {
    let w = try Composition.assemble(Composition.builtins, file: nil, providers: [SampleContent()])
    let row = try await completedWeb(w, w.save(w.quickDraft(link)).id)
    let entries = try await w.moveToTrash([row])
    await #expect(throws: WorkspaceError.conflict) { try await w.readSource(row) }
    #expect(try await w.list("bookmarks", query: "").isEmpty)
    let restored = try await w.restoreFromTrash(entries)
    await #expect(throws: WorkspaceError.conflict) { try await w.readSource(row) }
    #expect(try await w.list("bookmarks", query: "") == restored)
}

@Test func oldDuplicateBookmarksSurviveUpgradeWithSeparateTitles() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "legacy.sqlite")
    let storage = try Storage(file: file, migrations: Array(CollectionName.bookmarks.migrations.prefix(2)))
    try await storage.write { db in
        for title in ["", "自定义"] {
            let payload = try JSONEncoder().encode(["url": link, "title": title])
            try db.execute(sql: "INSERT INTO bookmarks VALUES (?,1,?,?,?,1)",
                           arguments: [UUID().uuidString, title.isEmpty ? "github.com" : title, link, payload])
        }
    }
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let rows = try await workspace.search(link)
    #expect(Set(rows.map(\.title)) == ["example/Orchid-Display", "自定义"])
    await #expect(throws: DuplicateBookmark.self) { try await workspace.save(workspace.quickDraft(link)) }
    for row in rows { _ = try await workspace.save(Draft(editing: row)) }
    #expect(try await workspace.list("bookmarks", query: "").count == 2)
}

@Test func readingRollbackKeepsPendingRecordAndRestartsSafely() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "retry.sqlite")
    let provider = SampleContent()
    let first = try Composition.assemble(Composition.builtins, file: file, providers: [provider])
    let writer = try #require(first.feature(.bookmarks)?.writer)
    let saved = try await writer.save(first.quickDraft(link))
    let db = try DatabaseQueue(path: file.path)
    try await db.write { db in
        try db.execute(sql: """
            CREATE TRIGGER fail_read BEFORE UPDATE ON knowledge_documents
            BEGIN SELECT RAISE(ABORT,'synthetic failure'); END
            """)
    }
    await #expect(throws: DatabaseError.self) { try await first.readSource(saved) }
    #expect(try await first.list("bookmarks", query: "") == [saved])
    #expect(try await first.search("课堂演示").isEmpty)
    try await db.write { db in
        try db.execute(sql: "DROP TRIGGER fail_read")
        var values = saved.values
        values["fetchPending"] = link
        try db.execute(sql: "UPDATE bookmarks SET payload = ? WHERE id = ?",
                       arguments: [try JSONEncoder().encode(values), saved.id.key.uuidString])
    }
    let restarted = try Composition.assemble(Composition.builtins, file: file, providers: [provider])
    try await restarted.resumeReading()
    for _ in 0..<60 {
        if try await !restarted.search("课堂演示").isEmpty { break }
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(try await restarted.search("课堂演示").map(\.id) == [saved.id])
}
