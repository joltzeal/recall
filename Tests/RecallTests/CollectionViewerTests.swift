import Foundation
import RecallContracts
@testable import RecallDesignSystem
import Testing

private func viewerRow(_ title: String, stack: String? = "group", kind: CollectionKind = .document,
                       fields: Values = [:]) -> WorkspaceRecord {
    var values = fields
    values["assetName"] = title
    values["collectionKind"] = kind.rawValue
    values["stackID"] = stack
    return WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: title, subtitle: "", values: values)
}

@Test func viewerFitsSmallParentOnLargeScreenAcrossMediaAndResize() {
    let screen = CGSize(width: 3840, height: 2160)
    let small = CGSize(width: 760, height: 540)
    let large = CGSize(width: 1280, height: 800)
    let wide = CollectionViewerLayout(aspect: 3, hasFilmstrip: true)
    let portrait = CollectionViewerLayout(aspect: 0.6, hasFilmstrip: true)
    let article = CollectionViewerLayout(aspect: nil, hasFilmstrip: false)
    let available = CollectionViewerLayout.availableSize(for: [(small, screen)])
    let landscape = wide.size(in: available)
    #expect(landscape == CGSize(width: 684, height: 475))
    #expect(article.size(in: available) == landscape)
    #expect(portrait.size(in: available).height == landscape.height)
    #expect(portrait.size(in: available).width < landscape.width)

    let resized = CollectionViewerLayout.availableSize(for: [(large, screen)])
    #expect(wide.size(in: resized) == CGSize(width: 1152, height: 704))
    #expect(article.size(in: resized).height == wide.size(in: resized).height)
}

@Test func viewerFirstFrameFitsEveryCandidateUntilSheetAttaches() {
    let screen = CGSize(width: 2560, height: 1440)
    let narrow = CGSize(width: 760, height: 900)
    let short = CGSize(width: 1280, height: 500)
    let first = CollectionViewerLayout.availableSize(for: [(narrow, screen), (short, screen)])
    #expect(first == CGSize(width: 760, height: 500))
    #expect(CollectionViewerLayout.availableSize(for: [(short, screen), (narrow, screen)]) == first)
    #expect(CollectionViewerLayout.availableSize(for: [(short, screen)]) == short)
    let fallback = CollectionViewerLayout.availableSize(for: [])
    #expect(fallback.width <= first.width && fallback.height <= first.height)
}

@Test func viewerCapsParentByVisibleScreenOnEachAxis() {
    let parent = CGSize(width: 1300, height: 800)
    let narrowScreen = CGSize(width: 1024, height: 900)
    let shortScreen = CGSize(width: 1440, height: 720)
    #expect(CollectionViewerLayout.availableSize(for: [(parent, narrowScreen)]) == CGSize(width: 1024, height: 800))
    #expect(CollectionViewerLayout.availableSize(for: [(parent, shortScreen)]) == CGSize(width: 1300, height: 720))
    #expect(CollectionViewerLayout.availableSize(for: [(parent, nil)]) == parent)
}

@Test func viewerKeepsHeightWhenSwitchingMediaAndRemovingFilmstrip() {
    let portrait = viewerRow("竖图", kind: .image, fields: [
        "assetWidth": "900", "assetHeight": "1200", "previewAspect": "2"
    ])
    let video = viewerRow("横屏", kind: .video, fields: [
        "assetWidth": "0", "assetHeight": "1080", "previewAspect": "1.5"
    ])
    let screen = CGSize(width: 1600, height: 1000)
    var session = CollectionViewerSession(rows: [video, portrait], start: portrait.id)
    let first = session.layout.size(in: screen)
    let mediaHeight = first.height - CollectionViewerLayout.headerHeight - CollectionViewerLayout.filmstripHeight
    #expect(first.width == (mediaHeight * 0.75).rounded())
    session.advance(1)
    let second = session.layout.size(in: screen)
    #expect(second.height == first.height)
    #expect(second.width == (mediaHeight * 1.5).rounded())
    session.accept([video])
    let single = session.layout.size(in: screen)
    #expect(single.height == first.height)
    #expect(single.width == ((first.height - CollectionViewerLayout.headerHeight) * 1.5).rounded())
    #expect(session.current == video)
}

