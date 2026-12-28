import AppKit
import Foundation
import GRDB
import SwiftUI
import Testing
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem
@testable import RecallPlatform
@testable import RecallShell

final class PostDefaults: UserDefaults {
    private let lock = NSLock()
    private var entries = [String: Any]()
    override func set(_ value: Any?, forKey key: String) { lock.withLock { entries[key] = value } }
    override func string(forKey key: String) -> String? { lock.withLock { entries[key] as? String } }
    override func data(forKey key: String) -> Data? { lock.withLock { entries[key] as? Data } }
    override func dictionary(forKey key: String) -> [String: Any]? { lock.withLock { entries[key] as? [String: Any] } }
}

private func preferences(_ mode: XPostMode) -> WebPreferences {
    let settings = WebPreferences(defaults: PostDefaults())
    settings.xPostMode = mode
    return settings
}

private let address = "https://x.com/i/web/status/123/photo/1?s=private"
private let article = """
{"code":200,"status":{
 "id":"123","created_timestamp":1704067200,"lang":"zh","likes":24,"reposts":4,"views":null,
 "author":{"name":"小林","screen_name":"Lin","avatar_url":"https://pbs.twimg.com/avatar"},
 "text":"预览","article":{"title":"海边的树","content":{"blocks":[{"text":"海风与松柏 🌊"},{"text":"#自然观察 #Tree"}]}},
 "media":{"all":[{"type":"photo","url":"https://pbs.twimg.com/one","altText":"海边"},
                 {"type":"video","thumbnail_url":"https://pbs.twimg.com/two"},
                 {"type":"photo","url":"https://example.org/blocked"}]},
 "quote":{"id":"98","text":"引文内容","author":{"name":"小陈","screen_name":"Chen"},
          "media":{"all":[{"type":"photo","url":"https://pbs.twimg.com/quote"}]}}},
 "thread":[{"id":"123","text":"重复","author":{"name":"小林","screen_name":"Lin"}},
           {"id":"124","text":"针叶林补充","author":{"name":"小林","screen_name":"Lin"}},
           {"id":"124","text":"重复","author":{"name":"小林","screen_name":"Lin"}},
           {"type":"tombstone","reason":"deleted"}]}
"""

