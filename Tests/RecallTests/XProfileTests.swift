import AppKit
import Foundation
import SwiftUI
import Testing
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem
@testable import RecallPlatform

private let profileURL = "https://mobile.twitter.com/lIn/?s=private"
private let publicProfile = """
{"code":200,"user":{"id":"123","name":"小林","screen_name":"Lin",
 "description":"沿海植物观察 🌊\\n记录 #海岸 与松柏","location":"海边","protected":false,
 "website":{"url":"https://example.org/field?ref=private","display_url":"example.org"},
 "joined":"Wed Dec 19 20:20:32 +0000 2007","verification":{"verified":true,"type":"organization"},
 "followers":15432,"following":0,"statuses":327,
 "avatar_url":"https://pbs.twimg.com/profile_images/123/Lin_normal.jpg",
 "banner_url":"https://pbs.twimg.com/profile_banners/123/789"}}
"""

private actor ProfileFixture {
    var json = publicProfile
    var imagesFail = false
    private(set) var requests = 0

    func failImages() { imagesFail = true }
    func respond(_ body: String) { json = body }

    func read(_ url: URL, _ accept: String) throws -> PublicResponse {
        requests += 1
        #expect(url.query == nil && url.fragment == nil)
        if accept == "image/*" {
            #expect(url.host == "pbs.twimg.com")
            if imagesFail || url.lastPathComponent.contains("_400x400") {
                return PublicResponse(status: 503, data: Data(), mime: "")
            }
            let pixel = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
            return PublicResponse(status: 200, data: try #require(Data(base64Encoded: pixel)), mime: "image/png")
        }
        #expect(url.host == "api.fxtwitter.com")
        #expect(["/2/profile/lin", "/2/profile/id:123"].contains(url.path.lowercased()))
        return PublicResponse(status: 200, data: Data(json.utf8), mime: "application/json")
    }
}

private actor ProfileAnalysis: TextGeneration, DecisionServing {
    func generate(_ text: String) -> String {
        #expect(text.contains("小林") && text.contains("@Lin") && text.contains("沿海植物观察"))
        #expect(!text.contains("私人") && !text.contains("private") && !text.contains("pbs.twimg.com"))
        return #"{"summary":"滨海生态观察者","category":"生态","tags":["植物记录"],"topics":["海岸"]}"#
    }

    func evaluate(_ input: DecisionInput) -> WebVerdict {
        #expect(input.resource["insight"] == "滨海生态观察者")
        #expect(input.projects.map { $0["name"] } == ["海岸研究"])
        return WebVerdict(matches: [ProjectMatch(topic: 0.99, useful: 0.99)], importance: 1, research: 0, covered: false)
    }
}

@Test func xProfileLinksAndModesRespectOriginalDestinations() async throws {
    let settings = WebPreferences(defaults: PostDefaults())
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, webSettings: settings)
    for address in [profileURL, "https://www.x.com/LIN", "http://twitter.com/@Lin/#link", "https://x.com:443/lin"] {
        #expect(CapturedLink.identity(address) == "https://x.com/lin")
        #expect(WebResource.identify(try #require(URL(string: address))) == .profile)
    }
    for path in ["home", "EXPLORE", "login", "notifications", "settings", "i", "intent", "messages",
                 "search", "i/user/0", "i/lists/42", "Lin/status/42", "Lin/other", "a-b", "a%2Fb", "a123456789012345"] {
        #expect(WebResource.identify(try #require(URL(string: "https://x.com/" + path))) != .profile)
    }
    #expect(workspace.provider(for: profileURL) is XProfileProvider)
    #expect(workspace.provider(for: "https://x.com/lin/status/42") is XPostProvider)
    for mode in [XPostMode.local, .embed] {
        settings.xPostMode = mode
        #expect(workspace.provider(for: profileURL) == nil)
    }
    let saved = try await workspace.save(workspace.quickDraft(profileURL))
    #expect(saved.values["url"] == profileURL && !saved.needsWebWork && saved.title == "@lIn")
    await #expect(throws: DuplicateBookmark.self) { try await workspace.save(workspace.quickDraft("https://x.com/Lin")) }
    for tab in ["media","with_replies","articles","highlights"] {
        let link = "https://twitter.com/Lin/" + tab + "?s=20"
        let item = try await workspace.save(workspace.quickDraft(link))
        #expect(item.webResource == .profile && item.xProfileLink?.tab?.rawValue == tab)
        #expect(item.xDestination?.absoluteString == "https://x.com/lin/" + tab)
    }
}

