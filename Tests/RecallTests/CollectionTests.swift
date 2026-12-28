import AppKit
import CoreText
import GRDB
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem
@testable import RecallPlatform
import Testing
import UniformTypeIdentifiers

private let pixel = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!

private func withCollectionDirectory(isolation: isolated (any Actor)? = #isolation,
                                     _ run: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await run(folder)
}

@Test func collectionDocumentSurvivesMoveRestartEditAndTrash() async throws {
    try await withCollectionDirectory { folder in
        let db = folder.appending(path: "test.sqlite")
        let workspace = try Composition.assemble(Composition.builtins, file: db, embedding: nil)
        let file = folder.appending(path: "展览说明.md")
        let body = Data("# 参观路线\n三层玻璃展柜".utf8)
        try body.write(to: file)
        var draft = try await workspace.collectionDraft(.file(file))
        draft.values["tags"] = "博物馆"
        let saved = try await workspace.save(draft)
        #expect(saved.collectionKind == .document)
        #expect(saved.collectionTags.contains("博物馆"))
        #expect(saved.collectionTags.contains("MD"))
        #expect(saved.values["summary"] == nil)
        #expect(saved.values.values.allSatisfy { !$0.contains(folder.path) })
        try FileManager.default.removeItem(at: file)
        let reopened = try Composition.assemble(Composition.builtins, file: db, embedding: nil)
        for word in ["展览说明", "博物馆", "玻璃展柜", "文档"] {
            #expect(try await reopened.search(word).map(\.id) == [saved.id])
            #expect(try await reopened.collaborationSources(matching: word).map(\.id) == [saved.id])
        }
        var change = Draft(editing: saved)
        change.values["title"] = "常设展"
        let updated = try await reopened.save(change)
        await #expect(throws: WorkspaceError.conflict) { try await workspace.save(Draft(editing: saved)) }
        try await reopened.moveToTrash([updated])
        let reader = try #require(reopened.collectionReader)
        await #expect(throws: WorkspaceError.unavailable) { try await reader.export(saved.id, to: file) }
        #expect(try await reopened.collaborationSources(matching: "玻璃展柜").isEmpty)
        _ = try await reopened.restoreFromTrash(reopened.trashContents())
        try await reader.export(saved.id, to: file)
        #expect(try Data(contentsOf: file) == body)
    }
}

@Test func collectionBinaryChunksEmptyFilesAndFolderReference() async throws {
    try await withCollectionDirectory { folder in
        let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
        let reader = try #require(w.collectionReader)
        let file = folder.appending(path: "任意格式.recalltest")
        let output = folder.appending(path: "result")
        for bytes in [Data(), Data(repeating: 0, count: 2_100_000) + Data([1, 2, 3])] {
            try bytes.write(to: file)
            let row = try await w.save(w.collectionDraft(.file(file)))
            #expect(row.collectionKind == .file)
            try await reader.export(row.id, to: output)
            #expect(try Data(contentsOf: output) == bytes)
        }
        let dir = try await w.save(w.collectionDraft(.file(folder)))
        #expect(dir.collectionKind == .folder)
        #expect(try await reader.folder(for: dir.id).resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path)
        #expect(try await w.search("任意格式").count == 2)
        await #expect(throws: WorkspaceError.unavailable) { try await reader.export(dir.id, to: output) }
    }
}

