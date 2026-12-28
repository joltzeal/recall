import Foundation
import RecallContracts
import RecallComposition
@testable import RecallPlatform
import Testing

private final class RulePreferences: UserDefaults {
    private var storage = [String: Any]()
    override func set(_ value: Any?, forKey key: String) { storage[key] = value }
    override func data(forKey key: String) -> Data? { storage[key] as? Data }
}

private let articleRule = """
    {"name":"杂志","domain":"*.example.org","path":"/posts/*","category":"阅读",
     "fields":{"作者":"meta.author","栏目":"meta.section"},"tags":["设计"],"tagSources":["meta.author"],
     "cardTitle":"sourceTitle","cardSubtitle":"meta.published"}
    """

@Test func collectionRuleRestrictsMatchingAndSelectors() throws {
    let rule = try CollectionRule.parse(articleRule)
    let values = ["url": "https://CN.example.org/posts/42?q=red", "meta.author": "小林", "thought": "个人想法"]
    let output = try #require(rule.preview(values))
    #expect(output["provider.作者"] == "小林")
    #expect(output["provider.栏目"] == nil)
    #expect(output["providerTags"] == "设计 小林")
    #expect(output["thought"] == nil)
    for wrong in ["example.org/posts/1", "badexample.org/posts/1", "cn.example.org.evil/posts/1",
                  "cn.example.org/postscript/1", "cn.example.org/other?next=/posts/1"] {
        #expect(rule.preview(["url": "https://" + wrong]) == nil)
    }
    for rejected in [
        #"{"name":"空"}"#,
        #"{"name":"过宽","domain":"*"}"#,
        #"{"name":"路径","path":"/*","kind":"web"}"#,
        #"{"name":"命令","kind":"file","script":"unexpected"}"#,
        #"{"name":"正文","kind":"image","cardTitle":"assetText"}"#,
        #"{"name":"敏感字段","kind":"web","fields":{"密钥":"meta.private"}}"#,
        #"{"name":"越界","kind":"pdf","fields":{"a.b":"assetSize"}}"#,
        String(repeating: " ", count: 8193) + articleRule
    ] {
        #expect(throws: WorkspaceError.self) { try CollectionRule.parse(rejected) }
    }
}

@Test func collectionRuleRegistryRestoresHistoryChecksVersionsAndDisables() throws {
    let defaults = RulePreferences()
    let first = CollectionRuleRegistry(defaults: defaults)
    let another = CollectionRuleRegistry(defaults: defaults)
    let original = try first.save(CollectionRule.parse(articleRule))
    #expect(try another.entries() == [original])
    var next = original.rule
    next.category = "新分类"
    let edited = try another.save(next, replacing: original)
    #expect(throws: WorkspaceError.conflict) { try first.save(original.rule, replacing: original) }
    #expect(throws: WorkspaceError.conflict) { try first.remove(original) }
    let restored = try first.save(#require(edited.history.first), replacing: edited, enabled: false)
    #expect(restored.version == 3)
    #expect(restored.rule == original.rule)
    #expect(restored.id == original.id)
    #expect(try another.entries().first?.enabled == false)
    try another.remove(restored)
    #expect(try first.entries().isEmpty)
}

@Test func collectionRuleAppliesAfterWebReadAndClearsReplacedMetadata() async throws {
    let client = PublicReader { url, _ in
        if url.path == "/other" { return PublicResponse(status: 404, data: Data(), mime: "") }
        let html = """
            <html><head><title>新刊</title><meta name="author" content="小林">
            <meta property="article:section" content="建筑漫游"><meta property="article:published_time" content="2025-01-02">
            <meta name="csrf-token" content="excluded"></head><body>城市记录</body></html>
            """
        return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html")
    }
    var workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil,
                                              providers: [WebProvider(client: client)])
    workspace.collectionRules = CollectionRuleRegistry(defaults: RulePreferences())
    var draft = try await workspace.collectionDraft(.text("https://cn.example.org/posts/42"))
    draft.values["title"] = "自定标题"
    draft.values["tags"] = "私藏"
    let saved = try await workspace.save(draft)
    #expect(saved.values["providerName"] == nil)
    let rule = try CollectionRule.parse(articleRule)
    let entry = try workspace.collectionRules.save(rule)
    let applied = try await workspace.save(Draft(editing: completedWeb(workspace, saved.id)))
    #expect(applied.values["providerID"] == entry.id.uuidString)
    #expect(applied.values["providerCategory"] == "阅读")
    #expect(applied.values["sourceTitle"] == "新刊")
    let updated = try await completedWeb(workspace, workspace.processWeb(applied, analyze: false, refresh: true).id)
    #expect(updated.title == "自定标题")
    #expect(updated.values["tags"] == "私藏")
    #expect(updated.values["providerTitle"] == "新刊")
    #expect(updated.values["providerSubtitle"] == "2025-01-02")
    #expect(updated.values["provider.作者"] == "小林")
    #expect(updated.values["provider.栏目"] == "建筑漫游")
    #expect(!updated.values.values.contains("excluded"))
    #expect(try await workspace.search("建筑漫游").map(\.id) == [updated.id])
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(Draft(editing: applied)) }
    var moved = Draft(editing: updated)
    moved.values["url"] = "https://cn.example.org/other"
    let changed = try await workspace.save(moved)
    #expect(!changed.values.keys.contains { $0.hasPrefix("provider") || $0.hasPrefix("meta.") })
    #expect(try await workspace.search("建筑漫游").isEmpty)
}

