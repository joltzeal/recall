import AppKit
import SwiftUI
import Foundation
import GRDB
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem
@testable import RecallPlatform
@testable import RecallShell
import Testing

private final class WebMemory: UserDefaults {
    private let lock = NSLock()
    private var entries = [String: Any]()
    override func set(_ value: Any?, forKey key: String) { lock.withLock { entries[key] = value } }
    override func data(forKey key: String) -> Data? { lock.withLock { entries[key] as? Data } }
}

private actor WebWriter: TextGeneration {
    private(set) var calls = 0
    func generate(_ text: String) throws -> String {
        calls += 1
        #expect(!text.contains("私人备注"))
        #expect(!text.contains("目录保密"))
        if text.contains("Markdown 项目调研报告") { return "## 验证结论\n见仓库资料" }
        return """
        {"summary":"云杉数据库资料","category":"工具","tags":["DB","db","Swift"],"topics":["数据存储"],"technologies":["Swift"],"uses":["本地查询"],"highlights":["增量检索"],"aliases":["嵌入式存储"]}
        """
    }
}

private struct WebJudge: DecisionServing {
    var fail = false
    func evaluate(_ input: DecisionInput) async throws -> WebVerdict {
        if fail { throw WorkspaceError.invalid("模拟判断失败") }
        #expect(input.resource["sourceText"] == nil)
        #expect(input.resource["thought"] == nil)
        let matches = input.projects.map { project in
            #expect(project["path"] == nil && project["next"] == nil && project["document"] == nil)
            #expect(project["name"] != "未授权")
            return ProjectMatch(topic: 0.95, useful: project["name"] == "候选" ? 0.70 : 0.96, focus: 0.7)
        }
        return WebVerdict(matches: matches, importance: 1.7, research: 1.88, covered: false)
    }
}

private struct WebFixture: ContentProvider {
    let name = "测试站点"
    func supports(_ url: URL) -> Bool { true }
    func read(_ url: URL) async throws -> SourceMaterial {
        SourceMaterial(title: "云杉", description: "数据库", text: "简短的公开资料", keywords: ["检索"])
    }
}

private func webSpace(file: URL? = nil, fail: Bool = false, ai: any TextGeneration = WebWriter(),
                      provider: any ContentProvider = WebFixture()) throws -> Workspace {
    let preferences = WebMemory()
    let gate = CollectionAI(defaults: preferences)
    let options = WebPreferences(defaults: preferences)
    options.policy.matchProjects = true
    options.policy.aliases = "数据库=DB,Database"
    return try Composition.assemble(Composition.builtins, file: file, ai: ai, embedding: nil, providers: [provider],
                                    decision: WebJudge(fail: fail), collectionAI: gate, webSettings: options)
}

private let sampleURL = "https://github.com/example/spruce"

func completedWeb(_ w: Workspace, _ id: RecordID) async throws -> WorkspaceRecord {
    for _ in 0..<200 {
        if let row = try await w.collectionReader?.records(keys: [id.key]).first, !row.needsWebWork { return row }
        try await Task.sleep(for: .milliseconds(15))
    }
    throw WorkspaceError.invalid("处理超时")
}

@Test(.timeLimit(.minutes(1))) func webCaptureQueueLinksIndexesAndRestarts() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "test.sqlite")
    let writer = WebWriter()
    let w = try webSpace(file: file, ai: writer)
    var projects = [WorkspaceRecord]()
    for name in ["云杉", "数据存储", "候选", "未授权"] {
        let project = try await w.save(Draft(new: "projects", values: [
            "name": name, "path": "/目录保密/" + name, "next": "下一步", "document": "保密文档", "goal": "数据库"
        ]))
        projects.append(project)
    }
    w.webSettings.policy.projects = Set(projects.prefix(3).map(\.id.key))
    var pending = try await w.collectionDraft(.text(sampleURL))
    pending.values["thought"] = "私人备注"
    pending.values["tags"] = "私人"
    let changes = await w.reading.changes()
    let first = try await w.save(pending)
    let row = try await completedWeb(w, first.id)
    #expect(row.values["webIssue"] == nil)
    #expect(row.values["sourceText"] == nil)
    #expect(row.cardExcerpt == "云杉数据库资料")
    #expect(row.collectionTags.contains("数据库"))
    #expect(row.collectionTags.contains("私人"))
    #expect(row.webSuggestions.map(\.id) == [projects[2].id.key])
    #expect(row.resourceProjects == Set(projects.prefix(2).map(\.id.key)))
    let marker = RecordID("bookmarks")
    var completions = [Set<UUID>]()
    for await change in changes {
        if change.id == marker { break }
        if change.id == row.id && change.state == .finished {
            completions.append(change.linked)
            await w.reading.updated(marker)
        }
    }
    #expect(completions == [row.resourceProjects])
    #expect(row.suggestsResearch)
    #expect(await writer.calls == 1)
    #expect(try await w.list("inbox", query: "").isEmpty)
    #expect(try await w.feature(.inbox)?.badgeCount?() == 0)
    #expect(try await w.search("增量检索", project: .project(projects[1].id.key)).map(\.id) == [row.id])
    #expect(try await w.projectMaterials(for: projects[0].id).first?.text.contains("云杉数据库资料") == true)
    let restarted = try webSpace(file: file)
    let loaded = try #require(try await restarted.search("嵌入式存储").first)
    #expect(loaded.resourceLinks == row.resourceLinks && loaded.suggestsResearch)
    let reversed = try await restarted.undoWebLinks(loaded, projects: row.resourceProjects)
    #expect(reversed.resourceProjects.isEmpty && reversed.rejectedProjects == row.resourceProjects)
    #expect(reversed.webSuggestions == row.webSuggestions)
    let restored = try await w.changeResource(reversed, project: projects[1].id.key, origin: .manual)
    let undone = try await w.changeResource(restored, project: projects[0].id.key, origin: nil)
    await #expect(throws: WorkspaceError.conflict) {
        try await w.changeResource(row, project: projects[0].id.key, origin: .manual)
    }
    let rematched = try await w.matchWebPage(undone)
    #expect(!rematched.resourceProjects.contains(projects[0].id.key))
    let accepted = try await w.changeResource(rematched, project: projects[2].id.key, origin: .accepted)
    var replacement = Draft(editing: accepted)
    replacement.values["url"] = "https://example.org/replaced"
    let changed = try await w.save(replacement)
    #expect(changed.resourceProjects == [projects[1].id.key, projects[2].id.key])
    #expect(changed.values["webCategory"] == nil && changed.values["insight"] == nil)
    #expect(!changed.hasWebSuggestion)
}

@Test func webCaptureFailurePreservesAnalysisAndResearchIsReviewed() async throws {
    let w = try webSpace(fail: true)
    var draft = try w.quickDraft(sampleURL)
    draft.analyzeWebPage = true
    let saved = try await w.save(draft)
    let row = try await completedWeb(w, saved.id)
    #expect(row.values["webIssue"] == "模拟判断失败")
    #expect(row.webFailureStage == L10n.text("项目匹配失败"))
    #expect(row.webFailureDate != nil)
    #expect(row.values["insight"] == "云杉数据库资料")
    #expect(!row.hasWebSuggestion)
    let project = try await w.createWebProject(row, name: "云杉调研", goal: "本地检索")
    let updated = try #require(try await w.collectionReader?.records(keys: [row.id.key]).first)
    #expect(updated.resourceProjects.contains(project.id.key))
    #expect(project.projectStage == .planned)
    #expect(try await w.createWebProject(updated, name: "另一个", goal: "").id == project.id)
    #expect(try await w.list("projects", query: "").count == 1)
    let report = try await w.researchWeb(updated, project: project, includeCode: true, includeFacts: false)
    #expect(try await w.search("验证结论").isEmpty)
    #expect(report.values["document"]?.contains(sampleURL) == true)
    _ = try await w.save(report)
    #expect(try await w.search("验证结论").map(\.id) == [project.id])
}