private actor PostFixture {
    let response: String
    var failedPath: String?
    var imageURLs = [URL]()
    init(response: String = article) { self.response = response }
    func failImage(_ path: String) { failedPath = path }
    var status = 200
    var embedStatus = 200
    var imageStatus = 200
    func respondToImages(_ status: Int) { imageStatus = status }
    func respond(_ status: Int, embed: Int = 200) {
        self.status = status
        embedStatus = embed
    }
    func read(_ url: URL, _ accept: String) throws -> PublicResponse {
        #expect(!url.absoluteString.contains("private"))
        if accept.hasPrefix("image") {
            #expect(url.host == "pbs.twimg.com")
            imageURLs.append(url)
            if url.path == failedPath || url.query?.contains("name=medium") == true {
                return PublicResponse(status: 503, data: Data(), mime: "")
            }
            let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            return PublicResponse(status: imageStatus, data: try #require(Data(base64Encoded: pixel)), mime: "image/png")
        }
        if url.host == "publish.x.com" {
            let json = """
            {"author_name":"小林","author_url":"https://x.com/Lin","html":"<blockquote><p>简略版</p></blockquote>"}
            """
            return PublicResponse(status: embedStatus, data: Data(json.utf8), mime: accept)
        }
        #expect(url.host == "api.fxtwitter.com")
        #expect(["/2/status/123", "/2/thread/123"].contains(url.path))
        return PublicResponse(status: status, data: Data(response.utf8), mime: accept)
    }
}

private actor Translator: TextGeneration {
    private(set) var calls = 0
    func generate(_ text: String) -> String {
        calls += 1
        #expect(text.contains("海风与松柏"))
        #expect(!text.contains("私人") && !text.contains("引文内容") && !text.contains("针叶林补充"))
        return "中文译文示例"
    }
}

private actor PostAnalysis: TextGeneration, DecisionServing {
    private(set) var analyses = 0
    private(set) var matches = 0

    func generate(_ text: String) -> String {
        analyses += 1
        #expect(text.contains("海风与松柏") && text.contains("引用 @Chen 引文内容"))
        #expect(!text.contains("私人") && !text.contains("private"))
        #expect(!text.contains("针叶林补充") && !text.contains("pbs.twimg.com"))
        return """
        {"summary":"滨海植物观察记录","category":"自然","tags":["海岸植被"],"topics":["松柏"],
         "suggestions":[{"action":"match","reason":"可作海岸植被样本"}]}
        """
    }

    func evaluate(_ input: DecisionInput) -> WebVerdict {
        matches += 1
        #expect(!input.repository && input.resource["insight"] == "滨海植物观察记录")
        #expect(input.resource["sourceText"] == nil && input.resource["annotation"] == nil)
        #expect(input.projects.count == 1 && input.projects.first?["name"] == "海岸研究")
        #expect(input.projects.first?["path"] == nil)
        return WebVerdict(matches: [ProjectMatch(topic: 0.98, useful: 0.97)],
                          importance: 1.7, research: 0, covered: false)
    }
}

@Test func xPostCaptureAnalyzesAndLinksOnlyAuthorizedProjects() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "analysis.sqlite")
    let settings = preferences(.fx)
    let fixture = PostFixture()
    let provider = XPostProvider(settings: settings, client: PublicReader { try await fixture.read($0, $1) })
    let ai = PostAnalysis()
    let w = try Composition.assemble(Composition.builtins, file: file, ai: ai, embedding: nil, providers: [provider],
                                     decision: ai, collectionAI: CollectionAI(defaults: PostDefaults()), webSettings: settings)
    let project = try await w.save(Draft(new: "projects", values: ["name":"海岸研究", "path":"/私人目录"]))
    _ = try await w.save(Draft(new: "projects", values: ["name":"其他项目"]))
    settings.policy.projects = [project.id.key]
    settings.policy.matchProjects = true
    let browser = try BrowserCapture(address: address, title: "私人标题", excerpt: "私人摘录").draft(in: w)
    #expect(browser.analyzeWebPage)
    var draft = try await w.collectionDraft(.text(address))
    #expect(draft.analyzeWebPage)
    draft.values["annotation"] = "私人批注"
    draft.values["thought"] = "私人备注"
    draft.values["excerpt"] = "私人摘录"
    let saved = try await w.save(draft)
    #expect(saved.values["webJob"] == "analyze")
    let row = try await completedWeb(w, saved.id)
    #expect(row.webFailureStage == nil && row.values["insight"] == "滨海植物观察记录")
    #expect(row.collectionTags.contains("海岸植被") && row.collectionTags.contains("自然观察"))
    #expect(row.resourceProjects == [project.id.key] && row.resourceLinks.first?.origin == .automatic)
    #expect(row.postProjectLabel(in: [project]) == L10n.text("已关联 ") + "海岸研究")
    #expect(row.xPost?.media.count == 2 && row.postText.contains("海风与松柏"))
    var edit = Draft(editing: row)
    edit.values["annotation"] = "新批注"
    let updated = try await w.save(edit)
    #expect(!updated.needsWebWork)
    #expect(await ai.analyses == 1)
    #expect(await ai.matches == 1)
    let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: nil, providers: [])
    let found = try #require(try await reopened.search("滨海植物观察", project: .project(project.id.key)).first)
    #expect(found.id == saved.id && found.resourceLinks == row.resourceLinks)
    #expect(try await reopened.projectMaterials(for: project.id).first?.text.contains("滨海植物观察记录") == true)
}

@Test func xPostQuickCaptureAndExistingPostAnalysisRespectPreferences() async throws {
    let settings = preferences(.fx)
    let fixture = PostFixture()
    let provider = XPostProvider(settings: settings, client: PublicReader { try await fixture.read($0, $1) })
    let ai = PostAnalysis()
    let gate = CollectionAI(defaults: PostDefaults())
    let w = try Composition.assemble(Composition.builtins, file: nil, ai: ai, embedding: nil, providers: [provider],
                                     decision: ai, collectionAI: gate, webSettings: settings)
    let project = try await w.save(Draft(new: "projects", values: ["name":"海岸研究"]))
    settings.policy.projects = [project.id.key]
    let input = QuickCaptureInput(text: address)
    #expect(input.analyzeLink)
    let saved = try await input.save(in: w, organize: false)
    let analyzed = try await completedWeb(w, saved.id)
    #expect(analyzed.values["webCategory"] == "自然" && analyzed.resourceProjects.isEmpty)
    #expect(await ai.analyses == 1)
    #expect(await ai.matches == 0)
    settings.policy.matchProjects = true
    settings.policy.autoLink = false
    try await w.processWeb(analyzed, analyze: false, refresh: false)
    let suggested = try await completedWeb(w, saved.id)
    #expect(suggested.resourceProjects.isEmpty && suggested.webSuggestions.map(\.id) == [project.id.key])
    #expect(suggested.postProjectLabel(in: [project]) == L10n.text("建议关联 ") + "海岸研究")
    #expect(await ai.analyses == 1)
    #expect(await ai.matches == 1)
    gate.settings.webEnabled = false
    let other = try Composition.assemble(Composition.builtins, file: nil, ai: ai, embedding: nil, providers: [provider],
                                         decision: ai, collectionAI: gate, webSettings: settings)
    let cached = try await completedWeb(other, input.save(in: other, organize: false).id)
    #expect(cached.postText.contains("海风与松柏") && cached.values["insight"] == nil)
    #expect(await ai.analyses == 1)
    gate.settings.webEnabled = true
    settings.policy.matchProjects = false
    await fixture.respond(503, embed: 503)
    try await other.processWeb(cached, analyze: true, refresh: false)
    let completed = try await completedWeb(other, cached.id)
    #expect(completed.values["insight"] == "滨海植物观察记录" && completed.webFailureStage == nil)
    #expect(await ai.analyses == 2)
    #expect(await ai.matches == 1)
}