@Test func collectionRuleFilePreviewPriorityAndFallback() async throws {
    var workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    workspace.collectionRules = CollectionRuleRegistry(defaults: RulePreferences())
    let generic = try CollectionRule.parse(#"{"name":"所有文件","kind":"file"}"#)
    let custom = try CollectionRule.parse("""
        {"name":"工程文件","extensions":["myfmt"],"fields":{"格式":"extension"},"cardTitle":"assetName"}
        """)
    try workspace.collectionRules.save(generic)
    let entry = try workspace.collectionRules.save(custom)
    let draft = try await workspace.collectionDraft(.data(Data([0, 1, 2]), name: "原件.MYFMT"))
    let preview = try #require(custom.preview(draft.values))
    #expect(preview["provider.格式"] == "myfmt")
    #expect(try await workspace.list("bookmarks", query: "").isEmpty)
    let saved = try await workspace.save(draft)
    #expect(saved.values["providerName"] == "工程文件")
    #expect(saved.values["providerTitle"] == "原件.MYFMT")
    try workspace.collectionRules.save(custom, replacing: entry, enabled: false)
    let fallback = try await workspace.save(Draft(editing: saved))
    #expect(fallback.values["providerName"] == "所有文件")
    #expect(fallback.values["provider.格式"] == nil)
}

@Test func collectionRuleAIUsesPreviewAndOnlySelectedStructure() async throws {
    struct Generator: TextGeneration {
        let expected: String
        func generate(_ text: String) async throws -> String {
            #expect(text == expected)
            return articleRule
        }
    }
    let sample = WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "私密标题", subtitle: "",
                                 values: ["url": "https://cn.example.org/private/token.secret?token=hidden",
                                          "thought": "私密备注", "sourceText": "私密正文", "meta.author": "私密姓名"])
    let values = try CollectionRule.generationInput(sample: sample, intent: "提取栏目")
    let request = try await CollectionRule.generate.prepare(values: values, includeReference: false)
    #expect(request.text.contains("cn.example.org"))
    #expect(!request.text.contains("私密"))
    #expect(!request.text.contains("secret"))
    #expect(!request.text.contains("hidden"))
    let gate = CollectionAI(defaults: RulePreferences())
    let generator = Generator(expected: request.text)
    await #expect(throws: WorkspaceError.self) {
        try await gate.generate(action: CollectionRule.generate, values: values, using: generator)
    }
    gate.settings.enabled = true
    let reply = try await gate.generate(action: CollectionRule.generate, values: values, using: generator)
    #expect(try CollectionRule.parse(reply).name == "杂志")
}