@Test func collectionChangedFileAndAttachmentFailureRollBackIndex() async throws {
    try await withCollectionDirectory { folder in
        let db = folder.appending(path: "test.sqlite")
        let w = try Composition.assemble(Composition.builtins, file: db, embedding: nil)
        let file = folder.appending(path: "星图.txt")
        try Data("观测记录".utf8).write(to: file)
        let draft = try await w.collectionDraft(.file(file))
        try Data("观测记录已变更".utf8).write(to: file)
        await #expect(throws: WorkspaceError.conflict) { try await w.save(draft) }
        let queue = try DatabaseQueue(path: db.path)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TRIGGER reject_attachment BEFORE INSERT ON bookmarks_originals
                BEGIN SELECT RAISE(ABORT,'synthetic failure'); END
                """)
        }
        await #expect(throws: DatabaseError.self) { try await w.save(w.collectionDraft(.file(file))) }
        #expect(try await w.list("bookmarks", query: "").isEmpty)
        #expect(try await w.collaborationSources(matching: "观测记录").isEmpty)
        #expect(try await queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM bookmarks_originals") } == 0)
    }
}

@Test(.timeLimit(.minutes(1))) func collectionWebCoverAndChangingAddress() async throws {
    let client = PublicReader { url, _ in
        if url.path == "/other" { return PublicResponse(status: 404, data: Data(), mime: "") }
        if url.path == "/cover.png" { return PublicResponse(status: 200, data: pixel, mime: "image/png") }
        let html = """
            <html><head><title>植物图鉴</title><meta property="og:image" content="/cover.png">
            <meta name="keywords" content="花期,植物"><meta name="description" content="野外观察">
            </head><body>迎春花和连翘</body></html>
            """
        return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html")
    }
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil,
                                     providers: [WebProvider(client: client, previews: true)])
    let reader = try #require(w.collectionReader)
    let input = CollectionInput.text("https://example.org/botany/flowers")
    let changes = await w.reading.changes()
    let row = try await w.save(w.collectionDraft(input))
    #expect(row.collectionKind == .web)
    #expect(row.collectionTags.contains("flowers"))
    #expect(row.values["sourceTitle"] == nil)
    await #expect(throws: DuplicateBookmark.self) { try await w.save(w.collectionDraft(input)) }
    // WebKit shares the main actor with layout tests. Wait for the actual queue completion.
    for await change in changes where change.id == row.id {
        if change.state == .finished || change.state == .failed { break }
    }
    let enriched = try #require(try await reader.records(keys: [row.id.key]).first)
    #expect(!enriched.needsWebWork && enriched.webFailureStage == nil)
    #expect(enriched.title == "植物图鉴")
    #expect(enriched.collectionTags.contains("花期"))
    #expect(enriched.values["sourceDescription"] == "野外观察")
    #expect(enriched.values["sourceText"] == nil)
    #expect(try await reader.preview(for: row.id) != nil)
    #expect(try await w.recall("野外观察", type: "bookmarks").records.map(\.id) == [row.id])
    #expect(try await w.recall("迎春花", type: "bookmarks").records.isEmpty)
    var changed = Draft(editing: enriched)
    changed.values["url"] = "https://example.org/other"
    let result = try await w.save(changed)
    #expect(result.values["fetchPending"] == changed.values["url"])
    #expect(result.values["previewAspect"] == nil)
    #expect(try await reader.preview(for: row.id) == nil)
    #expect(try await w.search("野外观察").isEmpty)
}

@Test(.timeLimit(.minutes(1))) @MainActor func collectionLegacyIconIsReplacedByDesktopOnRefreshAndRestart() async throws {
    _ = NSApplication.shared
    try await withCollectionDirectory { folder in
        let file = folder.appending(path: "test.sqlite")
        let old = try Composition.assemble(Composition.builtins, file: file, embedding: nil, providers: [])
        let address = "https://example.org/plants"
        var draft = try await old.collectionDraft(.text(address))
        draft.values["sourceURL"] = address
        draft.values["sourceImage"] = "https://example.org/Favicon.ico?v=3"
        draft.values["collectionFolder"] = "参考/自然"
        draft.preview = CollectionPreview(data: pixel, aspect: 1)
        let original = try await old.save(draft)
        #expect(original.needsWebRead && original.collectionAspect == nil)
        let client = PublicReader { url, _ in
            #expect(url.absoluteString == address)
            let html = """
            <html><head><title>植物观察</title><link rel="icon" href="/favicon.ico"></head>
            <body><h1>观察记录</h1><div style="background:green;height:400px">迎春花和连翘</div></body></html>
            """
            return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html")
        }
        let workspace = try Composition.assemble(Composition.builtins, file: file, embedding: nil,
                                                 providers: [WebProvider(client: client, previews: true)])
        let changes = await workspace.reading.changes()
        try await workspace.processWeb(original, analyze: false, refresh: true)
        for await change in changes where change.id == original.id {
            if change.state == .finished || change.state == .failed { break }
        }
        let refreshed = try #require(try await workspace.collectionReader?.records(keys: [original.id.key]).first)
        #expect(!refreshed.needsWebWork && refreshed.webFailureStage == nil)
        #expect(!refreshed.needsWebRead && refreshed.values["sourceImage"] == nil)
        #expect(refreshed.value("collectionFolder") == "参考/自然")
        #expect(refreshed.updated == original.updated)
        let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: nil, providers: [])
        let row = try #require(try await reopened.list("bookmarks", query: "植物观察").first)
        #expect(row.values["sourceText"] == nil)
        #expect(try await reopened.list("bookmarks", query: "迎春花").isEmpty)
        #expect(row.id == original.id && !row.needsWebRead)
        let bytes = try #require(try await reopened.collectionReader?.preview(for: row.id))
        let image = try #require(CollectionThumbnail.decode(bytes))
        #expect(image.width >= 640 && abs(Double(image.width) / Double(image.height) - 1.6) < 0.01)
        await #expect(throws: WorkspaceError.conflict) { try await workspace.processWeb(original, analyze: false, refresh: true) }
    }
}

@Test func collectionPDFPagePreviewAndIndex() async throws {
    let data = NSMutableData()
    var page = CGRect(x: 0, y: 0, width: 480, height: 600)
    let consumer = try #require(CGDataConsumer(data: data))
    let context = try #require(CGContext(consumer: consumer, mediaBox: &page, nil))
    context.beginPDFPage(nil)
    context.textPosition = CGPoint(x: 20, y: 300)
    CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Botanical atlas")), context)
    context.endPDFPage()
    context.closePDF()
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let pdf = try await w.save(w.collectionDraft(.data(data as Data, name: "植物图鉴.pdf")))
    #expect(pdf.collectionKind == .pdf)
    #expect(try await w.collectionReader?.preview(for: pdf.id) != nil)
    #expect(try await w.collaborationSources(matching: "Botanical").map(\.id) == [pdf.id])
}

@Test func collectionCustomProviderAndFallback() async throws {
    struct Provider: CollectionProvider {
        func resolve(_ input: CollectionInput) async throws -> CollectionMaterial? {
            guard case .text("自定义") = input else { return nil }
            return CollectionMaterial(fields: ["collectionKind": "text", "body": "来自扩展"])
        }
    }
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [],
                                     collectionFactory: CollectionFactory([Provider()]))
    let row = try await w.save(w.collectionDraft(.text("自定义")))
    #expect(row.title == "来自扩展")
    let plain = "  片段\n夜色下的雪山  "
    let text = try await w.save(w.collectionDraft(.text(plain)))
    #expect(text.values["body"] == plain)
    #expect(text.collectionKind == .text)
    #expect(try await w.search("雪山").map(\.id) == [text.id])
    let link = try await w.save(w.collectionDraft(.text("https://github.com/example/Orchid")))
    #expect(link.collectionKind == .repository)
    #expect(link.collectionTags.contains("GitHub"))
}

@MainActor @Test func collectionDragAndPasteboard() async throws {
    let file = URL(fileURLWithPath: "/tmp/中文 资料.md")
    let fileProvider = NSItemProvider(item: file as NSURL, typeIdentifier: UTType.fileURL.identifier)
    guard case .file(let dropped) = try await CollectionIntake.receive(fileProvider)() else {
        Issue.record("Expected a file URL")
        return
    }
    #expect(dropped == file)
    let textProvider = NSItemProvider(object: "剪贴的文字" as NSString)
    guard case .text(let text) = try await CollectionIntake.receive(textProvider)() else {
        Issue.record("Expected plain text")
        return
    }
    #expect(text == "剪贴的文字")
    let imageProvider = NSItemProvider(item: pixel as NSData, typeIdentifier: UTType.png.identifier)
    let image = try await CollectionIntake.receive(imageProvider)()
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let row = try await w.save(w.collectionDraft(image))
    #expect(row.collectionKind == .image)
    #expect(row.values["summary"] == nil)
    #expect(try await w.collectionReader?.preview(for: row.id) != nil)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    board.writeObjects([file as NSURL])
    guard case .file(let pasted) = CollectionIntake.clipboard(board).first else {
        Issue.record("Expected a pasted file")
        return
    }
    #expect(pasted == file)
    board.clearContents()
    board.setData(pixel, forType: .png)
    guard case .data(let bytes, _) = CollectionIntake.clipboard(board).first else {
        Issue.record("Expected a pasted image")
        return
    }
    #expect(bytes == pixel)
}

@MainActor @Test func collectionMultipleDropsAndRetry() async throws {
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let model = Workbench(w)
    let intake = model.collectionImporter
    func finish() async throws {
        for _ in 0..<150 {
            if intake.pending == 0 { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Import timed out")
    }
    let address = try #require(URL(string: "https://example.org/alpine"))
    let link = NSItemProvider(object: address as NSURL)
    let text = NSItemProvider(object: "雪线海拔" as NSString)
    intake.drop([link, text, link], model: model)
    try await finish()
    #expect(intake.failure == nil)
    #expect(intake.duplicate?.values["url"] == address.absoluteString)
    #expect(try await w.list("bookmarks", query: "").count == 2)
    try await withCollectionDirectory { dir in
        let file = dir.appending(path: "待下载.txt")
        intake.submit([.file(file)], model: model)
        try await finish()
        #expect(intake.failed.count == 1)
        try Data("下载完成".utf8).write(to: file)
        let retry = intake.failed
        intake.clear()
        intake.submit(retry, model: model)
        try await finish()
        #expect(intake.failure == nil)
        #expect(try await w.search("下载完成").count == 1)
    }
}