@Test func xPostLinkFormsUseOneIdentityWithoutChangingTheOriginal() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, webSettings: preferences(.local))
    let original = try await workspace.save(workspace.quickDraft(address))
    #expect(!original.needsWebWork && original.values["url"] == address)
    #expect(original.xPostHandle == nil && original.webResource == .post)
    for path in ["x.com/i/status/123", "twitter.com/Lin/status/123", "mobile.twitter.com/Lin/status/123?x=2",
                 "www.x.com/Lin/status/123/video/1#video", "x.com/new_name/status/123/photo/4"] {
        let url = "https://" + path
        #expect(CapturedLink.identity(url) == "https://x.com/i/status/123")
        await #expect(throws: DuplicateBookmark.self) { try await workspace.save(workspace.quickDraft(url)) }
    }
    for path in ["x.com/Lin/status/0", "x.com/status/help", "x.com/Lin/status/123/more", "x.com:8000/Lin/status/123",
                 "x.com/i/search/status/123", "x.com.invalid/Lin/status/123", "example.com/Lin/status/123"] {
        #expect(WebResource.identify(try #require(URL(string: "https://" + path))) != .post)
    }
    #expect(WebResource.identify(try #require(URL(string: "https://x.com/Lin"))) == .profile)
}

@Test func xPostEmbedFallbackParsesRealAuthorParagraphsAndDate() async throws {
    let reader = PublicReader { url, accept in
        if url.host == "api.fxtwitter.com" { return PublicResponse(status: 503, data: Data(), mime: accept) }
        #expect(url.host == "publish.x.com")
        let parameters = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        #expect(parameters?.first(where: { $0.name == "url" })?.value == "https://x.com/i/status/123")
        let json = """
        {"author_name":"Ada","author_url":"https://x.com/ada","url":"https://x.com/ada/status/123",
         "html":"<blockquote><p lang='zh'>中文&amp;更多<br>第二行</p><a>March 21, 2006</a></blockquote>"}
        """
        return PublicResponse(status: 200, data: Data(json.utf8), mime: accept)
    }
    let result = try await XPostProvider(settings: preferences(.fx), client: reader).read(#require(URL(string: address)))
    #expect(result.metadata[.author] == "@ada" && result.metadata[.published] == "2006-03-21")
    #expect(result.text == "中文&更多\n第二行")
    #expect(result.metadata[.warning] != nil)
}

@Test func xPostDefaultSavesFullTextAndRetriesVideoThumbnail() async throws {
    let settings = WebPreferences(defaults: PostDefaults())
    #expect(settings.xPostMode == .fx)
    let builtins = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, webSettings: settings)
    #expect(builtins.provider(for: address) is any XPostServing)
    let text = String(repeating: "一段很长的中文推文🌊", count: 120) + "推文结尾"
    let fixture = PostFixture(response: """
    {"code":200,"status":{"id":"123","text":"", "raw_text":{"text":"\(text)"},
      "author":{"name":"小林","screen_name":"Lin"},
      "media":{"videos":[{"type":"video","thumbnail_url":"https://pbs.twimg.com/ext_tw_video_thumb/1/test?format=jpg&name=orig"}]}}}
    """)
    let provider = XPostProvider(settings: settings, client: PublicReader { try await fixture.read($0, $1) })
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "full.sqlite")
    let w = try Composition.assemble(Composition.builtins, file: file, embedding: nil, providers: [provider], webSettings: settings)
    let saved = try await w.save(w.quickDraft(address))
    let row = try await completedWeb(w, saved.id)
    #expect(row.xPost?.source == .fx && row.xPost?.media.first?.kind == .video)
    #expect(row.postText == text && row.values["meta.warning"] == nil)
    let requests = await fixture.imageURLs
    #expect(requests.compactMap(\.query) == ["format=jpg&name=medium", "format=jpg&name=small"])
    let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: nil, providers: [])
    let match = try #require(try await reopened.search("推文结尾").first)
    #expect(match.id == saved.id)
    let reader = try #require(reopened.collectionReader as? any XPostImageReading)
    let images = try await reader.postImages(for: row.id, revision: row.revision, compact: true)
    #expect(images["media0"].flatMap(NSImage.init(data:)) != nil)
}