@Test func webCaptureLocalTunnelSkipsDNSAndRespectsProxyExceptions() throws {
    let url = try #require(URL(string: "https://example.org/"))
    let excluded = try PublicReader.redirect(from: url, location: "https://skip.example.org/")
    let settings: [String: Any] = ["HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": 7890,
                                   "ExceptionsList": ["skip.example.org"]]
    let config = URLSessionConfiguration.ephemeral
    try WebAddress.configure(config, for: url, settings: settings as CFDictionary) { _ in
        Issue.record("本机代理应直接接收域名")
        throw URLError(.cannotFindHost)
    }
    #expect(config.proxyConfigurations.count == 1)
    #expect(config.proxyConfigurations.first?.allowFailover == false)
    #expect(throws: WorkspaceError.self) {
        try WebAddress.configure(.ephemeral, for: excluded, settings: settings as CFDictionary) { _ in [.virtual] }
    }
    for raw in ["https://127.0.0.1", "https://host.local", "https://example.org:8443", "http://example.org"] {
        let invalid = try #require(URL(string: raw))
        #expect(throws: WorkspaceError.self) {
            try WebAddress.configure(.ephemeral, for: invalid, settings: settings as CFDictionary) { _ in [.internet] }
        }
    }
    for replacement in [["HTTPSProxy": "10.0.0.1"], ["HTTPSPort": 0], ["HTTPSEnable": 0]] as [[String: Any]] {
        let invalid = settings.merging(replacement) { _, new in new }
        #expect(throws: WorkspaceError.self) {
            try WebAddress.configure(.ephemeral, for: url, settings: invalid as CFDictionary) { _ in [.virtual] }
        }
    }
}

@Test func webCaptureDirectConnectionChecksDestination() throws {
    let url = try #require(URL(string: "https://example.org/"))
    let config = URLSessionConfiguration.ephemeral
    try WebAddress.configure(config, for: url, settings: nil) { _ in try WebAddress.resolve("8.8.8.8") }
    #expect(config.proxyConfigurations.isEmpty)
    for ip in ["198.18.0.1", "198.19.255.254"] {
        #expect(try WebAddress.resolve(ip) == [.virtual])
    }
    for ip in ["127.0.0.1", "192.168.1.2", "10.0.0.1", "172.16.0.1", "169.254.1.2", "::1", "fc00::1", "fe80::1"] {
        #expect(try WebAddress.resolve(ip) == [.restricted])
    }
    for addresses: Set<WebAddress> in [[.virtual], [.restricted], [.virtual, .restricted], [.internet, .restricted], [.virtual, .internet]] {
        #expect(throws: WorkspaceError.self) {
            try WebAddress.configure(config, for: url, settings: nil) { _ in addresses }
        }
    }
}

@Test func webCaptureReadFailureSurvivesRestartAndExplicitRetryAnalyzes() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "test.sqlite")
    let writer = WebWriter()
    let broken = WebProvider(client: PublicReader { url, _ in
        throw URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url])
    })
    let workspace = try webSpace(file: file, ai: writer, provider: broken)
    var draft = try workspace.quickDraft("https://example.org/article")
    draft.analyzeWebPage = true
    let saved = try await workspace.save(draft)
    let failed = try await completedWeb(workspace, saved.id)
    #expect(failed.values["webFetchError"] == L10n.text("连接超时，请稍后重试。"))
    #expect(failed.webFailureStage == L10n.text("网页读取失败，AI 分析未开始"))
    #expect(failed.webFailureDate != nil)
    #expect(failed.values["sourceURL"] == nil)
    let restarted = try webSpace(file: file, ai: writer)
    try await restarted.resumeReading()
    let loaded = try #require(try await restarted.collectionReader?.records(keys: [saved.id.key]).first)
    #expect(loaded.webFailureDate == failed.webFailureDate)
    #expect(!loaded.needsWebWork)
    #expect(await writer.calls == 0)
    try await restarted.processWeb(loaded, analyze: true)
    let recovered = try await completedWeb(restarted, saved.id)
    #expect(recovered.webFailureStage == nil)
    #expect(recovered.values["webFailedAt"] == nil && recovered.values["webFailedJob"] == nil)
    #expect(recovered.values["insight"] == "云杉数据库资料")
    #expect(await writer.calls == 1)
    #expect(try await restarted.search("增量检索").map(\.id) == [saved.id])
}

@Test func webCaptureRollbackAndReverseHistory() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "web.sqlite")
    let w = try webSpace(file: file)
    let project = try await w.save(Draft(new: "projects", values: ["name": "云杉", "goal": "数据库"]))
    var draft = try w.quickDraft(sampleURL)
    draft.analyzeWebPage = false
    let saved = try await w.save(draft)
    let source = try await completedWeb(w, saved.id)
    #expect(source.values["webJob"] == nil && source.values["insight"] == nil)
    var request = Draft(editing: source)
    request.analyzeWebPage = true
    let work = try await w.save(request)
    let row = try await completedWeb(w, work.id)
    w.webSettings.policy.projects = [project.id.key]
    #expect(WebRanking.history(for: project, rows: [row], policy: w.webSettings.policy).count == 1)
    let candidate = try await w.matchWebPage(row, only: project.id.key)
    #expect(candidate.resourceProjects.isEmpty && candidate.webSuggestions.count == 1)
    let db = try DatabaseQueue(path: file.path)
    try await db.write { db in
        try db.execute(sql: "CREATE TRIGGER fail_link BEFORE INSERT ON knowledge_edges BEGIN SELECT RAISE(ABORT,'test'); END")
    }
    await #expect(throws: DatabaseError.self) {
        try await w.changeResource(candidate, project: project.id.key, origin: .accepted)
    }
    #expect(try await w.list("bookmarks", query: "") == [candidate])
    #expect(try await w.feature(.inbox)?.badgeCount?() == 1)
}

@Test func webCapturePreservesPreviousMatchingConsent() throws {
    let legacy = Data("""
    {"projects":[],"includeNext":true,"includeGoal":false,"autoLink":true,"research":false,
     "useJev":true,"strict":true,"aliases":"数据库=DB"}
    """.utf8)
    let policy = try JSONDecoder().decode(WebPolicy.self, from: legacy)
    #expect(policy.matchProjects && policy.includeNext && policy.strict)
    #expect(!policy.includeGoal && !policy.research && policy.aliases == "数据库=DB")
    #expect(!WebPolicy().matchProjects)
}

@Test func webCaptureDecisionWireAndThresholds() throws {
    let input = DecisionInput(resource: ["insight": "测试"], projects: [["name":"项目", "next":"整理文档"]], repository: true)
    let provider = try Magpie(model: "group/project-match")
    let body = try #require(try JSONSerialization.jsonObject(with: provider.encodeDecision(input)) as? [String: Any])
    #expect(body["model"] as? String == "group/project-match")
    let questions = try #require(body["questions"] as? [String: Any])
    #expect(questions.count == 6)
    let data = Data("""
    {"answers":{"topic0":{"type":"noul","noul":0.91},"use0":{"type":"noul","noul":0.87},
    "focus0":{"type":"noul","noul":0.4},"importance":{"type":"score","score":1.6},
    "covered":{"type":"noul","noul":0.82},"research":{"type":"score","score":1.9}}}
    """.utf8)
    let result = try Magpie.decodeDecision(data, input: input)
    #expect(result.covered)
    #expect(result.matches.first?.focus == 0.4)
    #expect(result.matches.first?.strong(strict: false) == true)
    #expect(result.matches.first?.strong(strict: true) == false)
    #expect(throws: (any Error).self) { try Magpie.decodeDecision(Data(#"{"answers":{}}"#.utf8), input: input) }
    #expect(WebTags.normalize(["DB", "Database", "iOS", "IOS"], aliases: "数据库=DB,Database") == ["数据库","iOS"])
}

