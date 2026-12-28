import AppKit
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem
import Testing
import UniformTypeIdentifiers

@MainActor @Test func collectionDropPrefersLocalFileThenNamedImageOverLink() async throws {
    let bytes = Data([1, 2, 3])
    let address = URL(string: "https://example.org/media/%E6%B5%B7%E6%8A%A5%201.JPG?size=2#preview")!
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: UTType.url.identifier, visibility: .all) { complete in
        complete(address.dataRepresentation, nil)
        return nil
    }
    provider.registerDataRepresentation(forTypeIdentifier: UTType.jpeg.identifier, visibility: .all) { complete in
        complete(bytes, nil)
        return nil
    }
    guard case .data(let image, let source) = try await CollectionIntake.receive(provider)() else {
        Issue.record("图片附带来源网址时应收藏图片")
        return
    }
    #expect(image == bytes)
    #expect(source == "海报 1.JPG")

    provider.suggestedName = "草稿/海报.终版.JPEG"
    guard case .data(_, let name) = try await CollectionIntake.receive(provider)() else {
        Issue.record("应使用提供者建议的文件名")
        return
    }
    #expect(name == "海报.终版.JPEG")

    let file = URL(fileURLWithPath: "/tmp/原始 100% #1.jpg")
    provider.registerDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier, visibility: .all) { complete in
        complete(file.dataRepresentation, nil)
        return nil
    }
    guard case .file(let url) = try await CollectionIntake.receive(provider)() else {
        Issue.record("文件 URL 应优先于预览图片和建议名")
        return
    }
    #expect(url == file)
}

@MainActor @Test func collectionDropRetainsProviderFileAfterCallback() async throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    let file = folder.appending(component: "图稿.第二版.png", directoryHint: .notDirectory)
    let bytes = Data([5, 6, 7])
    try bytes.write(to: file)
    let provider = NSItemProvider()
    provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier,
                                        fileOptions: [], visibility: .all) { complete in
        complete(file, false, nil)
        return nil
    }
    guard case .data(let image, let name) = try await CollectionIntake.receive(provider)() else {
        Issue.record("应在提供者回调结束前取出原件")
        return
    }
    #expect(image == bytes)
    #expect(name == file.lastPathComponent)
}

@MainActor @Test func collectionPasteKeepsFinderSelectionAndImageSource() {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let paths = ["/tmp/设计 1.png", "/tmp/设计 2.png"]
    board.setPropertyList(paths, forType: .init("NSFilenamesPboardType"))
    let files = CollectionIntake.clipboard(board).compactMap { input -> String? in
        guard case .file(let url) = input else { return nil }
        return url.path
    }
    #expect(files == paths)

    board.clearContents()
    let file = URL(fileURLWithPath: "/tmp/原件 %23 #1?.png")
    board.setString(file.absoluteString, forType: .fileURL)
    guard case .file(let pasted) = CollectionIntake.clipboard(board).first else {
        Issue.record("应读取编码后的本地文件 URL")
        return
    }
    #expect(pasted == file)

    board.clearContents()
    let item = NSPasteboardItem()
    item.setString("https://example.org/cover%20final.PNG?download=1", forType: .URL)
    item.setData(Data([1]), forType: .tiff)
    item.setData(Data([2]), forType: .png)
    board.writeObjects([item])
    guard case .data(let bytes, let name) = CollectionIntake.clipboard(board).first else {
        Issue.record("应保留与来源扩展名相符的图片")
        return
    }
    #expect(bytes == Data([2]))
    #expect(name == "cover final.PNG")
}

@Test func collectionFilenameRejectsUnsafeNamesAndUnrelatedWebPages() {
    #expect(CollectionFilename.leaf("../../子目录/原图.v2.png") == "原图.v2.png")
    #expect(CollectionFilename.leaf("C:\\照片\\原图.jpg") == "原图.jpg")
    for invalid in [".", "..", "  ", "a\u{0}b", "a/..", "/"] {
        #expect(CollectionFilename.leaf(invalid) == nil)
    }
    #expect(CollectionFilename.attachment(type: .png, suggested: "海报", sources: [], fallback: "图片") == "海报.png")
    #expect(CollectionFilename.attachment(type: .png, suggested: nil, sources: ["index.html"], fallback: "图片") == "图片.png")
    #expect(CollectionFilename.attachment(type: .png, suggested: nil, sources: ["海报.jpg"], fallback: "图片") == "海报.png")
}

@Test func collectionExportPreservesNamesAndReservesExistingSuffixesAfterRestart() async throws {
    let manager = FileManager.default
    let folder = manager.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try manager.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: folder) }
    let db = folder.appending(path: "试验.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: db, embedding: nil)
    let stem = String(repeating: "中文图稿", count: 13) + " 100% #1.v2"
    let names = [stem + ".BIN", stem + ".BIN", stem + " (2).BIN", "README", "README"]
    var saved = [WorkspaceRecord]()
    for (index, name) in names.enumerated() {
        let file = folder.appending(component: name, directoryHint: .notDirectory)
        try Data([0, UInt8(index)]).write(to: file)
        var draft = try await workspace.collectionDraft(.file(file))
        draft.values["title"] = "自定义标题"
        saved.append(try await workspace.save(draft))
        try manager.removeItem(at: file)
    }
    let reopened = try Composition.assemble(Composition.builtins, file: db, embedding: nil)
    let reader = try #require(reopened.collectionReader)
    let records = try await reader.records(keys: Set(saved.map(\.id.key)))
    let ordered = try saved.map { row in try #require(records.first { $0.id == row.id }) }
    #expect(ordered.compactMap { $0.values["assetName"] } == names)
    #expect(try await reopened.list("bookmarks", query: "中文图稿").count == 3)
    #expect(try await CollectionExport.write(ordered, reader: reader, to: folder) == names.count)
    let entries = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    let export = try #require(entries.first { $0.lastPathComponent.hasPrefix("Recall-") })
    let expected = [names[0], stem + " (3).BIN", names[2], "README", "README (2)"]
    #expect(try manager.contentsOfDirectory(atPath: export.path).sorted() == expected.sorted())
    for (index, name) in expected.enumerated() {
        #expect(try Data(contentsOf: export.appending(component: name)) == Data([0, UInt8(index)]))
    }
    try await reopened.moveToTrash([ordered[1]])
    await #expect(throws: WorkspaceError.unavailable) {
        try await CollectionExport.write(ordered, reader: reader, to: folder)
    }
    let remaining = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    #expect(remaining.filter { $0.lastPathComponent.hasPrefix("Recall-") } == [export])
}

@MainActor @Test func collectionStackTitleUsesCoverAndRestoresNameOnUndo() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let model = Workbench(workspace)
    var rows = [WorkspaceRecord]()
    for name in ["首张.bin", "次张.bin"] {
        var draft = try await workspace.collectionDraft(.data(Data([0]), name: name))
        draft.values["batchDate"] = "1740000000"
        rows.append(try await workspace.save(draft))
    }
    let named = try await model.updateStack(rows, name: "用户命名")
    #expect(CollectionGroup(members: named, total: 2).title == "用户命名")
    let unnamed = try await model.updateStack(named, name: "")
    let group = CollectionGroup(members: unnamed, total: 2)
    #expect(group.title == group.cover.displayCollectionTitle)
    model.undoCollectionEdit()
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    let restored = try await workspace.list("bookmarks", query: "")
    #expect(restored.allSatisfy { $0.values["stackName"] == "用户命名" })
    #expect(Set(restored.compactMap { $0.values["assetName"] }) == ["首张.bin", "次张.bin"])
}