@Test func xPostCompletesLegacyPreviewAndProtectsItOnRefresh() async throws {
    let settings = preferences(.embed)
    let fixture = PostFixture()
    let provider = XPostProvider(settings: settings, client: PublicReader { try await fixture.read($0, $1) })
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [provider], webSettings: settings)
    var draft = try w.quickDraft(address)
    draft.values["annotation"] = "私人批注"
    let saved = try await w.save(draft)
    let preview = try await completedWeb(w, saved.id)
    #expect(preview.needsFullPost && preview.postText == "简略版")
    #expect(preview.xPost?.source == .embed && preview.values["meta.warning"] != nil)
    var legacy = Draft(editing: preview)
    legacy.values["webXPostV1"] = #"{"avatar":false,"media":[],"quoteImage":false,"thread":[],"statistics":{}}"#
    let old = try await w.save(legacy)
    #expect(old.needsFullPost)
    try await w.requestXPost(old)
    let complete = try await completedWeb(w, saved.id)
    #expect(settings.xPostMode == .embed && !complete.needsFullPost)
    #expect(complete.xPost?.source == .fx && complete.xPost?.media.count == 2)
    #expect(complete.postText.contains("海风与松柏") && complete.values["annotation"] == "私人批注")
    try await w.processWeb(complete, analyze: false, refresh: true)
    let refreshed = try await completedWeb(w, saved.id)
    #expect(refreshed.values["webFetchError"] != nil && refreshed.postText == complete.postText)
    #expect(refreshed.xPost?.media == complete.xPost?.media)
    settings.xPostMode = .local
    await #expect(throws: WorkspaceError.self) { try await w.requestXPost(refreshed) }
}

@Test @MainActor func xPostArticleImagesKeepTheirParagraphsAndLoadBeyondGrid() async throws {
    let settings = preferences(.fx)
    let fixture = PostFixture(response: """
    {"code":200,"status":{"id":"123","text":"","author":{"name":"林","screen_name":"Lin"},
      "article":{"title":"标题","preview_text":"截断",
        "cover_media":{"media_info":{"original_img_url":"https://pbs.twimg.com/cover"}},
        "content":{"blocks":[{"text":"开头"},{"type":"atomic","text":" ","entityRanges":[{"key":7}]},
          {"text":"中段"},{"type":"atomic","text":"","entityRanges":[{"key":2}]},{"text":"结尾"}],
          "entityMap":[{"key":"2","value":{"data":{"mediaItems":[{"mediaId":"b"}]}}},
                       {"key":"7","value":{"data":{"mediaItems":[{"mediaId":"a"}]}}}]},
        "media_entities":[{"media_id":"b","media_info":{"original_img_url":"https://pbs.twimg.com/b","ext_alt_text":"乙"}},
                          {"media_id":"a","media_info":{"original_img_url":"https://pbs.twimg.com/a","ext_alt_text":"甲"}},
                          {"media_id":"c","media_info":{"original_img_url":"https://pbs.twimg.com/c"}},
                          {"media_id":"d","media_info":{"original_img_url":"https://pbs.twimg.com/d"}}]}}}
    """)
    let provider = XPostProvider(settings: settings, client: PublicReader { try await fixture.read($0, $1) })
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [provider], webSettings: settings)
    let saved = try await w.save(w.quickDraft(address))
    let row = try await completedWeb(w, saved.id)
    let post = try #require(row.xPost)
    #expect(row.postText == "标题\n\n开头\n\n中段\n\n结尾")
    let blocks = XPostCard.readingBlocks(row.postText, media: post.media).map { block in
        switch block {
        case .text(let text): text
        case .image(let image): image.alt ?? image.id
        }
    }
    #expect(blocks == ["标题", "media0", "开头", "甲", "中段", "乙", "结尾", "media3", "media4"])
    let reader = try #require(w.collectionReader as? any XPostImageReading)
    let compact = try await reader.postImages(for: row.id, revision: row.revision, compact: true)
    #expect(Set(compact.keys) == ["media0", "media1", "media2", "media3"])
    let all = try await reader.postImages(for: row.id, revision: row.revision)
    #expect(all.count == 5 && all.values.allSatisfy { NSImage(data: $0) != nil })
}