@Test func webCaptureDecisionSkipsMissingNextStep() throws {
    let input = DecisionInput(resource: ["insight": "测试"], projects: [["name":"项目"]], repository: false)
    let provider = try Magpie(model: "typesafe/jev-latest")
    let body = try #require(try JSONSerialization.jsonObject(with: provider.encodeDecision(input)) as? [String: Any])
    let questions = try #require(body["questions"] as? [String: Any])
    #expect(Set(questions.keys) == ["topic0", "use0", "importance"])
    let data = Data("""
    {"answers":{"topic0":{"type":"noul","noul":0.92},"use0":{"type":"noul","noul":0.89},
    "importance":{"type":"score","score":1.6}}}
    """.utf8)
    let verdict = try Magpie.decodeDecision(data, input: input)
    #expect(verdict.matches.first?.focus == nil)
    #expect(verdict.matches.first?.strong(strict: false) == true)
}

private actor WebRequests {
    private(set) var paths = [String]()
    func record(_ url: URL) { paths.append(url.path) }
}

private func webCoverPNG(width: Int, height: Int) throws -> Data {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                        space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    let image = try #require(context.makeImage())
    return try #require(CollectionThumbnail.encode(image)?.data)
}

private struct ProposalWriter: TextGeneration {
    var expectsCode = false
    var proposals = """
    "suggestions":[null,{"action":"unknown","reason":"跳过"},{"action":"research","reason":42},
    {"action":"research","reason":"验证增量查询在离线环境中的表现。"},
    {"action":"research","reason":"重复建议"},{"action":"match","reason":"可用于本地查询。"}]
    """

    func generate(_ text: String) async throws -> String {
        #expect(text.contains("suggestions"))
        if expectsCode {
            #expect(text.contains("func lookupSpruce()") && text.contains("Sources/main.swift"))
            #expect(text.contains(sampleURL) && !text.contains("离线查询能力"))
        }
        #expect(!text.contains("导航噪声") && !text.contains("badge.png") && !text.contains("<div"))
        return """
        {"summary":"支持离线增量检索的本地数据库。","category":"工具","tags":["数据库","Swift"],\(proposals)}
        """
    }
}

@Test func webCaptureRepositorySocialImageAndTransientCode() async throws {
    let png = try webCoverPNG(width: 720, height: 360)
    let requests = WebRequests()
    let reader = PublicReader { url, _ in
        await requests.record(url)
        switch url.path {
        case "/repos/example/spruce":
            let json = #"{"name":"spruce","language":"Swift","owner":{"avatar_url":"https://example.org/avatar.png"}}"#
            return PublicResponse(status: 200, data: Data(json.utf8), mime: "application/json")
        case "/example/spruce":
            let html = """
            <html><head><title>GitHub - example/spruce: 重复简介</title>
            <meta property="og:image" content="/social.png">
            <meta property="og:description" content="Contribute to example/spruce development by creating an account on GitHub"></head>
            <body><main>导航噪声<article><div><img src="/badge.png"></div><p>离线查询能力</p></article></main></body></html>
            """
            return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html")
        case "/social.png": return PublicResponse(status: 200, data: png, mime: "image/png")
        case "/repos/example/spruce/git/trees/HEAD":
            #expect(url.query == "recursive=1")
            let json = """
            {"tree":[{"type":"blob","mode":"100644","path":"README.md","size":99,"sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"},
                     {"type":"blob","mode":"100644","path":"Sources/main.swift","size":22,"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]}
            """
            return PublicResponse(status: 200, data: Data(json.utf8), mime: "application/json")
        case "/repos/example/spruce/git/blobs/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa":
            return PublicResponse(status: 200, data: Data("func lookupSpruce() {}".utf8), mime: "text/plain")
        default:
            Issue.record("多余的头像、README 或其他图片请求")
            throw WorkspaceError.unavailable
        }
    }
    let w = try webSpace(ai: ProposalWriter(expectsCode: true), provider: RepositoryProvider(client: reader))
    w.webSettings.policy.matchProjects = false
    let draft = try BrowserCapture(address: sampleURL, title: "浏览器标题", excerpt: "私人备注").draft(in: w)
    #expect(draft.analyzeWebPage)
    let original = try await w.save(draft)
    let row = try await completedWeb(w, original.id)
    #expect(await requests.paths.count == 5)
    #expect(row.webFailureStage == nil)
    #expect(row.values["sourceText"] == nil)
    #expect(try await w.search("lookupSpruce").isEmpty)
    #expect((row.values["sourceDescription"] ?? "").isEmpty)
    #expect(row.displayCollectionTitle == "example/spruce" && row.cardExcerpt == "支持离线增量检索的本地数据库。")
    #expect(row.coverHeight(232) == 116 && row.collectionTags == ["数据库", "Swift"])
    #expect(try await w.collectionReader?.preview(for: row.id) != nil)
    #expect(try await w.search("离线查询能力").isEmpty)
    #expect(try await w.search("导航噪声").isEmpty)
    let page = try await WebProvider(client: reader, previews: true).read(#require(URL(string: sampleURL)))
    #expect(page.title == "example/spruce" && page.text.isEmpty && page.preview?.aspect == 2)
    let priorCount = await requests.paths.count
    var skipped = try w.quickDraft(sampleURL + "#skip")
    skipped.analyzeWebPage = false
    let saved = try await completedWeb(w, w.save(skipped).id)
    #expect(saved.values["sourceURL"] != nil && saved.values["insight"] == nil)
    #expect(try await w.collectionReader?.preview(for: saved.id) != nil)
    #expect(await requests.paths.count == priorCount + 3)
}

@Test func webCaptureLegacyRepositoryUsesCachedCoverAndCleansMarkup() throws {
    var fields = ["url": sampleURL, "sourceURL": sampleURL, "sourceBy": "网页",
                  "sourceTitle": "GitHub - example/spruce: 旧标题", "previewAspect": "2",
                  "sourceText": "导航噪声\nREADME\n<p>云杉查询</p>\n[![badge](badge.png)](https://example.org)\n<script>测试噪声</script>",
                  "thought": "<div>私人备注</div>", "insight": "旧摘要", "insightTags": "查询 · 存储",
                  "autoTags": "GitHub example spruce html div"]
    RepositoryContent.adaptLegacySource(&fields)
    #expect(fields["sourceText"] == nil)
    #expect(fields["thought"] == "<div>私人备注</div>")
    let row = WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "旧标题", subtitle: "", values: fields)
    #expect(row.displayCollectionTitle == "example/spruce" && row.cardExcerpt == "旧摘要")
    #expect(row.coverHeight(240) == 120 && row.collectionTags == ["查询", "存储"])
    fields["title"] = "自定义标题"
    fields["insight"] = nil
    let renamed = WorkspaceRecord(id: row.id, revision: 2, title: "旧标题", subtitle: "", values: fields)
    #expect(renamed.displayCollectionTitle == "自定义标题" && renamed.cardExcerpt.isEmpty)
}