@Test func viewerUsesReadableFallbackAndIgnoresLateMeasurements() {
    let article = viewerRow("长文", kind: .web, fields: ["previewAspect": "0.1"])
    let text = viewerRow("文字", kind: .text)
    let clip = viewerRow("旧视频", kind: .video, fields: ["previewAspect": "nan"])
    let image = viewerRow("旧图片", kind: .image)
    let screen = CGSize(width: 1600, height: 1000)
    var session = CollectionViewerSession(rows: [article, text, clip, image], start: article.id)
    let fallback = session.layout.size(in: screen)
    #expect(fallback.width >= 700)
    session.advance(1)
    #expect(session.layout.size(in: screen) == fallback)
    session.advance(1)
    session.measured(.zero, for: clip.id)
    session.measured(CGSize(width: CGFloat.infinity, height: 1), for: clip.id)
    #expect(session.layout.size(in: screen) == fallback)
    session.measured(CGSize(width: 1080, height: 1920), for: clip.id)
    let portrait = session.layout.size(in: screen)
    #expect(portrait.height == fallback.height)
    #expect(portrait.width < fallback.width)
    session.select(image.id)
    session.measured(CGSize(width: 1920, height: 1080), for: clip.id)
    #expect(session.layout.size(in: screen) == fallback)
    session.measured(CGSize(width: 1600, height: 900), for: image.id)
    #expect(session.layout.size(in: screen).width > fallback.width)
    session.advance(-1)
    #expect(session.layout.size(in: screen) == portrait)
}

@Test func viewerBoundsExtremeRatiosByVisibleScreen() {
    let wide = CollectionViewerLayout(aspect: .greatestFiniteMagnitude, hasFilmstrip: false)
    let tall = CollectionViewerLayout(aspect: 0.01, hasFilmstrip: true)
    for screen in [CGSize(width: 320, height: 480), CGSize(width: 760, height: 540), CGSize(width: 1440, height: 900)] {
        let landscape = wide.size(in: screen)
        let portrait = tall.size(in: screen)
        #expect(landscape.height == portrait.height)
        #expect(landscape.height > 0 && landscape.height < screen.height)
        #expect(portrait.width > 0 && portrait.width <= landscape.width)
        #expect(landscape.width < screen.width)
    }
}

@Test func viewerRetainsOriginalTitleAndStackNameWithoutRepeatingDisplayTitle() {
    let row = viewerRow("原始海报.png", fields: ["stackName": "春季设计", "providerTitle": "新版海报"])
    let session = CollectionViewerSession(rows: [row], start: row.id)
    let caption = session.caption(for: row)
    let labels = [row.displayCollectionTitle, caption]
    #expect(labels.contains { $0.contains(row.title) })
    #expect(labels.contains { $0.contains("春季设计") })
    #expect(!caption.contains(row.displayCollectionTitle))
}

@Test func viewerRestrictsEditingToCompleteStacks() {
    let a = viewerRow("设计.png")
    let b = viewerRow("说明.pdf")
    let c = viewerRow("演示.mov")
    let d = viewerRow("文稿", stack: nil)
    let all = [a, b, c, d]
    let session = CollectionViewerSession(rows: [b, a, c], start: b.id)
    #expect(session.isCompleteStack(in: all))
    #expect(!session.isCompleteStack(in: []))
    #expect(!session.isCompleteStack(in: [a, b, viewerRow("新加入")]))
    for rows in [[a, b], [b], [a, b, d], [a, a, b], [d, viewerRow("其他", stack: nil)]] {
        #expect(!CollectionViewerSession(rows: rows, start: a.id).isCompleteStack(in: all))
    }
}