@Test func xPostQuoteAndImageOnlyThreadSurvivePartialRefresh() async throws {
    let settings = preferences(.fx)
    let fixture = PostFixture(response: """
    {"code":200,"status":{"id":"123","text":"正文","author":{"name":"林","screen_name":"Lin"},
      "quote":{"id":"99","text":"引用","author":{"name":"陈","screen_name":"Chen"},
        "media":{"photos":[{"type":"photo","url":"https://pbs.twimg.com/q1"},{"type":"photo","url":"https://pbs.twimg.com/q2"}]}}},
      "thread":[{"id":"124","text":"","author":{"name":"林","screen_name":"Lin"},
        "media":{"all":[{"type":"gif","thumbnail_url":"https://pbs.twimg.com/motion"}]}}]}
    """)
    let provider = XPostProvider(settings: settings, client: PublicReader { try await fixture.read($0, $1) })
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [provider], webSettings: settings)
    let saved = try await w.save(w.quickDraft(address))
    let row = try await completedWeb(w, saved.id)
    try await w.requestXThread(row)
    let thread = try await completedWeb(w, row.id)
    #expect(thread.xPost?.thread.first?.media?.first?.kind == .gif)
    let reader = try #require(w.collectionReader as? any XPostImageReading)
    let images = try await reader.postImages(for: row.id, revision: thread.revision)
    #expect(Set(images.keys) == ["quote", "quote1", "thread124.0"])
    let compact = try await reader.postImages(for: row.id, revision: thread.revision, compact: true)
    #expect(Set(compact.keys) == ["quote"])
    for path in ["/q2", "/motion"] {
        await fixture.failImage(path)
        let current = try await completedWeb(w, row.id)
        try await w.processWeb(current, analyze: false, refresh: true)
        let refreshed = try await completedWeb(w, row.id)
        #expect(refreshed.values["webFetchError"] != nil)
        #expect(try await reader.postImages(for: row.id, revision: refreshed.revision) == images)
    }
}