@Test @MainActor func webNoticesOnlyPresentFreshResultsWhileVisible() async throws {
    let workspace = try webSpace(ai: ProposalWriter())
    workspace.webSettings.policy.matchProjects = false
    func save(_ address: String) async throws -> WorkspaceRecord {
        var draft = try workspace.quickDraft(address)
        draft.analyzeWebPage = true
        let saved = try await workspace.save(draft)
        return try await completedWeb(workspace, saved.id)
    }
    let existing = try await save(sampleURL)
    #expect(existing.suggestsResearch)
    let notices = WebNotices()
    notices.setVisible(true)
    notices.start(workspace: workspace) { _ in Issue.record("No user action was requested") }
    try await Task.sleep(for: .milliseconds(120))
    #expect(notices.current == nil)
    let fresh = try await save("https://github.com/example/cedar")
    for _ in 0..<100 where notices.current == nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(try #require(notices.current).duration == .actionable)
    _ = try await workspace.dismissWebResearch(fresh)
    for _ in 0..<100 where notices.current != nil { try await Task.sleep(for: .milliseconds(10)) }
    #expect(notices.current == nil)
    await workspace.reading.updated(existing.id)
    try await Task.sleep(for: .milliseconds(120))
    #expect(notices.current == nil)
    notices.setVisible(false)
    let hidden = try await save("https://github.com/example/maple")
    #expect(hidden.suggestsResearch)
    try await Task.sleep(for: .milliseconds(100))
    notices.setVisible(true)
    #expect(notices.current == nil)
}

@Test func webCaptureAIProposalRestartsAndDismissalPersists() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "test.sqlite")
    let w = try webSpace(file: file, fail: true, ai: ProposalWriter())
    w.webSettings.policy.matchProjects = false
    var draft = try w.quickDraft(sampleURL)
    draft.analyzeWebPage = true
    let saved = try await w.save(draft)
    let row = try await completedWeb(w, saved.id)
    #expect(row.webFailureStage == nil && row.suggestsResearch && row.webSuggestions.isEmpty)
    #expect(row.webSuggestionMessage == "建议调研「example/spruce」\n验证增量查询在离线环境中的表现。")
    let restarted = try webSpace(file: file, ai: ProposalWriter())
    let restored = try #require(try await restarted.list("bookmarks", query: "").first)
    #expect(restored.researchReason == row.researchReason)
    let dismissed = try await restarted.dismissWebResearch(restored)
    await #expect(throws: WorkspaceError.conflict) { try await restarted.dismissWebResearch(restored) }
    let repeatAnalysis = try await restarted.analyzeWeb(dismissed)
    #expect(!repeatAnalysis.hasWebSuggestion && !repeatAnalysis.needsWebWork)
    #expect(repeatAnalysis.values["webResearch"] == "dismissed")
    #expect(try await restarted.list("projects", query: "").isEmpty)
}

@Test func webCaptureAIDecisionReasonsAndEmptyProposals() async throws {
    let w = try webSpace(ai: ProposalWriter())
    let possible = try await w.save(Draft(new: "projects", values: ["name":"候选"]))
    let strong = try await w.save(Draft(new: "projects", values: ["name":"数据存储"]))
    w.webSettings.policy.projects = [possible.id.key, strong.id.key]
    var draft = try w.quickDraft(sampleURL)
    draft.analyzeWebPage = true
    let original = try await w.save(draft)
    let row = try await completedWeb(w, original.id)
    #expect(row.resourceProjects == [strong.id.key] && row.webSuggestions.map(\.id) == [possible.id.key])
    #expect(row.linkReason == "可用于本地查询。" && row.researchReason != nil)
    let ignored = try await w.dismissWebResearch(row)
    #expect(ignored.webSuggestionMessage.contains("可用于本地查询。"))
    let accepted = try await w.changeResource(ignored, project: possible.id.key, origin: .accepted)
    #expect(!accepted.hasWebSuggestion && accepted.linkReason == nil)
    let empty = try webSpace(fail: true, ai: ProposalWriter(proposals: #""suggestions":[]"#))
    let analyzed = try await completedWeb(empty, empty.save(empty.quickDraft(sampleURL)).id)
    #expect(!analyzed.needsWebWork && !analyzed.hasWebSuggestion)
}

@Test func webCapturePermanentFailuresAreNotRetried() async throws {
    let requests = WebRequests()
    let provider = WebProvider(client: PublicReader { url, _ in
        await requests.record(url)
        return PublicResponse(status: url.path == "/missing" ? 404 : 200, data: Data(), mime: "application/pdf")
    })
    let writer = WebWriter()
    let workspace = try webSpace(ai: writer, provider: provider)
    for path in ["/missing", "/unsupported"] {
        var draft = try workspace.quickDraft("https://example.org" + path)
        draft.analyzeWebPage = true
        let saved = try await workspace.save(draft)
        let failed = try await completedWeb(workspace, saved.id)
        #expect(failed.webFailureStage == L10n.text("网页读取失败，AI 分析未开始"))
        #expect(failed.values["webFetchError"] == (path == "/missing" ? L10n.text("网站返回 HTTP %@。", "404") : L10n.text("暂不支持该网页格式。")))
    }
    #expect(await requests.paths == ["/missing", "/unsupported"])
    #expect(await writer.calls == 0)
}

private let dynamicShop = """
<html><head><title></title><meta name="description" content="">
<script type="module" src="/app.js"></script><link rel="stylesheet" href="/app.css">
<style>.loading { background: red }</style></head>
<body><div id="app"><div class="loading"><div></div></div></div></body></html>
"""

private func renderedWeb(_ workspace: Workspace, _ id: RecordID) async throws -> WorkspaceRecord {
    let changes = await workspace.reading.changes()
    if let row = try await workspace.collectionReader?.records(keys: [id.key]).first, !row.needsWebWork { return row }
    for await change in changes where change.id == id {
        if change.state == .finished || change.state == .failed { break }
    }
    return try #require(try await workspace.collectionReader?.records(keys: [id.key]).first)
}

@Test(.timeLimit(.minutes(1))) func webCaptureDynamicShopRetryKeepsBrowserTitleAcrossRestart() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "test.sqlite")
    let address = "https://example.org/shop/S761735"
    let blank = WebProvider(client: PublicReader { _, _ in
        PublicResponse(status: 200, data: Data("<html><body><div id='app'></div></body></html>".utf8), mime: "text/html")
    })
    let original = try webSpace(file: file, provider: blank)
    var draft = try BrowserCapture(address: address, title: "云杉店铺", excerpt: nil).draft(in: original)
    draft.analyzeWebPage = false
    let failed = try await completedWeb(original, original.save(draft).id)
    #expect(failed.values["webFetchError"] == L10n.text("网页没有可读取的标题、简介或正文。"))
    #expect(failed.values["webFailedJob"] == "read")

    let requests = WebRequests()
    let writer = WebWriter()
    let provider = WebProvider(client: PublicReader { url, _ in
        await requests.record(url)
        return PublicResponse(status: 200, data: Data(dynamicShop.utf8), mime: "text/html")
    }, previews: true)
    let workspace = try webSpace(file: file, ai: writer, provider: provider)
    try await workspace.processWeb(failed, analyze: false, refresh: true)
    let row = try await renderedWeb(workspace, failed.id)
    #expect(row.webFailureStage == nil && row.values["webFailedAt"] == nil && row.values["webFailedJob"] == nil)
    #expect(row.values["url"] == address && row.values["sourceURL"] == address)
    #expect(row.title == "云杉店铺" && row.values["sourceTitle"] == nil && row.values["sourceText"] == nil)
    #expect(row.requiresBrowser && !row.needsWebRead && row.webStatus.contains((AppLanguage.current == .english ? "browser" : "浏览器")))
    #expect(row.publicWebText.isEmpty && !row.canAnalyze)
    #expect(try await workspace.collectionReader?.preview(for: row.id) == nil)

    let restarted = try webSpace(file: file, ai: writer, provider: provider)
    try await restarted.resumeReading()
    let loaded = try #require(try await restarted.search("云杉店铺").first)
    #expect(loaded.id == failed.id && loaded.requiresBrowser && !loaded.needsWebWork)
    try await restarted.processWeb(loaded, analyze: true)
    let skipped = try await renderedWeb(restarted, loaded.id)
    #expect(skipped.webFailureStage == nil && skipped.values["insight"] == nil)
    #expect(await writer.calls == 0)
    let paths = await requests.paths
    #expect(paths.filter { $0 == "/shop/S761735" }.count == 2)
    #expect(Set(paths).isSubset(of: ["/shop/S761735", "/app.css", "/app.js"]))
}

