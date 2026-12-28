import Foundation
import RecallContracts
@testable import RecallDesignSystem
import Testing

private func material(_ values: Values, updated: Date? = nil) -> WorkspaceRecord {
    WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "收藏", subtitle: "",
                    values: values, updated: updated)
}

@Test func collectionFiltersIntersectOnIndividualRecordsPreservingSearchOrder() {
    let project = UUID().uuidString
    let fields: Values = [
        "collectionFolder": "工作/设计/参考", "projectID": project, "stackID": "stack",
        "rating": "5", "assetName": "配色.PnG", "collectionKind": "image", "tags": "配色 UI",
        "autoTags": "界面", "providerTags": "示例 忽略", "excludedTags": "忽略", "batchID": "batch",
        "providerName": "设计", "provider.style": "简洁", "provider.year": "2026"
    ]
    let first = material(fields)
    let second = material(fields)
    var filters = CollectionFilters()
    filters.tags = ["ui", "界面", "示例"]
    filters.excludedTags = ["不用", "忽略"]
    filters.folder = "/工作/设计/"
    filters.project = project
    filters.stacked = true
    filters.batch = "batch"
    filters.rating = 4
    filters.formats = ["PNG", "JPG"]
    filters.kinds = ["image"]
    filters.sources = ["本地文件"]
    filters.attributes = ["providerName": ["设计"], "provider.style": ["简洁", "自然"], "provider.year": ["2026"]]
    let mismatches = [
        "collectionFolder": "工作/设计师", "projectID": "", "stackID": "", "rating": "3",
        "tags": "配色", "autoTags": "不用 界面", "providerTags": "", "batchID": "",
        "provider.style": "卡通", "provider.year": "2024", "assetName": "截图.gif", "collectionKind": "video"
    ]
    let others = mismatches.map { key, value in material(fields.merging([key: value]) { _, new in new }) }
    let rows = [first, second] + others
    #expect(filters.apply([second] + others + [first], all: rows) == [second, first])
    for facet in CollectionFacet.allCases { filters.clear(facet) }
    #expect(filters.isEmpty)
    #expect(filters.apply(rows, all: rows) == rows)
}

@Test func collectionDuplicateFilterUsesEntireLibraryAndIgnoresAbsentHashes() {
    let one = material(["assetHash": "ab12", "batchID": "a"])
    let two = material(["assetHash": "AB12", "batchID": "b"])
    let unique = material(["assetHash": "cd34"])
    let unknown = material(["assetHash": ""])
    let other = material([:])
    let all = [one, two, unique, unknown, other]
    var filters = CollectionFilters()
    filters.duplicates = true
    #expect(filters.apply([two, unknown, unique], all: all) == [two])
    filters.duplicates = false
    #expect(filters.apply(all, all: all) == [unique, unknown, other])
    filters.duplicates = nil
    filters.untagged = true
    filters.folder = ""
    filters.project = ""
    filters.rating = 0
    filters.stacked = false
    let excluded = [material(["tags": "文字"]), material(["collectionFolder": "一级"]),
                    material(["projectID": "p"]), material(["rating": "2"]), material(["stackID": "g"])]
    #expect(filters.apply(all + excluded, all: all + excluded) == all)
}

@Test func collectionNumericBoundsAndLegacyAspect() {
    var filters = CollectionFilters()
    filters.size = CollectionBounds(maximum: 1024)
    filters.width = CollectionBounds(minimum: 1920)
    filters.height = CollectionBounds(minimum: 1080, maximum: 1080)
    filters.duration = CollectionBounds(minimum: 0.5, maximum: 60)
    filters.shape = .custom
    filters.ratio = 16 / 9
    let fields: Values = ["assetWidth": "1920", "assetHeight": "1080", "assetSize": "1024",
                          "assetDuration": "0.5"]
    let valid = material(fields)
    let mismatches = ["assetWidth": "2000", "assetHeight": "", "assetSize": "1025",
                      "assetDuration": "NaN"]
    let rows = [valid] + mismatches.map { key, value in material(fields.merging([key: value]) { _, new in new }) }
    #expect(filters.apply(rows, all: rows) == [valid])
    filters = CollectionFilters()
    filters.shape = .long
    let old = material(["previewAspect": "0.25"])
    #expect(filters.apply([old, valid], all: [old, valid]) == [old])
}

@Test func collectionTagModesMoveSelectionsAcrossCaseVariants() async {
    var filters = CollectionFilters()
    filters.untagged = true
    filters.toggleTag("UI", excluding: false)
    #expect(!filters.untagged && filters.tags == ["UI"])
    filters.toggleTag("ui", excluding: true)
    #expect(filters.tags.isEmpty && filters.excludedTags == ["ui"])
    filters.toggleTag("Ui", excluding: true)
    #expect(filters.isEmpty)

    let rows = [material(["tags": "UI 界面设计"]), material(["tags": "ui 设计稿"])]
    let options = await CollectionFilterOption.options(.tag, rows: rows, projects: [])
    #expect(options.count == 3)
    let chinese = await CollectionFilterOption.matching(" 设计 ", in: options)
    #expect(chinese.map(\.title) == ["界面设计", "设计稿"])
    let latin = await CollectionFilterOption.matching("Ui", in: options)
    #expect(latin.count == 1)
}

