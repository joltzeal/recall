import Foundation
import RecallContracts
import Testing

/// Keep preferences isolated from the app and from concurrent tests.
private final class AISettingsStore: UserDefaults, @unchecked Sendable {
    private var values = [String: Any]()
    private let lock = NSLock()

    override func set(_ value: Any?, forKey key: String) {
        lock.withLock { values[key] = value }
    }

    override func data(forKey key: String) -> Data? {
        lock.withLock { values[key] as? Data }
    }

    func contains(_ text: String) throws -> Bool {
        try lock.withLock {
            let data = try PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
            return [.utf8, .utf16BigEndian].compactMap { text.data(using: $0) }.contains { data.range(of: $0) != nil }
        }
    }
}

private actor TagGenerator: TextGeneration {
    private(set) var requests = [String]()
    let answer: String

    init(_ answer: String = #"["展览","Swift","swift"]"#) { self.answer = answer }

    func generate(_ text: String) throws -> String {
        requests.append(text)
        return answer
    }
}

private func sample(_ title: String, _ kind: CollectionKind, values: Values = [:]) -> WorkspaceRecord {
    var fields = values
    fields["collectionKind"] = kind.rawValue
    return WorkspaceRecord(id: RecordID("bookmarks"), revision: 7, title: title, subtitle: "", values: fields)
}

private let providerAction = WritingAction(output: "provider", label: "生成规则", sourceHint: "") { values, _ in
    values["preview"] ?? "示例规则"
}

@Test func collectionAIRequiresOptInAndAllowsRepeatedRequestsAcrossRestarts() async throws {
    let store = AISettingsStore()
    let gate = CollectionAI(defaults: store)
    let ai = TagGenerator()
    #expect(!gate.enabled)
    let values = ["preview": "confidential-sample"]
    await #expect(throws: WorkspaceError.self) {
        try await gate.generate(action: providerAction, values: values, using: ai)
    }
    let request = try await providerAction.prepare(values: values, includeReference: false)
    #expect(await ai.requests.isEmpty)
    gate.settings.enabled = true
    _ = try await gate.generate(action: providerAction, values: values, using: ai)
    #expect(await ai.requests == [request.text])
    #expect(try !store.contains("confidential-sample"))
    let reopened = CollectionAI(defaults: store)
    #expect(reopened.enabled)
    for _ in 0..<12 {
        _ = try await reopened.generate(action: providerAction, values: values, using: ai)
    }
    let plan = try await CollectionAIPlan.prepare(rows: [sample("文本", .text)], settings: reopened.settings)
    #expect(try await reopened.suggestTags(for: plan, using: ai) == ["展览", "Swift"])
    #expect(await ai.requests.count == 14)
}

@Test func collectionAIMediaIsLocalByDefaultAndSamplesOnlyTitlesOnce() async throws {
    let store = AISettingsStore()
    let gate = CollectionAI(defaults: store)
    let ai = TagGenerator()
    gate.settings.enabled = true
    let rows = (0..<100).map { index in
        sample("内部样本\(index).png", .image, values: [
            "assetText": "禁止上传 OCR", "assetHash": "private-hash", "thought": "private-thought",
            "path": "/private/photos", "body": "private-body", "projectID": "private-project"
        ])
    }
    let media = rows + [sample("音频", .audio), sample("视频", .video), sample("文档", .pdf)]
    await #expect(throws: WorkspaceError.self) {
        try await CollectionAIPlan.prepare(rows: media, settings: gate.settings)
    }
    gate.settings.includeMediaTitles = true
    gate.settings.sampleLimit = 100
    let preview = try await CollectionAIPlan.prepare(rows: rows + rows, settings: gate.settings)
    #expect(preview.selected.count == 100)
    #expect(preview.sampleCount == 5)
    #expect(preview.request.text.components(separatedBy: "内部样本").count == 6)
    #expect(!preview.request.text.contains("禁止上传"))
    #expect(!preview.request.text.contains("private"))
    #expect(await ai.requests.isEmpty)
    let result = try await gate.suggestTags(for: preview, using: ai)
    #expect(result == ["展览", "Swift"])
    #expect(preview.edits(adding: result).count == 100)
    let again = try await CollectionAIPlan.prepare(rows: rows.reversed(), settings: gate.settings)
    #expect(gate.cachedTags(for: again) == result)
    #expect(try await gate.suggestTags(for: again, using: ai) == result)
    #expect(await ai.requests == [preview.request.text])
    #expect(try !store.contains("内部样本"))
    #expect(try !store.contains("展览"))
    gate.settings.enabled = false
    #expect(gate.cachedTags(for: preview) == nil)
    await #expect(throws: WorkspaceError.self) { try await gate.suggestTags(for: again, using: ai) }
}

