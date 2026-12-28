import AppKit
import CryptoKit
import Foundation
import RecallComposition
import RecallContracts
@testable import RecallPlatform
@testable import RecallDesignSystem
@testable import RecallShell
import Testing

private func redPNG() throws -> Data {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(data: nil, width: 1500, height: 300, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: space,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1500, height: 300))
    let image = try #require(context.makeImage())
    return try #require(CollectionThumbnail.encode(image)?.data)
}

@Test @MainActor func globalScreenshotSavesToBothDestinationsAndSelectionStaysText() async throws {
    _ = NSApplication.shared
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let png = try redPNG()
    let capture = ScreenshotCapture(workspace: w, image: png) { _ in }
    let note = try await w.save(capture.draft(for: .notes))
    let key = try #require(note.imageID)
    #expect(try await w.noteArchive?.image(for: note.id, key: key) == png)
    let bookmark = try await w.save(capture.draft(for: .bookmarks))
    #expect(bookmark.collectionKind == .image)
    #expect(try await w.collectionReader?.preview(for: bookmark.id) != nil)
    #expect(ShortcutAction.screenshot.global && ShortcutAction.screenshot.key != nil)
    let service = RecallApplicationDelegate()
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let text = "选中文本\nhttps://example.org"
    board.setString(text, forType: .string)
    var failure: NSString?
    service.addSelectionToRecall(board, userData: nil, error: &failure)
    var received = [String]()
    service.receiveSelection = { received.append($0) }
    #expect(received == [text] && failure == nil)
    let selection = try await w.save(w.capture(received[0], kind: .notes))
    #expect(selection.values["body"] == text)
}

private struct SyntheticRecognition: CollectionMediaAnalyzing {
    var options = CollectionProcessingOptions()
    var limited = false
    var beforeWrite: @Sendable () async throws -> Void = {}

    func resolve(_ input: CollectionInput) async throws -> CollectionMaterial? {
        try await FileCollectionProvider(settings: { options }).resolve(input)
    }

    func recognize(_ preview: Data, ocr: Bool, visual: Bool) async throws -> Values {
        #expect(!preview.isEmpty)
        #expect(ocr)
        #expect(!visual)
        try await beforeWrite()
        if limited { return ["assetText": "Station", "ocrFallback": "1"] }
        return ["assetText": "雪山观测站"]
    }
}

@Test func collectionMediaImagePersistsPendingAndResumesLocally() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "media.sqlite")
    let w = try Composition.assemble(Composition.builtins, file: file, embedding: nil)
    let row = try await w.save(w.collectionDraft(.data(redPNG(), name: "相册.png")))
    #expect(row.values["assetWidth"] == "1500")
    #expect(row.values["assetHeight"] == "300")
    #expect(row.values["assetColors"]?.hasPrefix("#FF0000") == true)
    #expect(row.values["mediaPending"] != nil)
    #expect(row.values["assetText"] == nil)
    #expect(row.values["visualTags"] == nil)
    let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: nil, media: SyntheticRecognition())
    await reopened.processing.pause()
    await reopened.processing.start()
    #expect(await reopened.processing.status.paused)
    #expect(try await reopened.search("雪山观测站").isEmpty)
    await reopened.processing.resume()
    await reopened.processing.waitUntilIdle()
    let found = try await reopened.search("雪山观测站")
    let updated = try #require(found.first)
    #expect(updated.id == row.id)
    #expect(updated.updated == row.updated)
    #expect(updated.values["mediaPending"] == nil)
    #expect(updated.values["visualTags"] == nil)
    await reopened.processing.start(backfill: true)
    await reopened.processing.waitUntilIdle()
    #expect(await reopened.processing.status.completed == 0)
}

@Test func collectionMediaHashAndLocalOptions() async throws {
    let data = Data(repeating: 0, count: 2_100_000) + Data([1, 2, 3])
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try data.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let provider = FileCollectionProvider()
    let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let onDisk = try await provider.resolve(.file(file))
    let inMemory = try await provider.resolve(.data(data, name: "sample.bin"))
    #expect(onDisk?.fields["assetHash"] == hash)
    #expect(inMemory?.fields["assetHash"] == hash)
    let disabled = FileCollectionProvider {
        var options = CollectionProcessingOptions()
        options.duplicates = false
        options.colors = false
        options.ocr = false
        return options
    }
    let image = try await disabled.resolve(.data(redPNG(), name: "红色.png"))
    #expect(image?.preview != nil)
    #expect(image?.fields["assetHash"] == nil)
    #expect(image?.fields["assetColors"] == nil)
    #expect(image?.fields["mediaPending"] == nil)
}

@Test func collectionMediaBackfillsLegacyOriginalAndChecksRevisions() async throws {
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, media: SyntheticRecognition())
    var draft = Draft(new: "bookmarks", values: ["assetName": "旧图片.png", "collectionKind": "image", "tags": "旧资料"])
    draft.original = .bytes(try redPNG())
    let old = try await w.save(draft)
    await w.processing.start(backfill: true)
    await w.processing.waitUntilIdle()
    let rows = try await w.search("雪山观测站")
    let updated = try #require(rows.first)
    #expect(updated.values["assetHash"] != nil)
    #expect(updated.values["assetHeight"] == "300")
    #expect(updated.values["tags"] == "旧资料")
    #expect(try await w.collectionReader?.preview(for: old.id) != nil)
    await #expect(throws: WorkspaceError.conflict) { try await w.processing.rebuild([old]) }
    let rebuilt = try await w.processing.rebuild([updated])
    #expect(rebuilt.first?.values["mediaPending"] == nil)
    #expect(rebuilt.first?.updated == old.updated)
}