@Test func xProfilePersistsBothImagesAndMatchesAuthorizedProject() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "profile.sqlite")
    let settings = WebPreferences(defaults: PostDefaults())
    let fixture = ProfileFixture()
    let ai = ProfileAnalysis()
    let provider = XProfileProvider(settings: settings, client: PublicReader { try await fixture.read($0, $1) })
    let w = try Composition.assemble(Composition.builtins, file: file, ai: ai, embedding: nil, providers: [provider],
                                     decision: ai, collectionAI: CollectionAI(defaults: PostDefaults()), webSettings: settings)
    let project = try await w.save(Draft(new: "projects", values: ["name": "海岸研究"]))
    _ = try await w.save(Draft(new: "projects", values: ["name": "私人项目"]))
    settings.policy.projects = [project.id.key]
    settings.policy.matchProjects = true
    var draft = try await w.collectionDraft(.text(profileURL))
    draft.values["annotation"] = "私人批注"
    draft.values["thought"] = "私人笔记"
    draft.values["excerpt"] = "私人摘录"
    let saved = try await w.save(draft)
    let row = try await completedWeb(w, saved.id)
    #expect(row.webFailureStage == nil)
    #expect(row.title == "小林" && row.xAuthorHandle == "@Lin" && row.webResource == .profile)
    #expect(row.profileBio == "沿海植物观察 🌊\n记录 #海岸 与松柏")
    #expect(row.postDate == "2007-12-19" && row.profileVerification == L10n.text("认证组织"))
    #expect(row.value("meta.followers") == "15432" && row.value("meta.following") == "0" && row.value("meta.posts") == "327")
    #expect(row.profileWebsite?.host == "example.org" && row.value("meta.location") == "海边")
    #expect(row.collectionTags.contains("海岸") && row.collectionTags.contains("植物记录"))
    #expect(row.postProjectLabel(in: [project]) == L10n.text("已关联 ") + "海岸研究")
    #expect(row.value("insight") == "滨海生态观察者")
    let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: nil, providers: [])
    let found = try #require(try await reopened.search("沿海植物观察", project: .project(project.id.key)).first)
    #expect(found.id == saved.id && found.value("annotation") == "私人批注")
    let reader = try #require(reopened.collectionReader as? any XPostImageReading)
    let cached = try await reader.postImages(for: found.id, revision: found.revision)
    #expect(Set(cached.keys) == ["media0", "banner"])
    #expect(cached.values.allSatisfy { NSImage(data: $0) != nil })

    await fixture.failImages()
    let failed = try await completedWeb(w, w.processWeb(row, analyze: false, refresh: true).id)
    #expect(failed.webFailureStage != nil && failed.profileBio == row.profileBio)
    #expect(try await reader.postImages(for: failed.id, revision: failed.revision) == cached)
    await fixture.respond(publicProfile.replacingOccurrences(of: #""id":"123""#, with: #""id":"456""#))
    let changed = try await completedWeb(w, w.processWeb(failed, analyze: false, refresh: true).id)
    #expect(changed.value("webFetchError").contains((AppLanguage.current == .english ? "another account" : "已更换")) && changed.value("meta.profileID") == "123")
    #expect(changed.value("insight") == row.value("insight") && changed.resourceProjects == row.resourceProjects)
    var edit = Draft(editing: changed)
    edit.values["url"] = "https://example.org"
    let replaced = try await w.save(edit)
    #expect(replaced.xAuthorHandle == nil && replaced.values["meta.banner"] == nil && replaced.profileBio.isEmpty)
    #expect(try await reader.postImages(for: replaced.id, revision: replaced.revision).isEmpty)
}

@Test func xProfileNumericLinksAndOfficialFields() async throws {
    let settings = WebPreferences(defaults: PostDefaults())
    let fixture = ProfileFixture()
    let provider = XProfileProvider(settings: settings, client: PublicReader { try await fixture.read($0, $1) },
        authorized: { url in
            #expect(url.host == "api.x.com")
            #expect(["/2/users/by/username/Lin", "/2/users/123"].contains(url.path))
            #expect(url.query?.contains("public_metrics") == true && url.query?.contains("private") == false)
            let body = """
            {"data":{"id":"123","name":"小林","username":"Lin","description":"沿海植物",
             "verified":true,"verified_type":"government","created_at":"2007-12-19T20:20:32.000Z",
             "url":"https://t.co/example","entities":{"url":{"urls":[{"expanded_url":"https://example.org/sea"}]}},
             "public_metrics":{"followers_count":42,"following_count":2,"tweet_count":312}}}
            """
            return PublicResponse(status: 200, data: Data(body.utf8), mime: "application/json")
        })
    let numeric = try #require(URL(string: "https://x.com/i/user/123?s=private"))
    let named = try #require(URL(string: "https://x.com/Lin/media?s=private"))
    #expect(try await provider.read(numeric).metadata[.author] == "@Lin")
    let requests = await fixture.requests
    settings.xPostMode = .official
    for url in [named, numeric] {
        let material = try await provider.read(url)
        #expect(material.metadata[.posts] == "312" && material.metadata[.followers] == "42")
        #expect(material.metadata[.verification] == "government" && material.metadata[.website] == "https://example.org/sea")
    }
    #expect(await fixture.requests == requests)
    settings.xPostMode = .fx
    await fixture.respond(#"{"code":200,"user":{"id":"55","name":"别人","screen_name":"Other"}}"#)
    for url in [named, numeric] {
        await #expect(throws: WorkspaceError.self) { try await provider.read(url) }
    }
    await fixture.respond(#"{"code":404}"#)
    await #expect(throws: WorkspaceError.self) { try await provider.read(named) }
    await fixture.respond(#"{"code":200,"user":{"id":"123","name":"林","screen_name":"Lin","website":{"url":"file:///tmp"},"avatar_url":"https://example.org/avatar"}}"#)
    let minimal = try await provider.read(named)
    #expect(minimal.preview == nil && minimal.metadata[.website] == nil)
}

@Test @MainActor func xProfileCardsKeepFullBioAndFilterSavedAuthor() async throws {
    let defaults = PostDefaults()
    let settings = WebPreferences(defaults: defaults)
    settings.xPostMode = .local
    let w = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, webSettings: settings)
    let model = Workbench(w, defaults: defaults)
    let post = try await w.save(w.quickDraft("https://x.com/Lin/status/123"))
    let other = try await w.save(w.quickDraft("https://x.com/Other/status/124"))
    let profile = try await w.save(w.quickDraft(profileURL))
    model.collectionPanel = .viewer([post], post.id)
    model.saveXProfile("@Lin")
    for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.collectionPanel == nil && model.route.detail == profile.id)
    model.showXAuthor("@Lin")
    let all = [post, other, profile]
    #expect(model.route.collectionFilters.apply(all, all: all) == [post, profile])
    #expect(try await w.list(profile.id.feature, query: "").count == 3)
    let choices = await CollectionFilterOption.options(.xAuthor, rows: all, projects: [])
    #expect(choices.count == 2)
    model.saveXProfile("@Other")
    for _ in 0..<100 where model.busy { try await Task.sleep(for: .milliseconds(10)) }
    let newID = try #require(model.route.detail)
    let newProfile = try #require(try await w.collectionReader?.records(keys: [newID.key]).first)
    #expect(newProfile.webResource == .profile && newProfile.xAuthorHandle == "@Other")
    #expect(!newProfile.needsWebWork)
    func card(_ body: String, _ layout: CollectionLayout) -> CGSize {
        var fields = profile.values
        fields["sourceTitle"] = "小林 · 海边观察站"
        fields["sourceText"] = body
        fields["meta.followers"] = "12345678"
        fields["meta.following"] = "0"
        fields["meta.posts"] = "351"
        fields["meta.banner"] = "https://pbs.twimg.com/profile_banners/123/789"
        let row = WorkspaceRecord(id: profile.id, revision: 2, title: "小林", subtitle: profileURL, values: fields)
        let card = CollectionCard(model: model, group: CollectionGroup(members: [row], total: 1),
            width: 196, layout: layout, selected: false, selection: CollectionTagSelection([row]),
            activate: { _ in },
            preview: {}, browse: {})
        return NSHostingView(rootView: card.recallAppearance()).fittingSize
    }
    for layout in CollectionLayout.allCases {
        let short = card("海边观察站", layout)
        let long = card(String(repeating: "海边观察站 🌊 #松柏\n", count: 20), layout)
        #expect(short.width == 196 && long.width == 196 && long.height > short.height + 300)
    }
}