@Test @MainActor func webCaptureDynamicPageWaitsForDelayedContentAndIgnoresPrivateAssets() async throws {
    _ = NSApplication.shared
    let requests = WebRequests()
    let script = """
    setTimeout(() => {
      document.body.style = "margin:0;background:blue";
      document.querySelector('#app').style = "height:100vh;width:50vw;background:red";
      document.querySelector('#app').innerHTML = '<img src="https://127.0.0.1/private.png">';
    }, 1250);
    """
    let reader = PublicReader { url, _ in
        await requests.record(url)
        switch url.path {
        case "/shop": return PublicResponse(status: 200, data: Data(dynamicShop.utf8), mime: "text/html")
        case "/app.js": return PublicResponse(status: 200, data: Data(script.utf8), mime: "text/javascript")
        case "/app.css": return PublicResponse(status: 200, data: Data("body{margin:0}".utf8), mime: "text/css")
        default: throw WorkspaceError.unavailable
        }
    }
    let page = try await WebProvider(client: reader, previews: true).read(#require(URL(string: "https://example.org/shop")))
    #expect(Set(await requests.paths) == ["/shop", "/app.js", "/app.css"])
    let preview = try #require(page.preview)
    let bitmap = try #require(NSBitmapImageRep(data: preview.data))
    let left = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 4, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    let right = try #require(bitmap.colorAt(x: 3 * bitmap.pixelsWide / 4, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    #expect(left.redComponent > 0.9 && left.blueComponent < 0.1)
    #expect(right.blueComponent > 0.9 && right.redComponent < 0.1)
}

@Test(.timeLimit(.minutes(1))) func webCaptureDynamicPageUsesSocialCoverAndRecoversOnRefresh() async throws {
    let requests = WebRequests()
    let writer = WebWriter()
    let image = try webCoverPNG(width: 600, height: 300)
    let provider = WebProvider(client: PublicReader { url, _ in
        await requests.record(url)
        if url.path == "/cover.png" { return PublicResponse(status: 200, data: image, mime: "image/png") }
        let html: String
        switch await requests.paths.filter({ $0 == "/shop" }).count {
        case 1:
            html = dynamicShop.replacingOccurrences(of: "</head>", with: "<meta property='og:image' content='/cover.png'></head>")
        case 2:
            html = """
            <html><head><title>公开标题</title><meta property="og:image" content="/cover.png"></head>
            <body><article>可分析的公开内容</article></body></html>
            """
        default:
            html = dynamicShop
        }
        return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html")
    }, previews: true)
    let workspace = try webSpace(ai: writer, provider: provider)
    let draft = try await workspace.collectionDraft(.text("https://example.org/shop"))
    let first = try await renderedWeb(workspace, workspace.save(draft).id)
    #expect(first.title == "example.org" && first.requiresBrowser && first.webFailureStage == nil)
    #expect(first.values["sourceImage"] == "https://example.org/cover.png")
    let cover = try #require(try await workspace.collectionReader?.preview(for: first.id))
    #expect(await writer.calls == 0)
    try await workspace.processWeb(first, analyze: true, refresh: true)
    let analyzed = try await renderedWeb(workspace, first.id)
    #expect(!analyzed.requiresBrowser && analyzed.title == "公开标题" && analyzed.values["insight"] != nil)
    try await workspace.processWeb(analyzed, analyze: true, refresh: true)
    let refreshed = try await renderedWeb(workspace, first.id)
    #expect(refreshed.requiresBrowser && refreshed.webFailureStage == nil)
    #expect(refreshed.title == analyzed.title && refreshed.values["insight"] == analyzed.values["insight"])
    #expect(try await workspace.collectionReader?.preview(for: first.id) == cover)
    #expect(await writer.calls == 1)
}

@Test func webCaptureDynamicFallbackRequiresAppMarkupAndOrdinaryWebPage() async throws {
    let provider = WebProvider(client: PublicReader { url, _ in
        let html = switch url.path {
        case "/data": dynamicShop.replacingOccurrences(of: "module", with: "application/ld+json")
        case "/script": dynamicShop.replacingOccurrences(of: "id=\"app\"", with: "")
        default: dynamicShop
        }
        return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html")
    })
    for address in ["https://example.org/data", "https://example.org/script", "https://x.com/shop/status/123",
                    "https://mp.weixin.qq.com/s/sample"] {
        let url = try #require(URL(string: address))
        await #expect(throws: WorkspaceError.self) { try await provider.read(url) }
    }
}

@Test @MainActor func webCaptureDesktopUsesResolvedStylesAndIgnoresIconsAndScripts() async throws {
    _ = NSApplication.shared
    let requests = WebRequests()
    let resolved = try #require(URL(string: "https://example.org/guide/start"))
    let html = """
    <html><head><title>桌面布局</title>
    <link rel="icon" href="/brand.png"><meta property="og:image" content="/brand.png">
    <meta name="twitter:image" content="/social.png">
    <link rel="stylesheet" href="site.css"><script src="/script.js"></script>
    </head><body><main>正文</main><img src="https://127.0.0.1/private.png">
    <iframe src="/frame"></iframe></body></html>
    """
    let css = """
    @media (min-width: 1200px) {
      body { margin: 0; background: blue url(https://assets.example.org/hero.png); }
      main { height: 100vh; width: 50vw; background: red; }
    }
    """
    let hero = try webCoverPNG(width: 300, height: 200)
    let reader = PublicReader { url, _ in
        await requests.record(url)
        switch url.path {
        case "/old": return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html", resolvedURL: resolved)
        case "/guide/site.css": return PublicResponse(status: 200, data: Data(css.utf8), mime: "text/css")
        case "/hero.png":
            #expect(url.absoluteString == "https://assets.example.org/hero.png")
            return PublicResponse(status: 200, data: hero, mime: "image/png")
        default: throw WorkspaceError.unavailable
        }
    }
    let page = try await WebProvider(client: reader, previews: true).read(#require(URL(string: "https://example.org/old")))
    #expect(await requests.paths == ["/old", "/guide/site.css", "/hero.png"])
    #expect(page.image == nil && page.title == "桌面布局" && page.text == "正文")
    let preview = try #require(page.preview)
    #expect(abs(preview.aspect - 1.6) < 0.01)
    let bitmap = try #require(NSBitmapImageRep(data: preview.data))
    let left = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 4, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    let right = try #require(bitmap.colorAt(x: 3 * bitmap.pixelsWide / 4, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    #expect(left.redComponent > 0.9 && left.blueComponent < 0.1)
    #expect(right.blueComponent > 0.9 && right.redComponent < 0.1)
}

@Test @MainActor func webCaptureBlankDesktopFallsBackToArtworkWithoutFavicon() async throws {
    _ = NSApplication.shared
    let requests = WebRequests()
    let html = """
    <html><head><title>应用</title><link rel="shortcut icon" href="/brand.png">
    <meta property="og:image" content="/favicon-192.png">
    <meta property="og:image:secure_url" content="/brand.png">
    <meta name="twitter:image" content="/small.png">
    <meta name="twitter:image:src" content="/cover.png"></head><body></body></html>
    """
    let png = try webCoverPNG(width: 600, height: 300)
    let small = try webCoverPNG(width: 64, height: 64)
    let reader = PublicReader { url, _ in
        await requests.record(url)
        if url.path == "/small.png" { return PublicResponse(status: 200, data: small, mime: "image/png") }
        if url.path == "/cover.png" { return PublicResponse(status: 200, data: png, mime: "image/png") }
        return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html")
    }
    let page = try await WebProvider(client: reader, previews: true).read(#require(URL(string: "https://example.org/app")))
    #expect(await requests.paths == ["/app", "/small.png", "/cover.png"])
    #expect(page.image?.path == "/cover.png" && page.preview?.aspect == 2)
}

@Test func webCaptureCoverSkipsPageAndRepeatedImages() async throws {
    let requests = WebRequests()
    let html = """
    <html><head><title>展示页</title>
    <meta property="og:image" content="#top">
    <meta property="og:image:secure_url" content="/failed.png#first">
    <meta name="twitter:image" content="/failed.png#second">
    </head><body><article>正文<img src="/cover.png"></article></body></html>
    """
    let png = try webCoverPNG(width: 600, height: 300)
    let reader = PublicReader { url, accept in
        await requests.record(url)
        if accept != "image/*" { return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html") }
        return PublicResponse(status: url.path == "/cover.png" ? 200 : 404, data: png, mime: "image/png")
    }
    let url = try #require(URL(string: "https://example.org/story#section"))
    let page = try await WebProvider(client: reader, previews: true).read(url)
    #expect(page.preview != nil && page.image?.path == "/cover.png")
    #expect(await requests.paths == ["/story", "/failed.png", "/cover.png"])
    let slow = PublicReader { _, _ in
        try await Task.sleep(for: .seconds(10))
        Issue.record("封面超时应取消正在进行的下载")
        return PublicResponse(status: 200, data: png, mime: "image/png")
    }
    #expect(await slow.firstThumbnail([url], timeout: .milliseconds(40)) == nil)
}

private struct MinimalWebWriter: TextGeneration {
    func generate(_ text: String) async throws -> String {
        #expect(text.components(separatedBy: "云杉简介").count == 2)
        #expect(text.contains("扩展正文"))
        return #"{"summary":"中文知识索引","category":"资料","tags":["摘要测试"]}"#
    }
}

@Test func webCaptureDeduplicatesAnalysisAndSkipsEmptyMatch() async throws {
    let requests = WebRequests()
    let html = "<html><head><meta name='description' content='云杉简介'></head><body>云杉简介与扩展正文</body></html>"
    let provider = WebProvider(client: PublicReader { url, _ in
        await requests.record(url)
        return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html")
    })
    let workspace = try webSpace(fail: true, ai: MinimalWebWriter(), provider: provider)
    var draft = try workspace.quickDraft("https://example.org/page")
    draft.analyzeWebPage = true
    let saved = try await workspace.save(draft)
    let row = try await completedWeb(workspace, saved.id)
    #expect(row.revision == saved.revision + 2)
    #expect(await requests.paths == ["/page"])
    #expect(row.values["sourceDescription"] == "云杉简介")
    #expect(row.values["sourceText"] == nil && !row.publicWebText.contains("扩展正文"))
    #expect(try await workspace.search("扩展正文").isEmpty)
    #expect(try await workspace.collaborationSources(matching: "扩展正文").isEmpty)
    #expect(row.values["insight"] == "中文知识索引" && row.webFailureStage == nil)
    #expect(try await workspace.search("摘要测试").map(\.id) == [row.id])
    try await workspace.processWeb(row, analyze: true)
    let repeated = try await completedWeb(workspace, row.id)
    #expect(await requests.paths == ["/page", "/page"])
    #expect(repeated.webFailureStage == nil && repeated.values["sourceText"] == nil)
    let project = try await workspace.save(Draft(new: "projects", values: ["name":"已关联"]))
    workspace.webSettings.policy.projects = [project.id.key]
    let linked = try await workspace.changeResource(repeated, project: project.id.key, origin: .manual)
    #expect(!workspace.webSettings.policy.needsDecision(for: linked))
    #expect(try await workspace.matchWebPage(linked) == linked)
}

@Test func webCaptureProviderRoutingAndRedirects() async throws {
    let urls: [String: WebResource] = [
        "github.com/group/lib/releases/tag/v1": .release, "github.com/group/lib/issues/9": .issue,
        "github.com/group/lib/pull/7": .pull, "github.com/group": .account, "youtube.com/watch?v=a": .youtube,
        "www.bilibili.com/video/BV123": .bilibili, "x.com/name/status/3": .post, "reddit.com/r/xyz": .reddit,
        "mp.weixin.qq.com/s/a": .wechat, "docs.example.org/chapter": .documentation
    ]
    for (hostPath, kind) in urls {
        let url = try #require(URL(string: "https://" + hostPath))
        #expect(WebResource.identify(url) == kind)
        #expect(SiteProvider.builtins.first(where: { $0.supports(url) })?.name != "网页")
    }
    let base = try #require(URL(string: "https://example.org/old"))
    #expect(try PublicReader.redirect(from: base, location: "/new").path == "/new")
    for url in ["http://example.org", "https://127.0.0.1/", "https://host.local", "https://example.org:8443"] {
        #expect(throws: WorkspaceError.self) { try PublicReader.redirect(from: base, location: url) }
    }
    let reader = PublicReader { url, _ in
        if url.host == "api.github.com" {
            #expect(url.path == "/repos/group/lib/releases/tags/v1")
            return PublicResponse(status: 200, data: Data(#"{"name":"版本","tag_name":"v1","body":"更新内容","assets":[{"name":"test.zip"}]}"#.utf8), mime: "application/json")
        }
        let html = "<html><head><title>标题</title></head><body><article><img src='/a.jpg'>中文正文</article></body></html>"
        return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html")
    }
    let article = try await WebProvider(client: reader).read(base)
    #expect(article.image?.path == "/a.jpg" && article.metadata[.resource] == "文章")
    let github = try await RepositoryProvider(client: reader).read(#require(URL(string: "https://github.com/group/lib/releases/tag/v1")))
    #expect(github.metadata[.version] == "v1" && github.text.contains("test.zip"))
    #expect(BrowserCapture.script(for: "com.apple.Safari")?.contains("current tab") == true)
    #expect(BrowserCapture.script(for: "com.google.Chrome")?.contains("active tab") == true)
    #expect(BrowserCapture.script(for: "other") == nil)
    #expect(WebResource.identify(try #require(URL(string: "https://github.com/topics/swift"))) == .website)
}

private actor FirstReadSuspended: ContentProvider {
    nonisolated let name = "测试读取"
    private(set) var attempts = 0
    nonisolated func supports(_ url: URL) -> Bool { true }

    func read(_ url: URL) async throws -> SourceMaterial {
        attempts += 1
        if attempts == 1 { try await Task.sleep(for: .seconds(15)) }
        return SourceMaterial(title: "补读成功", text: "公开正文")
    }
}

@Test func webCaptureCancelOneAndResumeManualRead() async throws {
    let source = FirstReadSuspended()
    let w = try Composition.assemble(Composition.builtins, file: nil, providers: [source])
    let first = try await w.save(w.quickDraft(sampleURL))
    for _ in 0..<100 {
        if await source.attempts > 0 { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await source.attempts == 1)
    let second = try await w.save(w.quickDraft("https://github.com/example/second"))
    let manual = try await w.processWeb(second, analyze: false, refresh: true)
    try await w.stopWeb(first)
    try await w.resumeReading()
    let stopped = try await completedWeb(w, first.id)
    #expect(stopped.values["sourceURL"] == nil)
    #expect(try await completedWeb(w, manual.id).title == "补读成功")
    let retry = try await w.processWeb(stopped, analyze: false, refresh: true)
    #expect(try await completedWeb(w, retry.id).title == "补读成功")
    #expect(await source.attempts == 3)
}

@Test func webCaptureRetryAfterInterruptedProjectLink() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "interrupt.sqlite")
    let w = try webSpace(file: file)
    let row = try await completedWeb(w, w.save(w.quickDraft(sampleURL)).id)
    let db = try DatabaseQueue(path: file.path)
    try await db.write { db in
        try db.execute(sql: """
            CREATE TRIGGER interrupt_project BEFORE UPDATE ON bookmarks
            WHEN json_extract(CAST(NEW.payload AS TEXT), '$.webResearch') = 'created'
            BEGIN SELECT RAISE(ABORT,'test'); END
            """)
    }
    await #expect(throws: DatabaseError.self) {
        try await w.createWebProject(row, name: "云杉调研", goal: "检索")
    }
    let project = try #require(try await w.list("projects", query: "").first)
    try await db.write { try $0.execute(sql: "DROP TRIGGER interrupt_project") }
    let reopened = try webSpace(file: file)
    let pending = try #require(try await reopened.list("bookmarks", query: "").first)
    #expect(pending.researchProject == project.id.key && pending.values["webResearch"] == "creating")
    let retry = try await reopened.createWebProject(pending, name: "重试", goal: "")
    #expect(retry == project)
    #expect(try await reopened.list("projects", query: "").count == 1)
    let linked = try #require(try await reopened.list("bookmarks", query: "").first)
    #expect(linked.resourceProjects == [project.id.key] && linked.values["webResearch"] == "created")
}

@Test func webCaptureSiteSpecificPublicMaterial() async throws {
    let reader = PublicReader { url, accept in
        if accept.hasPrefix("image/") { return PublicResponse(status: 404, data: Data(), mime: "") }
        if accept == "application/json" {
            #expect(!url.absoluteString.contains("private"))
            let body = url.host == "api.fxtwitter.com"
                ? #"{"code":200,"status":{"id":"789","text":"中文动态","author":{"name":"Ada","screen_name":"ada"}}}"#
                : #"{"title":"视频内容","author_name":"阿明"}"#
            return PublicResponse(status: 200, data: Data(body.utf8), mime: accept)
        }
        let html = """
        <html><head><title>公开页面</title><meta property="video:duration" content="98">
        <meta property="og:description" content="视频说明"></head>
        <body><div id="js_name">公众号作者</div><div id="js_content">中文文章</div>
        <div author="tester"><div slot="text-body">讨论正文</div></div></body></html>
        """
        return PublicResponse(status: 200, data: Data(html.utf8), mime: "text/html")
    }
    func page(_ path: String) async throws -> SourceMaterial {
        let address = try #require(URL(string: "https://" + path))
        return try await SiteProvider(WebResource.identify(address), client: reader).read(address)
    }
    let settings = WebPreferences(defaults: WebMemory())
    let provider = XPostProvider(settings: settings, client: reader)
    let post = try await provider.read(#require(URL(string: "https://x.com/ada/status/789?s=private")))
    #expect(post.post?.source == .fx)
    #expect(post.text == "中文动态")
    #expect(post.metadata[.author] == "@ada")
    let video = try await page("youtu.be/abc?si=private")
    #expect(video.text == "视频说明" && video.metadata[.author] == "阿明")
    let bilibili = try await page("www.bilibili.com/video/BV19")
    #expect(bilibili.metadata[.duration] == "98" + L10n.text(" 秒"))
    let wechat = try await page("mp.weixin.qq.com/s/example")
    #expect(wechat.text == "中文文章" && wechat.metadata[.author] == "公众号作者")
    let reddit = try await page("www.reddit.com/r/example/comments/one")
    #expect(reddit.text == "讨论正文" && reddit.metadata[.community] == "r/example")
}

@MainActor @Test func webCaptureClipboardToKnowledgeAndDuplicate() async throws {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    #expect(board.setString(sampleURL, forType: .string))
    let writer = WebWriter()
    let w = try webSpace(ai: writer)
    let model = Workbench(w)
    let intake = model.collectionImporter
    func paste() async throws {
        intake.submit(CollectionIntake.clipboard(board), model: model)
        for _ in 0..<150 {
            if intake.pending == 0 { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("粘贴超时")
    }
    try await paste()
    let local = try #require(try await w.list("bookmarks", query: "").first)
    #expect(local.id == intake.recentWeb)
    #expect(local.values["url"] == sampleURL)
    let analyzed = try await completedWeb(w, local.id)
    #expect(analyzed.values["insight"] == "云杉数据库资料")
    #expect(try await w.search("增量检索").map(\.id) == [local.id])
    try await paste()
    #expect(intake.duplicate?.id == local.id)
    #expect(try await w.list("bookmarks", query: "").count == 1)
    #expect(await writer.calls == 1)
}

@MainActor @Test func webCaptureDiaActiveTabScript() throws {
    let bundle = "company.thebrowser.dia"
    let source = try #require(BrowserCapture.script(for: bundle))
    #expect(source.contains("tell application id \"company.thebrowser.dia\""))
    #expect(source.contains("active tab of front window to return {URL, title}"))
    guard NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) != nil else { return }
    let script = try #require(NSAppleScript(source: source))
    var error: NSDictionary?
    #expect(script.compileAndReturnError(&error))
    #expect(error == nil)
}

@MainActor @Test func webCaptureCardLayoutAndBrowserDraft() async throws {
    _ = NSApplication.shared
    let w = try webSpace()
    let browser = BrowserCapture(address: sampleURL, title: "当前标签", excerpt: "选中段落")
    let row = try await w.save(browser.draft(in: w))
    #expect(GlobalShortcut.browserKey("B") != GlobalShortcut.browserKey("L"))
    #expect(GlobalShortcut.browserKey("") == nil)
    #expect(row.title == "当前标签" && row.values["excerpt"] == "选中段落")
    #expect(row.values["captureBrowserURL"] == nil)
    let sample = WorkspaceRecord(id: row.id, revision: 1, title: row.title, subtitle: "", values: [
        "url": sampleURL, "meta.stars": "152", "meta.forks": "12", "meta.language": "Swift",
        "meta.license": "MIT", "meta.updated": "2026-01-02"
    ])
    let facts = WebCardFacts(row: sample, kind: .repository, compact: false)
    let compact = NSHostingView(rootView: WebCardFacts(row: sample, kind: .repository, compact: true)).fittingSize
    let full = NSHostingView(rootView: facts).fittingSize
    #expect(full.height > compact.height && compact.width > 0)
    #expect(sample.coverHeight(212) == 0)
    let model = Workbench(w)
    let card = WorkspaceRecord(id: row.id, revision: 2, title: "GitHub - example/spruce", subtitle: "", values: [
        "url": sampleURL, "previewAspect": "2", "insight": "支持本地查询与离线分析。", "insightTags": "检索 · 数据库"
    ])
    for layout in CollectionLayout.allCases {
        let view = CollectionCard(model: model, group: CollectionGroup(members: [card], total: 1),
                                  width: 232, layout: layout, selected: false, selection: CollectionTagSelection([card]),
                                  activate: { _ in },
                                  preview: {}, browse: {})
        let size = NSHostingView(rootView: view).fittingSize
        #expect(size.width == 232 && size.height > (layout == .list ? 60 : 180))
    }
    let notice = WebNotice(message: "建议调研「example/spruce」\n验证增量查询在离线环境中的表现。",
                           open: {}, openTitle: "创建项目与调研…", dismiss: {}, ignore: {}, ignoreTitle: "仅收藏")
    let size = NSHostingView(rootView: notice.fixedSize()).fittingSize
    #expect(size.width == 368 && size.height > 80)
}

@Test func webCaptureQuickInputOptOutStillReadsAndEditsDoNotRequeue() async throws {
    let writer = WebWriter()
    let w = try webSpace(ai: writer)
    var input = QuickCaptureInput()
    input.text = "https://example.org/first"
    #expect(input.analyzeLink)
    input.analyzeLink = false
    input.text += "?page=2"
    let saved = try await input.save(in: w)
    let read = try await completedWeb(w, saved.id)
    #expect(read.values["sourceText"] == nil && read.values["sourceDescription"] == "数据库")
    #expect(try await w.search("简短的公开资料").isEmpty)
    #expect(read.values["insight"] == nil)
    try await w.processWeb(read, analyze: false, refresh: true)
    let refreshed = try await completedWeb(w, read.id)
    #expect(refreshed.webFailureStage == nil && refreshed.values["sourceText"] == nil)
    var edit = Draft(editing: refreshed)
    edit.values["title"] = "新标题"
    let renamed = try await w.save(edit)
    #expect(!renamed.needsWebWork)
    #expect(await writer.calls == 0)
    var newAddress = Draft(editing: renamed)
    newAddress.values["url"] = "https://example.org/second"
    let changed = try await w.save(newAddress)
    let analyzed = try await completedWeb(w, changed.id)
    #expect(analyzed.values["insight"] == "云杉数据库资料")
    #expect(await writer.calls == 1)
}

@Test func webCaptureAnalysisPreferencePreservesLegacyOptOut() throws {
    let store = WebMemory()
    let ai = CollectionAI(defaults: store)
    #expect(ai.webEnabled && !ai.enabled)
    let legacy = #"{"enabled":false,"sampleLimit":3,"untaggedOnly":false,"includeMediaTitles":false}"#
    store.set(Data(legacy.utf8), forKey: "recall.collectionAI.settings")
    #expect(!ai.webEnabled)
    ai.settings.enabled = true
    #expect(!ai.webEnabled && ai.settings.sampleLimit == 3)
    ai.settings.webEnabled = true
    #expect(CollectionAI(defaults: store).webEnabled)
}

@Test func webCaptureLocalGuidancePrecedesResearchAndPersistsChoices() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "guidance.sqlite")
    let workspace = try webSpace(file: file, fail: true, ai: ProposalWriter())
    workspace.webSettings.policy.matchProjects = false
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "IOS 研究"]))
    let other = try await workspace.save(Draft(new: "projects", values: ["name": "硬件研究"]))
    let input = try await workspace.save(workspace.quickDraft(sampleURL))
    let initial = try await completedWeb(workspace, input.id)
    let policy = workspace.webSettings.policy
    #expect(ProjectGuidance(row: initial, projects: [other], policy: policy).research)
    var edit = Draft(editing: initial)
    edit.values["insightTags"] = "iOS · 设备调试"
    edit.values["insight"] = "用于 iOS 设备的调试研究"
    let row = try await workspace.save(edit)
    let all = [other, project]
    let plans = try await ProjectGuidance.pending(in: [row], projects: all, policy: policy)
    let plan = try #require(plans[row.id])
    #expect(!plan.research && plan.proposals.count == 1 && plan.proposals.first?.local == true)
    #expect(plan.proposals.first?.id == project.id.key)
    #expect(row.resourceProjects.isEmpty && row.values["webImportance"] == nil)
    let accepted = try await workspace.changeResource(row, project: project.id.key, origin: .accepted)
    #expect(accepted.resourceLinks.first?.origin == .accepted)
    #expect(!ProjectGuidance(row: accepted, projects: all, policy: policy).pending)
    #expect(try await workspace.search("设备调试", project: .project(project.id.key)).map(\.id) == [row.id])
    await #expect(throws: WorkspaceError.conflict) {
        try await workspace.changeResource(row, project: project.id.key, origin: nil)
    }
    let restarted = try webSpace(file: file)
    let saved = try #require(try await restarted.collectionReader?.records(keys: [row.id.key]).first)
    #expect(saved.resourceProjects == [project.id.key])
    let removed = try await restarted.changeResource(saved, project: project.id.key, origin: nil)
    #expect(!ProjectGuidance(row: removed, projects: all, policy: policy).pending)
    let ignored = try await restarted.dismissWebResearch(removed)
    #expect(!ProjectGuidance(row: ignored, projects: all, policy: policy).pending)
}

@MainActor @Test func webCaptureReaderKeepsTheCoverFullWidthAndOmitsLegacyPageText() throws {
    _ = NSApplication.shared
    let model = Workbench(try webSpace())
    let id = RecordID("bookmarks")
    let url = "https://example.org/page"
    func page(_ fields: Values) -> WorkspaceRecord {
        WorkspaceRecord(id: id, revision: 1, title: "网页", subtitle: url, values: fields)
    }
    func height(_ row: WorkspaceRecord, width: CGFloat, expanded: Bool = false) -> CGFloat {
        let view = CollectionReader(model: model, row: row, sections: .constant(.init(cover: expanded)))
            .frame(width: width).recallAppearance()
        return NSHostingView(rootView: view).fittingSize.height
    }
    let bare = page(["url": url])
    let cover = page(["url": url, "previewAspect": "1.6"])
    let legacy = page(["url": url, "previewAspect": "1.6", "sourceText": String(repeating: "菜单\n", count: 40)])
    #expect(legacy.cardExcerpt == url)
    for width: CGFloat in [360, 760] {
        let expected = height(bare, width: width) + ControlMetrics.collectionReaderGap + width / 1.6
        #expect(abs(height(cover, width: width) - expected) < 1)
        #expect(abs(height(legacy, width: width) - expected) < 1)
        #expect(abs(height(legacy, width: width, expanded: true) - expected) < 1)
    }
    let document = page(["collectionKind": "document", "assetName": "文件", "previewAspect": "1.6"])
    #expect(height(document, width: 760) < height(document, width: 760, expanded: true))
}

@MainActor @Test func webCaptureDetailSectionsAndProjectPrecedence() async throws {
    _ = NSApplication.shared
    let workspace = try webSpace()
    let model = Workbench(workspace)
    let project = try await workspace.save(Draft(new: "projects", values: ["name":"IOS 研究"]))
    model.projects = [project]
    let fields = ["url":sampleURL, "sourceURL":sampleURL, "meta.language":"Swift", "meta.stars":"11",
                  "meta.forks":"8", "previewAspect":"2", "insight":"用于设备调试的 iOS 工具。",
                  "insightTags":"iOS · Swift · 设备调试", "webCategory":"工具", "webResearch":"suggest",
                  "webHighlights":"系统自检\n系统自检", "webUses":"系统自检\n查看设备信息"]
    let row = WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "旧标题", subtitle: "", values: fields)
    let info = CollectionPresentation(row)
    #expect(info.title == "spruce" && info.source.contains("example") && info.thumbnail == 2)
    #expect(info.generated && info.summary == fields["insight"])
    #expect(info.highlights == ["系统自检", "查看设备信息"] && info.tags == ["iOS", "设备调试"])
    var policy = WebPolicy()
    policy.matchProjects = true
    policy.projects = [project.id.key]
    var judged = fields
    judged["webImportance"] = "1.1"
    let negative = WorkspaceRecord(id: row.id, revision: 2, title: row.title, subtitle: "", values: judged)
    #expect(ProjectGuidance(row: negative, projects: [project], policy: policy).proposals.isEmpty)
    for width: CGFloat in [360, 720] {
        let view = CollectionReader(model: model, row: row, sections: .constant(.init()))
            .frame(width: width).recallAppearance()
        let size = NSHostingView(rootView: view).fittingSize
        #expect(size.width == width && size.height > 200 && size.height < 800)
    }
    let bare = WorkspaceRecord(id: row.id, revision: 3, title: "网页", subtitle: "", values: ["url":"https://example.org"])
    let simple = CollectionPresentation(bare)
    #expect(simple.thumbnail == nil && simple.highlights.isEmpty && simple.summary.isEmpty)
    let notice = WebNotice(message: "关联到「IOS 研究」？", context: "本地推荐 · spruce", detail: "共同主题为 iOS。",
                           open: {}, openTitle: "关联项目", dismiss: {}, ignore: {}, ignoreTitle: "仅收藏")
    #expect(notice.duration == .persistent)
    let toast = NSHostingView(rootView: notice.fixedSize()).fittingSize
    #expect(toast.width == 368 && toast.height > 90)
}