@Test func collectionMediaConcurrentEditDoesNotLosePendingWork() async throws {
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let saved = try await w.save(w.collectionDraft(.data(redPNG(), name: "封面.png")))
    let processor = CollectionProcessing(owner: w["bookmarks"], media: SyntheticRecognition {
        var edit = Draft(editing: saved)
        edit.values["title"] = "用户修改"
        _ = try await w.save(edit)
    })
    await processor.start()
    await processor.waitUntilIdle()
    #expect(await processor.status.failed == 1)
    let rows = try await w.search("用户修改")
    #expect(rows.first?.values["mediaPending"] != nil)
    #expect(try await w.search("雪山观测站").isEmpty)
    let retry = CollectionProcessing(owner: w["bookmarks"], media: SyntheticRecognition())
    await retry.start()
    await retry.waitUntilIdle()
    #expect(try await w.search("雪山观测站").first?.title == "用户修改")
}

@Test func collectionMediaEmptyResultsAreCompletePerOption() async throws {
    let bytes = NSMutableData()
    var page = CGRect(x: 0, y: 0, width: 180, height: 240)
    let consumer = try #require(CGDataConsumer(data: bytes))
    let context = try #require(CGContext(consumer: consumer, mediaBox: &page, nil))
    context.beginPDFPage(nil)
    context.setFillColor(gray: 0.5, alpha: 1)
    context.fill(page)
    context.endPDFPage()
    context.closePDF()

    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, media: FileCollectionProvider {
        var options = CollectionProcessingOptions()
        options.pdf = false
        return options
    })
    let saved = try await w.save(w.collectionDraft(.data(bytes as Data, name: "无文字.pdf")))
    #expect(saved.values["pdfTextDone"] == nil)
    _ = try await w.save(w.collectionDraft(.data(Data(), name: "损坏.png")))
    _ = try await w.save(w.collectionDraft(.data(Data(), name: "损坏.mov")))
    let enabled = CollectionProcessing(owner: w["bookmarks"], media: FileCollectionProvider())
    await enabled.start(backfill: true)
    await enabled.waitUntilIdle()
    #expect(await enabled.status.completed == 1)
    #expect(await enabled.status.failed == 0)
    let rows = try await w.list("bookmarks", query: "")
    let updated = try #require(rows.first { $0.id == saved.id })
    #expect(updated.values["pdfTextDone"] == "1")
    #expect(updated.values["assetText"] == nil)

    let restarted = CollectionProcessing(owner: w["bookmarks"], media: FileCollectionProvider())
    await restarted.start(backfill: true)
    await restarted.waitUntilIdle()
    #expect(await restarted.status.completed == 0)
    #expect(await restarted.status.failed == 0)
    #expect(try await w.list("bookmarks", query: "") == rows)
}

@Test func collectionMediaAudioDurationUsesLocalBytes() async throws {
    // One second of silence, mono PCM, 8000 samples per second at 8 bits.
    var wave = Data("RIFF".utf8)
    wave.append(contentsOf: [0x64, 0x1F, 0, 0])
    wave.append(Data("WAVEfmt ".utf8))
    wave.append(contentsOf: [16, 0, 0, 0, 1, 0, 1, 0, 0x40, 0x1F, 0, 0, 0x40, 0x1F, 0, 0, 1, 0, 8, 0])
    wave.append(Data("data".utf8))
    wave.append(contentsOf: [0x40, 0x1F, 0, 0])
    wave.append(Data(repeating: 128, count: 8000))
    let material = try await FileCollectionProvider().resolve(.data(wave, name: "测试.wav"))
    #expect(material?.fields["collectionKind"] == "audio")
    let seconds = try #require(material?.fields["assetDuration"].flatMap(Double.init))
    #expect(abs(seconds - 1) < 0.01)
    #expect(material?.fields["mediaPending"] == nil)
}

@Test func collectionMediaQuickRecognitionStaysSearchableUntilFullBackfill() async throws {
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let row = try await w.save(w.collectionDraft(.data(redPNG(), name: "图.png")))
    let first = CollectionProcessing(owner: w["bookmarks"], media: SyntheticRecognition(limited: true))
    await first.start()
    await first.waitUntilIdle()
    #expect(await first.status.limited == 1)
    let fallback = try #require(try await w.search("Station").first)
    #expect(fallback.id == row.id && fallback.values["ocrDone"] == nil)
    let next = CollectionProcessing(owner: w["bookmarks"], media: SyntheticRecognition())
    await next.start()
    await next.waitUntilIdle()
    #expect(await next.status.completed == 0)
    await next.start(backfill: true)
    await next.waitUntilIdle()
    let full = try #require(try await w.search("观测站").first)
    #expect(full.id == row.id && full.values["ocrDone"] == "1" && full.values["ocrFallback"] == nil)
    #expect(full.updated == row.updated)
}