@Test func viewerKeepsLatestEditsWhenSwitchingOrReordering() throws {
    let a = viewerRow("图.png", kind: .image)
    let b = viewerRow("文字", kind: .text)
    var session = CollectionViewerSession(rows: [a, b], start: b.id)
    var fields = b.values
    fields["annotation"] = "本地想法"
    let edited = WorkspaceRecord(id: b.id, revision: 2, title: b.title, subtitle: "", values: fields)
    fields["tags"] = "研究"
    let tagged = WorkspaceRecord(id: b.id, revision: 3, title: b.title, subtitle: "", values: fields)
    session.refresh(from: [edited, a], detail: nil)
    #expect(session.current == edited)
    session.refresh(from: [], detail: tagged)
    session.refresh(from: [b, a], detail: edited)
    #expect(session.current == tagged && session.rows == [a, tagged])
    session.advance(1)
    #expect(session.current == a)
    #expect(session.moving(b.id, to: 0) == [tagged, a])
}

@Test func viewerSelectionFollowsReorderingAndRemoval() throws {
    let a = viewerRow("海报.png")
    let b = viewerRow("报价.pdf")
    let c = viewerRow("录音.m4a")
    var session = CollectionViewerSession(rows: [a, b, c], start: c.id)
    #expect(session.current == c)
    session.advance(1)
    #expect(session.current == a)
    session.advance(-1)
    #expect(session.current == c)
    let coverFirst = try #require(session.moving(c.id, to: 0))
    #expect(coverFirst == [c, a, b])
    #expect(session.rows == [a, b, c])
    session.accept(coverFirst)
    #expect(session.current == c)
    #expect(session.index == 0)
    #expect(session.moving(a.id, to: 2) == [c, b, a])
    #expect(session.moving(c.id, to: -1) == nil)
    #expect(session.moving(c.id, to: 3) == nil)
    session.select(b.id)
    session.accept([c, a])
    #expect(session.current == a)
    session.accept([c])
    session.advance(-1)
    #expect(session.current == c)
    session.accept([])
    session.advance(1)
    #expect(session.current == nil)
}

private actor ViewerReader: CollectionReading {
    enum Mode { case success, failure, cancel }
    let mode: Mode
    private(set) var lastExport: URL?

    init(_ mode: Mode) { self.mode = mode }
    func export(_ id: RecordID, to destination: URL) async throws {
        lastExport = destination
        try Data("临时原件".utf8).write(to: destination)
        switch mode {
        case .success: return
        case .failure: throw WorkspaceError.unavailable
        case .cancel: withUnsafeCurrentTask { $0?.cancel() }
        }
    }

    func preview(for id: RecordID) async throws -> Data? { nil }
    func folder(for id: RecordID) async throws -> URL { throw WorkspaceError.unavailable }
    func list(query: String) async throws -> [WorkspaceRecord] { [] }
    func records(keys: Set<UUID>) async throws -> [WorkspaceRecord] { [] }
    func pendingSources() async throws -> [WorkspaceRecord] { [] }
}

@Test func viewerOriginalsArePrivateAndRemovedOnRelease() async throws {
    let row = viewerRow("../../中文 文件.pdf")
    let reader = ViewerReader(.success)
    let firstDirectory: URL
    do {
        let first = try await CollectionViewerFile.load(row, reader: reader)
        let second = try await CollectionViewerFile.load(row, reader: reader)
        firstDirectory = first.url.deletingLastPathComponent()
        #expect(firstDirectory != second.url.deletingLastPathComponent())
        #expect(first.url.lastPathComponent == "preview.pdf")
        try withExtendedLifetime((first, second)) {
            let firstData = try Data(contentsOf: first.url)
            let secondData = try Data(contentsOf: second.url)
            #expect(firstData == Data("临时原件".utf8))
            #expect(secondData == firstData)
        }
    }
    #expect(!FileManager.default.fileExists(atPath: firstDirectory.path))
}

@Test func viewerExportFailureAndCancellationRemovePartialFiles() async throws {
    let row = viewerRow("预览.mov")
    let failing = ViewerReader(.failure)
    await #expect(throws: WorkspaceError.unavailable) {
        try await CollectionViewerFile.load(row, reader: failing)
    }
    let cancelled = ViewerReader(.cancel)
    await #expect(throws: CancellationError.self) {
        try await Task { try await CollectionViewerFile.load(row, reader: cancelled) }.value
    }
    for reader in [failing, cancelled] {
        let file = try #require(await reader.lastExport)
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
    }
}