@Test func xPostOfficialAPIMatchesAuthorAndReferenceByID() async throws {
    let provider = XPostProvider(settings: preferences(.official), client: PublicReader { _, _ in
        Issue.record("官方 API 不应回退至其他内容接口")
        throw WorkspaceError.unavailable
    }, authorized: { url in
        #expect(url.host == "api.x.com" && url.path == "/2/tweets/123")
        #expect(url.absoluteString.contains("post.fields") && !url.absoluteString.contains("private"))
        let json = """
        {"data":{"id":"123","author_id":"1","text":"简略","note_post":{"text":"完整的长推文"},
        "public_metrics":{"like_count":2,"repost_count":3},"referenced_posts":[{"type":"quoted","id":"42"}]},
        "includes":{"users":[{"id":"2","name":"陈","username":"chen"},{"id":"1","name":"林","username":"lin"}],
        "posts":[{"id":"42","text":"被引用","author_id":"2"}]}}
        """
        return PublicResponse(status: 200, data: Data(json.utf8), mime: "application/json")
    })
    let result = try await provider.read(#require(URL(string: address)))
    #expect(result.text == "完整的长推文" && result.metadata[.author] == "@lin")
    #expect(result.post?.quote?.handle == "chen")
    #expect(result.post?.statistics["reposts"] == 3)
}

@Test func xPostQueueThreadTranslationReopenAndRefresh() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "fixture.sqlite")
    let settings = preferences(.fx)
    let fixture = PostFixture()
    let provider = XPostProvider(settings: settings, client: PublicReader { try await fixture.read($0, $1) })
    let ai = Translator()
    let gate = CollectionAI(defaults: PostDefaults())
    let w = try Composition.assemble(Composition.builtins, file: file, ai: ai, embedding: nil, providers: [provider],
                                     collectionAI: gate, webSettings: settings)
    var draft = try await w.collectionDraft(.text(address))
    draft.analyzeWebPage = false
    draft.values["annotation"] = "私人批注"
    draft.values["title"] = "私人标题"
    let saved = try await w.save(draft)
    let row = try await completedWeb(w, saved.id)
    #expect(await ai.calls == 0)
    #expect(row.title == "私人标题" && row.postName == "小林")
    #expect(row.postText == "海边的树\n\n海风与松柏 🌊\n\n#自然观察 #Tree")
    #expect(row.postDate == "2024-01-01")
    #expect(row.collectionTags.contains("自然观察") && !row.collectionTags.contains("status"))
    #expect(row.xPost?.media.map(\.kind) == [.photo, .video])
    #expect(row.xPost?.quote?.text == "引文内容" && row.xPost?.thread.isEmpty == true)
    #expect(row.xPost?.statistics["likes"] == 24)
    try await w.requestXThread(row)
    let thread = try await completedWeb(w, row.id)
    #expect(thread.xPost?.thread.map(\.id) == ["124"])
    let translated = try await w.translateXPost(thread)
    #expect(translated.postText == row.postText && translated.values["xTranslation"] == "中文译文示例")
    await #expect(throws: WorkspaceError.conflict) { try await w.translateXPost(thread) }
    gate.settings.webEnabled = false
    await #expect(throws: WorkspaceError.self) { try await w.translateXPost(translated) }
    #expect(await ai.calls == 1)
    await #expect(throws: WorkspaceError.conflict) { try await w.save(Draft(editing: thread)) }
    let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: nil, providers: [])
    for term in ["海风与松柏", "针叶林补充", "引文内容", "中文译文示例"] {
        #expect(try await reopened.search(term).map(\.id) == [row.id])
    }
    let reader = try #require(reopened.collectionReader as? any XPostImageReading)
    let images = try await reader.postImages(for: row.id, revision: translated.revision)
    #expect(Set(images.keys) == ["avatar", "media0", "media1", "quote"])
    #expect(try await reader.postImages(for: row.id, revision: saved.revision).isEmpty)
    await fixture.respond(429)
    try await w.processWeb(translated, analyze: false, refresh: true)
    let limited = try await completedWeb(w, row.id)
    #expect(limited.postText == translated.postText && limited.values["webFetchError"] != nil)
    #expect(limited.values["xTranslation"] == translated.values["xTranslation"])
    #expect(limited.xPost?.thread == translated.xPost?.thread)
    #expect(try await reader.postImages(for: row.id, revision: limited.revision) == images)
    settings.xPostMode = .local
    var change = Draft(editing: limited)
    change.values["url"] = "https://x.com/Lin/status/456"
    let updated = try await w.save(change)
    #expect(updated.xPost == nil && updated.values["xTranslation"] == nil && updated.postText.isEmpty)
    #expect(updated.values["annotation"] == "私人批注")
    #expect(try await reader.postImages(for: row.id, revision: updated.revision).isEmpty)
}

@Test(arguments: [403, 404]) func xPostRefreshPreservesCacheUntilConfirmedUnavailable(status: Int) async throws {
    let settings = preferences(.fx)
    let fixture = PostFixture()
    let provider = XPostProvider(settings: settings, client: PublicReader { try await fixture.read($0, $1) })
    let w = try Composition.assemble(Composition.builtins, file: nil, ai: Translator(), embedding: nil,
                                     providers: [provider], collectionAI: CollectionAI(defaults: PostDefaults()), webSettings: settings)
    var draft = try w.quickDraft(address)
    draft.analyzeWebPage = false
    draft.values["title"] = "私人标题"
    draft.values["annotation"] = "私人批注"
    draft.values["tags"] = "自留"
    let saved = try await w.save(draft)
    let row = try await completedWeb(w, saved.id)
    let translated = try await w.translateXPost(row)
    let reader = try #require(w.collectionReader as? any XPostImageReading)
    let images = try await reader.postImages(for: row.id, revision: translated.revision)
    #expect(images.count == 4)
    var current = translated
    for code in [503, status] {
        await fixture.respond(code)
        try await w.processWeb(current, analyze: false, refresh: true)
        current = try await completedWeb(w, row.id)
        #expect(current.values["webFetchError"] != nil)
        #expect(current.postText == translated.postText && current.values["xTranslation"] == "中文译文示例")
        #expect(current.values["webXPostV1"] == translated.values["webXPostV1"])
        #expect(try await reader.postImages(for: row.id, revision: current.revision) == images)
    }
    await fixture.respond(200)
    await fixture.respondToImages(503)
    try await w.processWeb(current, analyze: false, refresh: true)
    current = try await completedWeb(w, row.id)
    #expect(current.values["webFetchError"] != nil)
    #expect(try await reader.postImages(for: row.id, revision: current.revision) == images)
    await fixture.respond(status, embed: status)
    if status == 403 {
        try await w.requestXThread(current)
    } else {
        try await w.processWeb(current, analyze: false, refresh: true)
    }
    let unavailable = try await completedWeb(w, row.id)
    #expect(unavailable.values["webFetchError"] != nil)
    #expect(unavailable.values["url"] == address && unavailable.title == "私人标题")
    #expect(unavailable.values["annotation"] == "私人批注" && unavailable.collectionTags.contains("自留"))
    for key in ["sourceText", "webXPostV1", "xTranslation", "xPostContext", "previewAspect", "sourceImage"] {
        #expect(unavailable.values[key] == nil)
    }
    #expect(try await reader.postImages(for: row.id, revision: unavailable.revision).isEmpty)
    #expect(try await w.collectionReader?.preview(for: row.id) == nil)
    for term in ["海风与松柏", "中文译文示例", "引文内容"] {
        #expect(try await w.search(term).isEmpty)
    }
}