@Test func collectionAIFiltersAndAppendsOnlyChangedTagsWithRevision() async throws {
    let gate = CollectionAI(defaults: AISettingsStore())
    gate.settings.enabled = true
    gate.settings.untaggedOnly = true
    let ai = TagGenerator()
    let note = sample("展厅", .text, values: ["body": String(repeating: "展览", count: 20_000)])
    let old = sample("不采样", .web, values: ["tags": "SWIFT  设计", "rating": "4", "stackID": "old-stack"])
    let link = sample("示例网页", .web, values: ["url": "https://example.com/?secret", "sourceDescription": "艺术史"])
    let plan = try await CollectionAIPlan.prepare(rows: [old, note, link, note], settings: gate.settings)
    #expect(plan.eligible.map(\.id) == [note.id, link.id])
    #expect(plan.request.text.contains("艺术史"))
    #expect(!plan.request.text.contains("不采样"))
    #expect(!plan.request.text.contains("secret"))
    #expect(plan.request.text.utf8.count < 2_000)
    #expect(plan.edits(adding: ["展览"]).count == 2)
    let drafts = plan.edits(adding: ["Swift", "展览"], toAll: true)
    #expect(drafts.count == 3)
    let edited = try #require(drafts.first { $0.id == old.id })
    #expect(edited.expectedRevision == old.revision)
    #expect(edited.values["tags"] == "SWIFT  设计 展览")
    #expect(edited.values["rating"] == "4")
    #expect(edited.values["stackID"] == "old-stack")
    #expect(drafts.first { $0.id == note.id }?.values["body"] == note.values["body"])
    #expect(plan.edits(adding: ["swift"], toAll: true).count == 2)
    gate.settings.untaggedOnly = false
    await #expect(throws: WorkspaceError.self) { try await gate.suggestTags(for: plan, using: ai) }
    #expect(await ai.requests.isEmpty)
}

@Test func collectionAIMalformedResponseIsNeverAppliedOrCached() async throws {
    let gate = CollectionAI(defaults: AISettingsStore())
    gate.settings.enabled = true
    let plan = try await CollectionAIPlan.prepare(rows: [sample("标题", .text)], settings: gate.settings)
    let broken = TagGenerator(#"["正常","/private/path"]"#)
    await #expect(throws: WorkspaceError.self) { try await gate.suggestTags(for: plan, using: broken) }
    #expect(gate.cachedTags(for: plan) == nil)
    #expect(try await gate.suggestTags(for: plan, using: TagGenerator()) == ["展览", "Swift"])
}

@Test func collectionAIRejectsOverlappingRequestsAndDropsCancelledReplies() async throws {
    struct InterruptingProvider: TextGeneration {
        let gate: CollectionAI
        let competing: TagGenerator

        func generate(_ text: String) async throws -> String {
            await #expect(throws: WorkspaceError.self) {
                try await gate.generate(action: providerAction, values: [:], using: competing)
            }
            withUnsafeCurrentTask { $0?.cancel() }
            return #"["迟到"]"#
        }
    }
    let gate = CollectionAI(defaults: AISettingsStore())
    gate.settings.enabled = true
    let plan = try await CollectionAIPlan.prepare(rows: [sample("资料", .text)], settings: gate.settings)
    let competing = TagGenerator()
    let interrupted = Task {
        try await gate.suggestTags(for: plan, using: InterruptingProvider(gate: gate, competing: competing))
    }
    await #expect(throws: CancellationError.self) { try await interrupted.value }
    #expect(gate.cachedTags(for: plan) == nil)
    #expect(await competing.requests.isEmpty)
    _ = try await gate.generate(action: providerAction, values: [:], using: competing)
    #expect(await competing.requests.count == 1)
}
