import Foundation
import GRDB
import Testing
import RecallContracts
import RecallPlatform
import RecallBookmarks

private func temporaryDatabase() -> URL {
    FileManager.default.temporaryDirectory
        .appending(path: "RecallBookmarksTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        .appending(path: "bookmarks.sqlite")
}

private func makeBookmarkWorkspace(_ storage: Storage) throws -> (Feature, Workspace) {
    let feature = try Bookmarks.module.make(Services(storage: storage))
    return (feature, try Workspace([feature]))
}

@Suite(.serialized)
struct BookmarksBehaviorTests {
    @Test func webPageUpgradeRemovesOnlyExtractedTextAndRebuildsSearch() async throws {
        let file = temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let migrations = Bookmarks.module.migrations
        let address = "https://example.org/page"
        let fields = ["url": address, "sourceURL": address, "sourceText": "旧网页导航内容", "autoTags": "旧网页导航内容",
                      "excerpt": "手动摘录", "annotation": "手写批注", "thought": "阅读感想", "tags": "手动标签",
                      "insight": "网页摘要", "webCategory": "资料", "projectID": UUID().uuidString]
        let old: WorkspaceRecord
        do {
            let storage = try Storage(file: file, migrations: Array(migrations.prefix(9)))
            let feature = try Bookmarks.module.make(Services(storage: storage))
            let knowledge = LocalKnowledge(storage: storage, features: [feature], embedding: nil, adapters: [])
            let store = DocumentStore(.bookmarks, storage: storage) { _ in ("网页", address) }
            old = try await store.save(Draft(new: feature.id, values: fields))
            try await knowledge.prepare()
            #expect(try await knowledge.source(for: old.id, project: nil)?.text.contains("旧网页导航内容") == true)
            try await storage.write { db in
                try db.execute(sql: """
                    CREATE TRIGGER reject_index_change BEFORE DELETE ON knowledge_documents
                    BEGIN SELECT RAISE(ABORT, 'fixture'); END
                    """)
            }
            #expect(throws: DatabaseError.self) { try Storage(file: file, migrations: migrations) }
            #expect(try await store.records(keys: [old.id.key]).first?.values == fields)
            #expect(try await knowledge.source(for: old.id, project: nil)?.text.contains("旧网页导航内容") == true)
            try await storage.write { db in try db.execute(sql: "DROP TRIGGER reject_index_change") }
        }
        let storage = try Storage(file: file, migrations: migrations)
        let feature = try Bookmarks.module.make(Services(storage: storage))
        let knowledge = LocalKnowledge(storage: storage, features: [feature], embedding: nil, adapters: [])
        let workspace = try Workspace([feature], knowledge: knowledge)
        let row = try #require(try await workspace.collectionReader?.records(keys: [old.id.key]).first)
        #expect(row.values["sourceText"] == nil)
        #expect(abs(try #require(row.updated).timeIntervalSince(#require(old.updated))) < 0.001)
        for key in ["url", "excerpt", "annotation", "thought", "tags", "insight", "webCategory", "projectID"] {
            #expect(row.values[key] == fields[key])
        }
        #expect(try await workspace.search("旧网页导航内容").isEmpty)
        #expect(try await workspace.collaborationSources(matching: "旧网页导航内容").isEmpty)
        #expect(try await workspace.search("手动摘录").map(\.id) == [row.id])
        await #expect(throws: WorkspaceError.conflict) { try await workspace.save(Draft(editing: old)) }
        var edit = Draft(editing: row)
        edit.values["sourceText"] = "再次传入的网页正文"
        let saved = try await workspace.save(edit)
        #expect(saved.values["sourceText"] == nil && saved.values["insight"] == fields["insight"])
        let restarted = try Storage(file: file, migrations: migrations)
        let (reopened, _) = try makeBookmarkWorkspace(restarted)
        #expect(try await reopened.reader.list(query: "网页摘要").first?.values == saved.values)
    }

    @Test func savesChinesePathPortQueryFragmentAndDefaultHostTitle() async throws {
        let storage = try Storage(file: nil, migrations: Bookmarks.module.migrations)
        let (feature, workspace) = try makeBookmarkWorkspace(storage)
        #expect(Bookmarks.module.id.value == "bookmarks")

        let link = "https://example.org:8080/文档/路径?sort=date&q=中文#参考"
        let saved = try await workspace.save(feature.draft(text: "  \(link)  "))
        #expect(saved.values["url"] == link)
        #expect(saved.subtitle == link)
        #expect(saved.title == "example.org")
        for term in ["文档", "路径", "sort=date", "中文", "参考", "example.org"] {
            #expect(try await feature.reader.list(query: term) == [saved])
        }
        #expect(try await feature.reader.list(query: "不存在的词").isEmpty)

        let localLink = "http://localhost:3000/项目?tab=一#节"
        var titled = feature.draft(text: localLink)
        titled.values["title"] = "  本地服务  "
        let local = try await workspace.save(titled)
        #expect(local.values["url"] == localLink)
        #expect(local.subtitle == localLink)
        #expect(local.title == "本地服务")
        #expect(try await feature.reader.list(query: "项目").contains(local))
        #expect(try await feature.reader.list(query: "本地服务") == [local])
    }

    @Test func absentEmptyOrBlankTitleFallsBackToHostAndCustomTitleIsTrimmed() async throws {
        let storage = try Storage(file: nil, migrations: Bookmarks.module.migrations)
        let (feature, workspace) = try makeBookmarkWorkspace(storage)

        let absent = feature.draft(text: "https://one.example/一")
        #expect(absent.values["title"] == nil)
        let first = try await workspace.save(absent)
        #expect(first.title == "one.example")
        #expect(first.subtitle == "https://one.example/一")

        var empty = feature.draft(text: "http://two.example:8080/二")
        empty.values["title"] = ""
        let second = try await workspace.save(empty)
        #expect(second.title == "two.example")
        #expect(second.subtitle == "http://two.example:8080/二")

        var blank = feature.draft(text: "https://three.example/三")
        blank.values["title"] = " \t\n "
        let third = try await workspace.save(blank)
        #expect(third.title == "three.example")

        var custom = feature.draft(text: "https://four.example/四")
        custom.values["title"] = "  自定义标题 😀 \n"
        let fourth = try await workspace.save(custom)
        #expect(fourth.title == "自定义标题 😀")
        #expect(fourth.subtitle == "https://four.example/四")
        #expect(fourth.values["title"] == "  自定义标题 😀 \n")
    }

    @Test func addressAndIndependentSummarySurviveReopenAndRemainSearchable() async throws {
        let url = temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let migrations = Bookmarks.module.migrations
        let link = "https://example.org:8443/文档/路径?sort=date&q=中文#参考"
        let summary = "独立收藏摘要🙂\n第二行说明"
        var saved: WorkspaceRecord

        do {
            let storage = try Storage(file: url, migrations: migrations)
            let (feature, workspace) = try makeBookmarkWorkspace(storage)
            var draft = feature.draft(text: " \(link) ")
            draft.values["summary"] = summary
            saved = try await workspace.save(draft)
            #expect(saved.values["url"] == link)
            #expect(saved.values["summary"] == summary)
            #expect(saved.subtitle == link)
            #expect(saved.title == "example.org")
        }

        do {
            let storage = try Storage(file: url, migrations: migrations)
            let (feature, workspace) = try makeBookmarkWorkspace(storage)
            let reopened = try #require(try await feature.reader.list(query: "").first)
            #expect(reopened.id == saved.id)
            #expect(reopened.revision == saved.revision)
            #expect(reopened.title == saved.title)
            #expect(reopened.subtitle == link)
            #expect(reopened.values["url"] == link)
            #expect(reopened.values["summary"] == summary)
            for term in ["文档", "路径", "sort=date", "中文", "参考", "独立收藏摘要", "第二行说明"] {
                #expect(try await feature.reader.list(query: term) == [reopened])
            }

            var edit = Draft(editing: reopened)
            edit.values["summary"] = "修订摘要：仍可检索"
            let updated = try await workspace.save(edit)
            #expect(updated.revision == saved.revision + 1)
            #expect(updated.values["url"] == link)
            #expect(updated.values["summary"] == "修订摘要：仍可检索")
            #expect(updated.subtitle == link)
            #expect(updated.title == "example.org")
            #expect(try await feature.reader.list(query: "修订摘要") == [updated])
            #expect(try await feature.reader.list(query: "独立收藏摘要").isEmpty)
            #expect(try await feature.reader.list(query: "文档") == [updated])
        }

        let storage = try Storage(file: url, migrations: migrations)
        let (feature, _) = try makeBookmarkWorkspace(storage)
        let final = try #require(try await feature.reader.list(query: "修订摘要").first)
        #expect(final.values["url"] == link)
        #expect(final.values["summary"] == "修订摘要：仍可检索")
        #expect(final.subtitle == link)
        #expect(final.title == "example.org")
    }

    @Test func rejectsMissingHostAndNonHTTPSchemesWithoutSaving() async throws {
        let storage = try Storage(file: nil, migrations: Bookmarks.module.migrations)
        let (feature, workspace) = try makeBookmarkWorkspace(storage)
        let invalidInputs = [
            "", "   ", "example.org/path", "//example.org/path",
            "ftp://example.org/file", "ftps://example.org/file", "file:///tmp/a",
            "javascript:alert(1)", "mailto:user@example.org", "data:text/plain,hello",
            "ws://example.org/socket", "wss://example.org/socket",
            "https://", "http:///path", "https:///path",
            "https://?query=1", "https://#fragment", "https://:8080/path",
            "http:example.org", "https://@/path"
        ]
        for input in invalidInputs {
            var draft = feature.draft(text: input)
            draft.values["title"] = "不应保存"
            await #expect(throws: WorkspaceError.self) { try await workspace.save(draft) }
        }
        #expect(try await feature.reader.list(query: "").isEmpty)
    }

    @Test func successfulRecordSurvivesFailedUpdateAndValidationLeavesItUntouched() async throws {
        let storage = try Storage(file: nil, migrations: Bookmarks.module.migrations)
        let (feature, workspace) = try makeBookmarkWorkspace(storage)
        let link = "https://example.org:8080/文档?sort=date#参考"
        let saved = try await workspace.save(feature.draft(text: link))

        var invalidEdit = Draft(editing: saved)
        invalidEdit.values["url"] = "ftp://example.org/文档"
        await #expect(throws: WorkspaceError.self) { try await workspace.save(invalidEdit) }
        #expect(try await feature.reader.list(query: "文档") == [saved])

        try await storage.write { db in
            try db.execute(sql: """
                CREATE TRIGGER bookmarks_failure AFTER UPDATE ON bookmarks
                BEGIN SELECT RAISE(ABORT,'failed'); END
                """)
        }
        var edit = Draft(editing: saved)
        edit.values["title"] = "标题"
        let changed = edit
        await #expect(throws: DatabaseError.self) { try await workspace.save(changed) }
        #expect(try await feature.reader.list(query: "文档") == [saved])
    }
}