@Test(.timeLimit(.minutes(1))) func xPostCancelWhileFetchingCannotReplaceNewEdits() async throws {
    let settings = preferences(.fx)
    let (started, signal) = AsyncStream<Void>.makeStream()
    let (resume, release) = AsyncStream<Void>.makeStream()
    defer {
        signal.finish()
        release.finish()
    }
    let provider = XPostProvider(settings: settings, client: PublicReader { url, accept in
        #expect(url.host == "api.fxtwitter.com")
        signal.yield()
        for await _ in resume { break }
        return PublicResponse(status: 200, data: Data(article.utf8), mime: accept)
    })
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil,
                                     providers: [provider], webSettings: settings)
    let saved = try await w.save(w.quickDraft(address))
    try #require(saved.needsWebWork)
    for await _ in started { break }
    try await w.stopWeb(saved)
    let stopped = try await completedWeb(w, saved.id)
    var edit = Draft(editing: stopped)
    edit.values["annotation"] = "保留修改"
    let updated = try await w.save(edit)
    release.yield()
    let current = try #require(try await w.collectionReader?.records(keys: [saved.id.key]).first)
    #expect(current.revision == updated.revision && current.values["annotation"] == "保留修改")
    #expect(!current.needsWebWork && current.values["webFetchError"] == nil && current.xPost == nil)
}

@Test @MainActor func xPostCollectionCardsGrowThroughLastParagraphAndQuote() throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [])
    let model = Workbench(workspace, defaults: PostDefaults())
    let body = String(repeating: "山海之间，松柏随风摇曳。🌊 #自然观察\n", count: 80)
    let quote = String(repeating: "这是一段引用推文。\n", count: 60)
    let tail = String(repeating: "\n最后一段 @Lin", count: 12)
    func row(_ text: String, quoting: String) throws -> WorkspaceRecord {
        var post = XPostSupplement()
        post.media = [.init(id: "media0", kind: .photo, alt: nil)]
        post.quote = XPostPart(id: "98", name: "小陈", handle: "Chen", text: quoting, date: nil)
        let payload = String(decoding: try JSONEncoder().encode(post), as: UTF8.self)
        return WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "林", subtitle: address,
            values: ["url": address, "sourceURL": address, "meta.author": "@Lin", "sourceTitle": "林",
                     "sourceText": text, "webXPostV1": payload, "xPostContext": quoting,
                     "previewAspect": "1.5", "insight": "海岸观察记录"])
    }
    let original = try row(body, quoting: quote)
    let longer = try row(body + tail, quoting: quote)
    let both = try row(body + tail, quoting: quote + tail)
    #expect(longer.cardExcerpt == body + tail)
    #expect(String(XPostCard.linked(body + tail, interactive: false).characters) == longer.postText)
    #expect(original.postCardHeight(240) < longer.postCardHeight(240))
    #expect(longer.postCardHeight(240) < both.postCardHeight(240))
    for layout in CollectionLayout.allCases {
        let width: CGFloat = layout == .list ? 480 : 240
        func size(_ item: WorkspaceRecord) -> CGSize {
            let card = CollectionCard(model: model, group: CollectionGroup(members: [item], total: 1),
                width: width, layout: layout, selected: false, selection: CollectionTagSelection([item]),
                activate: { _ in },
                preview: {}, browse: {})
            return NSHostingView(rootView: card.recallAppearance()).fittingSize
        }
        let first = size(original)
        let second = size(longer)
        let third = size(both)
        #expect(first.width == width && second.width == width && third.width == width)
        #expect(second.height > first.height + 150)
        #expect(third.height > second.height + 150)
    }
}