@Test func repositoryResourcesUseLazyChildrenFromTheSelectedTree() async throws {
    let requests = WebRequests()
    let root = "/repos/example/spruce/git/"
    let directory = String(repeating: "a", count: 40)
    let blob = String(repeating: "b", count: 40)
    let reader = PublicReader { url, _ in
        await requests.record(url)
        let data: String
        switch url.path {
        case root + "trees/HEAD":
            data = #"{"tree":[{"path":"docs","mode":"040000","type":"tree","sha":"\#(directory)"}]}"#
        case root + "trees/" + directory:
            data = #"{"tree":[{"path":"manual.md","mode":"100644","type":"blob","size":12,"sha":"\#(blob)"},{"path":"link","mode":"120000","type":"blob","size":8,"sha":"\#(blob)"}]}"#
        case root + "blobs/" + blob:
            data = "测试正文"
        default: throw WorkspaceError.unavailable
        }
        return PublicResponse(status: 200, data: Data(data.utf8), mime: "application/json")
    }
    let provider = RepositoryProvider(client: reader)
    let url = try #require(URL(string: "https://github.com/example/spruce"))
    let tree = try await provider.resource(at: url)
    #expect(tree.children.map(\.name) == ["docs/"])
    #expect(await requests.paths.count == 1)
    let docs = try await #require(tree.children.first).open()
    #expect(docs.children.map(\.name) == ["docs/manual.md"])
    let file = try await #require(docs.children.first).open()
    #expect(file.text == "测试正文")
    #expect(await requests.paths.count == 3)
}