@Test func collectionTimeFiltersUseBatchDatesCalendarBoundariesAndLegacyUpdates() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 10)))
    let midnight = calendar.startOfDay(for: now)
    let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: midnight))
    let older = try #require(calendar.date(byAdding: .month, value: -1, to: now))
    let a = material(["batchDate": String(older.timeIntervalSince1970)], updated: now)
    let b = material([:], updated: yesterday)
    let c = material([:], updated: midnight)
    let rows = [a, b, c]
    var filters = CollectionFilters()
    filters.period = .previousMonth
    #expect(filters.apply(rows, all: rows, now: now, calendar: calendar) == [a])
    filters.period = .week
    #expect(filters.apply(rows, all: rows, now: now, calendar: calendar) == [b, c])
    filters.period = .custom
    filters.firstDay = yesterday
    filters.lastDay = yesterday
    #expect(filters.apply(rows, all: rows, now: now, calendar: calendar) == [b])
}

@Test func collectionFilterOptionsIncludeAncestorsAndDynamicAttributes() async {
    let row = material(["collectionFolder": "素材/角色/造型", "provider.name": "松树",
                        "providerName": "植物", "url": "https://example.com/demo", "tags": "UI ui"])
    let rows = [row, row]
    let folders = await CollectionFilterOption.options(.folder, rows: rows, projects: [])
    #expect(folders.map(\.value) == ["", "素材", "素材/角色", "素材/角色/造型"])
    let provider = await CollectionFilterOption.options(.provider, rows: rows, projects: [])
    #expect(Set(provider.map(\.field)) == ["provider.name", "providerName"])
    let sources = await CollectionFilterOption.options(.source, rows: rows, projects: [])
    #expect(sources.map(\.value) == ["example.com"])
    let batch = await CollectionFilterOption.options(.batch, rows: rows, projects: [])
    #expect(batch.map(\.value) == [""])
}

@Test func formatsFollowSavedLinksAndFileExtensions() async {
    let repo = material(["url": "https://github.com/example/recall"])
    let issue = material(["url": "https://github.com/example/recall/issues/3"])
    let post = material(["url": "https://x.com/halal_lab/status/2137072046148624426"])
    let old = material(["url": "https://twitter.com/Lin/status/12", "meta.resource": "网页"])
    let profile = material(["url": "https://x.com/Lin"])
    let page = material(["url": "https://example.org/guide", "meta.resource": "文章"])
    let file = material(["assetName": "示例.PnG", "collectionKind": "image"])
    let rows = [repo, issue, post, old, profile, page, file]
    let options = await CollectionFilterOption.options(.format, rows: rows, projects: [])
    #expect(options.map(\.value) == ["GitHub", "GitHub 仓库", "GitHub Issue", "X 推文", "X 主页", "文章", "PNG", "URL"].sorted())
    let local = await CollectionFilterOption.options(.format, rows: [file], projects: [])
    #expect(local.map(\.value) == ["PNG"])
    var filters = CollectionFilters()
    filters.formats = ["GitHub"]
    #expect(filters.apply(rows, all: rows) == [repo, issue])
    filters.formats = ["X 推文", "PNG"]
    #expect(filters.apply(rows, all: rows) == [post, old, file])
    filters.formats = ["URL"]
    #expect(filters.apply(rows, all: rows) == Array(rows.dropLast()))
}

private final class FilterMemoryDefaults: UserDefaults, @unchecked Sendable {
    private var data = [String: Data]()
    override func set(_ value: Any?, forKey key: String) { data[key] = value as? Data }
    override func data(forKey key: String) -> Data? { data[key] }
}

@MainActor @Test func collectionPinnedFacetsPersistAcrossWindows() {
    let storage = FilterMemoryDefaults()
    let first = CollectionFilterStore(defaults: storage)
    let other = CollectionFilterStore(defaults: storage)
    first.toggle(.batch)
    first.move(.batch, by: -1)
    other.refresh()
    #expect(other.pinned == [.tag, .folder, .shape, .rating, .batch, .format])
    other.reset()
    first.refresh()
    #expect(first.pinned == CollectionFacet.defaults)
}

@MainActor @Test func collectionLegacyPinsIgnoreRetiredConditions() throws {
    let storage = FilterMemoryDefaults()
    let key = "Recall.collection.filters.v1"
    let folders = [["name": "参考", "query": "海报", "filters": ["colors": [0x334455]]]] as [[String: Any]]
    let legacy = try JSONSerialization.data(withJSONObject: [
        "pinned": ["batch", "color", "tag", "folder"], "folders": folders
    ])
    storage.set(legacy, forKey: key)
    let store = CollectionFilterStore(defaults: storage)
    #expect(store.pinned == [.batch, .tag, .folder])
    #expect(storage.data(forKey: key) == legacy)
    store.toggle(.kind)
    let rewritten = try #require(storage.data(forKey: key))
    #expect(!String(decoding: rewritten, as: UTF8.self).contains("color"))
    #expect(!String(decoding: rewritten, as: UTF8.self).contains("folders"))
    let reopened = CollectionFilterStore(defaults: storage)
    #expect(reopened.pinned == [.batch, .tag, .folder, .kind])

    let onlyPin = try JSONSerialization.data(withJSONObject: ["pinned": ["color"], "folders": folders])
    storage.set(onlyPin, forKey: key)
    reopened.refresh()
    #expect(reopened.pinned.isEmpty)
}