@Test @MainActor func xPostManyPhotosAndVideosShareBoundedPreviews() throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [])
    let model = Workbench(workspace, defaults: PostDefaults())
    func row(count: Int, paragraphs: Int) throws -> WorkspaceRecord {
        var post = XPostSupplement()
        post.media = (0..<count).map { index in
            .init(id: "media\(index)", kind: index.isMultiple(of: 2) ? .video : .photo,
                  alt: "图 \(index)", beforeParagraph: index)
        }
        let payload = String(decoding: try JSONEncoder().encode(post), as: UTF8.self)
        return WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "林", subtitle: address,
            values: ["url": address, "sourceTitle": "林", "webXPostV1": payload,
                     "sourceText": String(repeating: "图文记录\n\n", count: paragraphs)])
    }
    let few = try row(count: 2, paragraphs: 5)
    let many = try row(count: 32, paragraphs: 5)
    let long = try row(count: 32, paragraphs: 150)
    #expect(XPostCard.frames(count: 32, size: CGSize(width: 250, height: 180)).count == 4)
    #expect(many.postCardHeight(250) == long.postCardHeight(250))
    func height(_ item: WorkspaceRecord, layout: CollectionLayout?) -> CGFloat {
        let card = XPostCard(model: model, row: item, layout: layout)
            .frame(width: layout == nil ? 500 : 250).recallAppearance()
        return NSHostingView(rootView: card).fittingSize.height
    }
    for layout in CollectionLayout.allCases {
        let compact = height(few, layout: layout)
        #expect(compact > 100 && compact < 460)
        #expect(height(long, layout: layout) == compact)
    }
    let detail = height(few, layout: nil)
    #expect(detail > ControlMetrics.postPreviewHeight)
    #expect(height(many, layout: nil) == detail)
    #expect(height(long, layout: nil) > detail)
}

@Test func xPostMediaOnlyUsesPublicDescriptionForAnalysis() throws {
    var post = XPostSupplement()
    func material() throws -> String {
        let payload = String(decoding: try JSONEncoder().encode(post), as: UTF8.self)
        let row = WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "林", subtitle: address,
            values: ["url": address, "sourceURL": address, "sourceTitle": "林", "webXPostV1": payload,
                     "annotation": "私人批注", "excerpt": "私人摘录"])
        return row.publicWebText
    }
    #expect(try material().isEmpty)
    post.media = [.init(id: "media0", kind: .photo, alt: "海边的松柏")]
    #expect(try material() == "林\n媒体描述 海边的松柏")
}

@Test @MainActor func xPostCardLayoutsAndAuthorFilter() async throws {
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [])
    let row = WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "Lin", subtitle: address,
        values: ["url": address, "meta.author": "@Lin", "sourceTitle": "林", "sourceText": "第一行\n第二行",
                 "insight": "摘要", "meta.published": "March 21, 2006"])
    #expect(row.cardExcerpt == row.postText && row.coverHeight(240) == 0)
    #expect(row.postDate == "March 21, 2006")
    let choices = await CollectionFilterOption.options(.xAuthor, rows: [row], projects: [])
    #expect(choices.first?.value == "@lin")
    var filters = CollectionFilters()
    filters.xAuthors = ["@lin"]
    #expect(filters.apply([row], all: [row]) == [row])
    filters.xAuthors = ["@other"]
    #expect(filters.apply([row], all: [row]).isEmpty)
    let links = XPostCard.linked("看 @Lin #话题 https://example.org")
    #expect(links.runs.compactMap(\.link).count == 3)
    for count in 1...4 {
        let bounds = CGRect(x: 0, y: 0, width: 168, height: 116)
        let frames = XPostCard.frames(count: count, size: bounds.size)
        #expect(frames.count == count)
        for (index, frame) in frames.enumerated() {
            #expect(bounds.contains(frame))
            #expect(!frames.dropFirst(index + 1).contains(where: { $0.intersects(frame) }))
        }
    }
    let model = Workbench(w)
    for layout in [CollectionLayout.waterfall, .grid, .list] {
        let view = XPostCard(model: model, row: row, layout: layout).frame(width: 178).recallAppearance()
        let size = NSHostingView(rootView: view).fittingSize
        #expect(size.width == 178 && size.height > 60)
    }
}
