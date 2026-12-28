import Foundation
import XCTest

private typealias Frame = [String: Any]

private let resourceID = "00000000-0000-4000-a000-000000000001"
private let vaultID = "00000000-0000-4000-a000-000000000002"
private let spaceID = "00000000-0000-4000-a000-000000000003"

final class PluginTests: XCTestCase {
    private let grants = ["storage.private", "network.request", "extension.page",
                          "secrets.private", "search.provide", "url.open"]
    private var row: Frame {
        ["id": resourceID, "title": "中文资料 🧭", "url": "https://example.invalid/资料?private=1",
         "description": "Swift\n示例", "metadataStatus": "pending"]
    }

    private func storage(_ rows: [Frame] = []) -> Frame { ["revision": 3, "value": rows] }

    private func response(_ data: Frame, status: Int = 200) -> Frame {
        ["status": status, "body": ["success": true, "data": data]]
    }

    // Replay host replies against a new executable each time, including the real JSON Lines codec.
    private func runPlugin(_ action: String, values: Frame = [:], replies: [Frame] = [],
                           signedIn: Bool = true, permissions: [String]? = nil,
                           major: Int = 2, cancel: Bool = false, context: Frame = [:], collections: Bool = false) throws -> [Frame] {
        let directory = Bundle(for: PluginTests.self).bundleURL.deletingLastPathComponent()
        let path = ProcessInfo.processInfo.environment["NEXUS_TEST_BINARY"]
        let executable = path.map { URL(fileURLWithPath: $0) } ?? directory.appendingPathComponent("nexus-vault")
        let process = Process()
        let input = Pipe()
        let output = Pipe()
        let diagnostics = Pipe()
        process.executableURL = executable
        process.standardInput = input
        process.standardOutput = output
        process.standardError = diagnostics
        var invocation = context
        invocation["action"] = action
        invocation["values"] = values
        var frames: [Frame] = [
            ["id": "h-1", "method": "initialize", "params": [
                "protocol": ["major": major, "minor": 0], "granted": permissions ?? grants, "signedIn": signedIn,
                "collections": collections
            ]],
            ["id": "h-2", "method": action == "global" ? "search" : "invoke",
             "params": action == "global" ? values : invocation]
        ]
        if cancel { frames.append(["method": "cancel", "params": ["id": "h-2"]]) }
        for (index, reply) in replies.enumerated() {
            let key = reply["code"] == nil ? "result" : "error"
            frames.append(["id": "p-\(index + 1)", key: reply])
        }
        var data = Data()
        for frame in frames {
            data.append(try JSONSerialization.data(withJSONObject: frame))
            data.append(contentsOf: [13, 10])
        }
        try process.run()
        try input.fileHandleForWriting.write(contentsOf: data)
        try input.fileHandleForWriting.close()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(diagnostics.fileHandleForReading.readDataToEndOfFile().isEmpty)
        return try result.split(separator: 10).map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: $0) as? Frame)
        }
    }

    private func result(_ frames: [Frame]) throws -> Frame {
        XCTAssertEqual(frames.last?["id"] as? String, "h-2")
        return try XCTUnwrap(frames.last?["result"] as? Frame)
    }

    private func errorCode(_ frames: [Frame]) -> String? {
        (frames.last?["error"] as? Frame)?["code"] as? String
    }

    private func callbacks(_ frames: [Frame]) -> [String] {
        frames.compactMap { $0["method"] as? String }
    }

    func testRecentReadsOneScopedPageAndPreservesLocations() throws {
        let vaults = (1...28).map { ["id": String(format: "00000000-0000-4000-a000-%012d", $0), "title": "库\($0)"] }
        let items = (0..<24).map { index -> Frame in
            ["id": String(format: "11111111-1111-4111-a000-%012d", 24-index),
             "title": "资料 \(index)", "vaultId": vaults[index]["id"]!, "vaultTitle": "库\(index+1)",
             "spaceName": "示例", "thumbnail": "/api/v1/media/\(index)",
             "description": String(repeating: "长文本", count: 120) + " ![图](/api/v1/media/1)"]
        }
        for (tab, scope) in [("overview", "owned"), ("shared", "shared")] {
            let wall = try runPlugin(tab, replies: [response(["items": vaults])], collections: true)
            XCTAssertEqual(callbacks(wall), ["host.network.request"])
            let view = try XCTUnwrap(result(wall)["view"] as? Frame)
            let start = try XCTUnwrap((view["actions"] as? [Frame])?.first?["values"] as? [String: String])
            XCTAssertEqual(start, ["scope": scope])
            let first = try runPlugin("recent", values: start, replies: [
                response(["items": items, "nextCursor": "next+1"]), storage(), ["revision": 4]
            ], collections: true)
            XCTAssertEqual(callbacks(first), ["host.network.request", "host.storage.get", "host.storage.set"])
            var query = ["scope": scope, "sort": "createdAt", "order": "desc", "limit": "24"]
            let request = try XCTUnwrap(first[1]["params"] as? Frame)
            XCTAssertEqual(request["path"] as? String, "/api/v1/resources")
            XCTAssertEqual(request["query"] as? [String: String], query)
            let page = try XCTUnwrap(result(first)["view"] as? Frame)
            let cards = try XCTUnwrap(page["items"] as? [Frame])
            XCTAssertEqual(cards.compactMap { $0["id"] as? String }, items.compactMap { $0["id"] as? String })
            let preview = try XCTUnwrap(cards[0]["preview"] as? [String: String])
            XCTAssertEqual(preview["location"], "库1 / 示例")
            XCTAssertTrue(preview["description"]?.hasSuffix("![图](/api/v1/media/1)") == true)
            XCTAssertEqual((page["preview"] as? [String: String])?[vaultID], "/api/v1/media/1")
            let more = try XCTUnwrap((page["actions"] as? [Frame])?.first)
            XCTAssertEqual(more["action"] as? String, "load-more")
            let next = try XCTUnwrap(more["values"] as? Frame)
            let last = try runPlugin("load-more", values: next, replies: [
                response(["items": [], "nextCursor": NSNull()])
            ], collections: true)
            query["cursor"] = "next+1"
            XCTAssertEqual(callbacks(last), ["host.network.request"])
            XCTAssertEqual((last[1]["params"] as? Frame)?["query"] as? [String: String], query)
            XCTAssertNil((try result(last)["view"] as? Frame)?["actions"])
        }
    }

    func testRecentRejectsInvalidScopeAndRepeatedCursorWithoutScanning() throws {
        let invalid = try runPlugin("recent", values: ["scope": "other"], collections: true)
        XCTAssertEqual(errorCode(invalid), "invalid_params")
        XCTAssertTrue(callbacks(invalid).isEmpty)
        let repeated = try runPlugin("load-more", values: ["scope": "owned", "cursor": "next"],
                                     replies: [response(["items": [row], "nextCursor": "next"])], collections: true)
        XCTAssertEqual(errorCode(repeated), "provider_unavailable")
        XCTAssertEqual(callbacks(repeated), ["host.network.request"])
        let expired = try runPlugin("recent", values: ["scope": "shared"],
                                    replies: [response([:], status: 401), [:]], collections: true)
        XCTAssertEqual(errorCode(expired), "unauthorized")
        XCTAssertEqual(callbacks(expired), ["host.network.request", "host.session.clear"])
    }

    func testSignInUsesSecretReferenceAndSessionCheck() throws {
        let frames = try runPlugin("login", values: ["email": "demo@example.invalid", "password": "secret-1"],
                                   replies: [["status": 200], ["status": 200, "body": ["user": ["id": "example"]]]],
                                   signedIn: false)
        XCTAssertEqual(callbacks(frames), ["host.network.request", "host.network.request"])
        let login = try XCTUnwrap(frames[1]["params"] as? Frame)
        XCTAssertEqual(login["path"] as? String, "/api/auth/sign-in/email")
        XCTAssertNil((login["body"] as? Frame)?["password"])
        XCTAssertEqual((login["secretFields"] as? Frame)?["password"] as? String, "secret-1")
        XCTAssertNotNil(try result(frames)["view"])
        let home = try runPlugin("home")
        XCTAssertTrue(callbacks(home).isEmpty)
    }

    func testSaveRestartSearchAndOpen() throws {
        let saved = try runPlugin("save", values: row, replies: [
            storage(), response(["id": resourceID, "metadataStatus": "pending"], status: 201), [:]
        ])
        XCTAssertEqual(callbacks(saved), ["host.storage.get", "host.network.request", "host.storage.set"])
        let write = try XCTUnwrap(saved[3]["params"] as? Frame)
        XCTAssertEqual(write["expectedRevision"] as? Int, 3)
        let persisted = try XCTUnwrap(write["value"] as? [Frame])
        let hits = try runPlugin("global", values: ["query": "中文 SWIFT"], replies: [storage(persisted)],
                                 permissions: ["storage.private", "search.provide"])
        XCTAssertEqual(callbacks(hits), ["host.storage.get"])
        let items = try XCTUnwrap(try result(hits)["items"] as? [Frame])
        XCTAssertEqual(items.count, 1)
        let hit = try XCTUnwrap(items.first)
        XCTAssertEqual(hit["action"] as? String, "detail")
        XCTAssertTrue((hit["subtitle"] as? String)?.hasPrefix("Nexus Vault") == true)
        XCTAssertFalse(String(describing: hit).contains("private=1"))
        let detail = try runPlugin("detail", values: XCTUnwrap(hit["values"] as? Frame), replies: [storage(persisted)])
        let view = try XCTUnwrap(try result(detail)["view"] as? Frame)
        XCTAssertEqual(view["title"] as? String, "中文资料 🧭")
        XCTAssertEqual(callbacks(detail), ["host.storage.get"])
    }

    func testNoSearchWithoutConsentOrSession() throws {
        let query: Frame = ["query": "中文"]
        let denied = try runPlugin("global", values: query, permissions: ["storage.private"])
        XCTAssertEqual(errorCode(denied), "permission_denied")
        XCTAssertTrue(callbacks(denied).isEmpty)
        for frames in [try runPlugin("global", values: query, signedIn: false),
                       try runPlugin("global", values: ["query": "  \n"])] {
            XCTAssertTrue(callbacks(frames).isEmpty)
            XCTAssertEqual((try result(frames)["items"] as? [Frame])?.count, 0)
        }
    }

    func testSearchOrderAndLimit() throws {
        var other = row
        other["id"] = spaceID
        other["title"] = "示例"
        other["description"] = "中文"
        let frames = try runPlugin("global", values: ["query": "中文", "limit": 1], replies: [storage([other, row])])
        let items = try XCTUnwrap(try result(frames)["items"] as? [Frame])
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?["id"] as? String, resourceID)
    }

    func testCollectionsDeduplicateBySourceAndRetainOtherRows() throws {
        var star = row
        star["id"] = spaceID
        star["sourceResourceId"] = resourceID
        var other = row
        other["id"] = vaultID
        for (action, item) in [("stars", star), ("read-later", ["resource": row]), ("stash", row)] {
            let frames = try runPlugin(action, replies: [storage([row, other]), response(["items": [item]]), [:]])
            let write = try XCTUnwrap(frames.dropLast().last?["params"] as? Frame)
            let saved = try XCTUnwrap(write["value"] as? [Frame])
            XCTAssertEqual(saved.compactMap { $0["id"] as? String }, [resourceID, vaultID])
        }
    }

    func testSpaceCursorAndOrganize() throws {
        let frames = try runPlugin("resources", values: ["spaceId": spaceID, "cursor": "a+b="], replies: [
            storage(), response(["items": [row], "nextCursor": "second"]), [:]
        ])
        let network = try XCTUnwrap(frames[2]["params"] as? Frame)
        XCTAssertEqual((network["query"] as? Frame)?["cursor"] as? String, "a+b=")
        let view = try XCTUnwrap(try result(frames)["view"] as? Frame)
        let next = try XCTUnwrap((view["actions"] as? [Frame])?.first)
        XCTAssertEqual((next["values"] as? Frame)?["cursor"] as? String, "second")
        var stash = row
        stash["stash"] = true
        let moved = try runPlugin("move", values: ["id": resourceID, "spaceId": spaceID, "vaultId": vaultID],
                                  replies: [storage([stash]), response(["id": resourceID]), [:]])
        let request = try XCTUnwrap(moved[2]["params"] as? Frame)
        XCTAssertEqual(request["path"] as? String, "/api/v1/resource-stash/resources/\(resourceID)/organize")
        XCTAssertEqual((request["body"] as? Frame)?["targetSpaceId"] as? String, spaceID)
    }

    func testManualSyncBatchesAndSearch() throws {
        let scope: Frame = ["spaceId": spaceID, "spaceName": "研发", "cursor": "old"]
        let page = try runPlugin("resources", values: scope, replies: [
            storage(), response(["items": [row]]), ["revision": 4]
        ])
        let view = try XCTUnwrap(try result(page)["view"] as? Frame)
        let button = try XCTUnwrap((view["actions"] as? [Frame])?.first { $0["action"] as? String == "sync" })
        let values = try XCTUnwrap(button["values"] as? Frame)
        XCTAssertNil(values["cursor"])
        var other = row
        other["id"] = vaultID
        let frames = try runPlugin("sync", values: values, replies: [
            storage(), response(["items": [row], "nextCursor": "b+="]),
            response(["items": [other], "nextCursor": "c"]),
            response(["items": [row], "nextCursor": "d"]), ["revision": 4]
        ])
        XCTAssertEqual(callbacks(frames), ["host.storage.get", "host.network.request",
                                          "host.network.request", "host.network.request", "host.storage.set"])
        let query = try XCTUnwrap((frames[3]["params"] as? Frame)?["query"] as? Frame)
        XCTAssertEqual(query["cursor"] as? String, "b+=")
        XCTAssertEqual(query["spaceId"] as? String, spaceID)
        let write = try XCTUnwrap(frames[5]["params"] as? Frame)
        XCTAssertEqual(write["expectedRevision"] as? Int, 3)
        let rows = try XCTUnwrap(write["value"] as? [Frame])
        XCTAssertEqual(rows.count, 2)
        let summary = try XCTUnwrap(try result(frames)["view"] as? Frame)
        let next = try XCTUnwrap((summary["items"] as? [Frame])?.first)
        XCTAssertEqual((next["values"] as? Frame)?["cursor"] as? String, "d")
        let search = try runPlugin("global", values: ["query": "研发 中文"], replies: [storage(rows)])
        XCTAssertEqual(callbacks(search), ["host.storage.get"])
        XCTAssertEqual((try result(search)["items"] as? [Frame])?.count, 2)
    }

    func testSyncRejectsPartialResultsAndConflicts() throws {
        let values: Frame = ["collection": "resources", "vaultId": vaultID]
        let first = response(["items": [row], "nextCursor": "repeat"])
        for failure in [first, ["status": 500], response(["items": [row], "nextCursor": 1])] {
            let frames = try runPlugin("sync", values: values, replies: [storage(), first, failure])
            XCTAssertEqual(errorCode(frames), "provider_unavailable")
            XCTAssertFalse(callbacks(frames).contains("host.storage.set"))
        }
        let conflict = try runPlugin("sync", values: ["collection": "stash"], replies: [
            storage(), response(["items": [row]]), ["code": "conflict"]
        ])
        XCTAssertEqual(errorCode(conflict), "conflict")
        XCTAssertEqual(callbacks(conflict).count, 3)
        let denied = try runPlugin("sync", values: values, permissions: ["storage.private", "extension.page"])
        XCTAssertEqual(errorCode(denied), "permission_denied")
        XCTAssertTrue(callbacks(denied).isEmpty)
    }

    func testFailureDoesNotWriteOrRepeat() throws {
        for (status, code) in [(409, "conflict"), (403, "permission_denied"), (500, "provider_unavailable")] {
            let frames = try runPlugin("save", values: row, replies: [storage(), ["status": status]])
            XCTAssertEqual(callbacks(frames), ["host.storage.get", "host.network.request"])
            XCTAssertEqual(errorCode(frames), code)
        }
        let conflict = try runPlugin("save", values: row, replies: [
            storage(), response(["id": resourceID], status: 201), ["code": "conflict"]
        ])
        XCTAssertEqual(callbacks(conflict).filter { $0 == "host.network.request" }.count, 1)
        let view = try XCTUnwrap(try result(conflict)["view"] as? Frame)
        XCTAssertEqual(view["text"] as? String, "已保存到闪存，请刷新本地缓存。")
    }

    func testExpiredSessionClearsOnlyPrivateContext() throws {
        let frames = try runPlugin("stash", replies: [storage(), ["status": 401], [:]])
        XCTAssertEqual(callbacks(frames).last, "host.session.clear")
        XCTAssertEqual(errorCode(frames), "unauthorized")
        let logout = try runPlugin("logout", replies: [["status": 200], [:]])
        XCTAssertEqual(callbacks(logout), ["host.network.request", "host.session.clear"])
    }

    func testOnlineSearchToLocalSearchAndDetail() throws {
        let form = try runPlugin("online-search")
        XCTAssertTrue(callbacks(form).isEmpty)
        let query = "研发 & %_中文"
        let hit: Frame = ["vaultTitle": "研发", "spaceName": "工具", "resource": row]
        let results = try runPlugin("online-search", values: ["query": "  " + query + "\n"],
                                    replies: [storage(), response(["resources": [hit, hit]]), [:]])
        XCTAssertEqual(callbacks(results), ["host.storage.get", "host.network.request", "host.storage.set"])
        let request = try XCTUnwrap(results[2]["params"] as? Frame)
        XCTAssertEqual(request["path"] as? String, "/api/v1/search")
        XCTAssertEqual(request["method"] as? String, "GET")
        XCTAssertEqual(request["query"] as? [String: String], ["q": query])
        let view = try XCTUnwrap(try result(results)["view"] as? Frame)
        XCTAssertEqual((view["items"] as? [Frame])?.count, 1)
        let saved = try XCTUnwrap((results[3]["params"] as? Frame)?["value"] as? [Frame])
        XCTAssertEqual(saved.count, 1)

        let local = try runPlugin("global", values: ["query": "研发 工具 Swift"], replies: [storage(saved)])
        XCTAssertEqual(callbacks(local), ["host.storage.get"])
        let item = try XCTUnwrap((try result(local)["items"] as? [Frame])?.first)
        XCTAssertTrue((item["subtitle"] as? String)?.contains("研发 / 工具") == true)
        let detail = try runPlugin("detail", values: XCTUnwrap(item["values"] as? Frame), replies: [storage(saved)])
        XCTAssertEqual(callbacks(detail), ["host.storage.get"])
        XCTAssertEqual((try result(detail)["view"] as? Frame)?["title"] as? String, "中文资料 🧭")
    }

    func testOnlineSearchScopeAndRollback() throws {
        let values = ["query": "资料"]
        let denied = try runPlugin("online-search", values: values, permissions: ["extension.page", "storage.private"])
        XCTAssertTrue(callbacks(denied).isEmpty)
        XCTAssertEqual(errorCode(denied), "permission_denied")
        for query in ["   ", String(repeating: "中", count: 200)] {
            let invalid = try runPlugin("online-search", values: ["query": query])
            XCTAssertTrue(callbacks(invalid).isEmpty)
            XCTAssertEqual(errorCode(invalid), "invalid_params")
        }
        let bad = try runPlugin("online-search", values: values,
                                replies: [storage([row]), response(["resources": [["resource": row], ["id": "!"]]])])
        XCTAssertEqual(errorCode(bad), "provider_unavailable")
        XCTAssertEqual(callbacks(bad), ["host.storage.get", "host.network.request"])
        let empty = try runPlugin("online-search", values: values,
                                  replies: [storage([row]), response(["resources": []])])
        XCTAssertEqual(callbacks(empty), ["host.storage.get", "host.network.request"])
        let offline = try runPlugin("search", values: values, replies: [storage([row])])
        XCTAssertEqual(callbacks(offline), ["host.storage.get"])
    }

    func testCachePagingAndRevisionChecks() throws {
        let rows: [Frame] = (1...51).map { index in
            ["id": String(format: "00000000-0000-4000-a000-%012d", index), "title": "中文 \(index)"]
        }
        for id in ["cached", "search"] {
            let first = try runPlugin(id, values: ["query": "中文"], replies: [storage(rows)])
            let view = try XCTUnwrap(try result(first)["view"] as? Frame)
            XCTAssertEqual((view["items"] as? [Frame])?.count, 50)
            let actions = try XCTUnwrap(view["actions"] as? [Frame])
            let next = try XCTUnwrap(actions.first { $0["action"] as? String == id })
            var values = try XCTUnwrap(next["values"] as? Frame)
            let last = try runPlugin(id, values: values, replies: [storage(rows)])
            let page = try XCTUnwrap(try result(last)["view"] as? Frame)
            XCTAssertEqual((page["items"] as? [Frame])?.count, 1)
            values["revision"] = 1
            XCTAssertEqual(errorCode(try runPlugin(id, values: values, replies: [storage(rows)])), "conflict")
        }
    }

    func testClearOnlyWritesPrivateCacheAtExpectedRevision() throws {
        let cached = try runPlugin("cached", replies: [storage([row])])
        let view = try XCTUnwrap(try result(cached)["view"] as? Frame)
        let title = try XCTUnwrap(view["title"] as? String)
        XCTAssertTrue(title.contains("1 条"))
        XCTAssertTrue(title.contains("字节"))
        XCTAssertEqual(callbacks(cached), ["host.storage.get"])
        let stale = try runPlugin("clear-cache", values: ["revision": 1], replies: [storage([row])])
        XCTAssertEqual(errorCode(stale), "conflict")
        XCTAssertEqual(callbacks(stale), ["host.storage.get"])
        let cleared = try runPlugin("clear-cache", values: ["revision": 3], replies: [storage([row]), [:]])
        XCTAssertEqual(callbacks(cleared), ["host.storage.get", "host.storage.set"])
        let write = try XCTUnwrap(cleared[2]["params"] as? Frame)
        XCTAssertEqual(write["key"] as? String, "resources.v1")
        XCTAssertEqual(write["expectedRevision"] as? Int, 3)
        XCTAssertEqual((write["value"] as? [Frame])?.count, 0)
    }

    private var bookmarkContext: Frame {
        ["selection": "sel-42", "record": [
            "type": "bookmark", "revision": 7, "title": "示例收藏", "url": "https://example.invalid/资料?q=1#段落",
            "summary": "私有摘要", "projectID": "私有项目", "body": "私有正文"
        ]]
    }

    func testBookmarkFormAndConfirmedPost() throws {
        let permissions = grants + ["record.read"]
        let preview = try runPlugin("send-bookmark", permissions: permissions, context: bookmarkContext)
        XCTAssertTrue(callbacks(preview).isEmpty)
        let view = try XCTUnwrap(try result(preview)["view"] as? Frame)
        XCTAssertEqual(view["retainOnError"] as? Bool, true)
        let fields = try XCTUnwrap(view["fields"] as? [Frame])
        XCTAssertEqual(fields.map { $0["id"] as? String }, ["url", "title", "description"])
        XCTAssertEqual(fields[0]["readOnly"] as? Bool, true)
        XCTAssertEqual(fields[1]["value"] as? String, "示例收藏")
        XCTAssertNil(fields[2]["value"])
        let submit = try XCTUnwrap(view["submit"] as? Frame)
        XCTAssertEqual(submit["action"] as? String, "save-bookmark")
        var values = try XCTUnwrap(submit["values"] as? Frame)
        values["url"] = fields[0]["value"]
        values["title"] = "手动调整标题"
        values["description"] = "单独填写的描述"
        let posted = try runPlugin("save-bookmark", values: values, replies: [
            storage(), response(["id": resourceID], status: 201), ["revision": 4]
        ], permissions: permissions, context: bookmarkContext)
        XCTAssertEqual(callbacks(posted), ["host.storage.get", "host.network.request", "host.storage.set"])
        let request = try XCTUnwrap(posted[2]["params"] as? Frame)
        XCTAssertEqual(request["path"] as? String, "/api/v1/resource-stash")
        XCTAssertEqual(request["body"] as? [String: String], [
            "url": "https://example.invalid/资料?q=1#段落", "title": "手动调整标题", "description": "单独填写的描述"
        ])
        let source = try XCTUnwrap(request["source"] as? Frame)
        XCTAssertEqual(source["selection"] as? String, "sel-42")
        XCTAssertEqual(source["expectedRevision"] as? Int, 7)
        _ = try result(posted)
    }

    func testBookmarkChangedOrPermissionRemoved() throws {
        let values: Frame = ["url": "https://example.invalid/资料?q=1#段落", "expectedRevision": 7]
        let revoked = try runPlugin("save-bookmark", values: values, context: bookmarkContext)
        XCTAssertEqual(errorCode(revoked), "permission_denied")
        XCTAssertTrue(callbacks(revoked).isEmpty)
        for (key, value) in [("expectedRevision", 6 as Any), ("url", "https://other.invalid/" as Any)] {
            var changed = values
            changed[key] = value
            let frames = try runPlugin("save-bookmark", values: changed, permissions: grants + ["record.read"],
                                       context: bookmarkContext)
            XCTAssertEqual(errorCode(frames), "conflict")
            XCTAssertTrue(callbacks(frames).isEmpty)
        }
        let denied = try runPlugin("save-bookmark", values: values, replies: [["code": "permission_denied"]],
                                   permissions: grants + ["record.read"], context: bookmarkContext)
        XCTAssertEqual(errorCode(denied), "permission_denied")
        XCTAssertEqual(callbacks(denied), ["host.storage.get"])
        let wrongType: Frame = ["selection": "sel-42", "record": ["type": "note", "revision": 7, "url": "https://example.invalid"]]
        let invalid = try runPlugin("send-bookmark", permissions: grants + ["record.read"], context: wrongType)
        XCTAssertEqual(errorCode(invalid), "invalid_params")
        XCTAssertTrue(callbacks(invalid).isEmpty)
    }

    func testCaptureCommandPrefillsOnlyProvidedLinkAndTitle() throws {
        let capture = try runPlugin("capture", values: row)
        XCTAssertTrue(callbacks(capture).isEmpty)
        let view = try XCTUnwrap(try result(capture)["view"] as? Frame)
        let fields = try XCTUnwrap(view["fields"] as? [Frame])
        XCTAssertEqual(fields[0]["value"] as? String, row["url"] as? String)
        XCTAssertEqual(fields[1]["value"] as? String, row["title"] as? String)
        XCTAssertNil(fields[2]["value"])
        XCTAssertEqual((view["submit"] as? Frame)?["action"] as? String, "save")
        XCTAssertEqual(errorCode(try runPlugin("capture", values: ["url": "file:///x"])), "invalid_params")
    }

    func testDetailToDraftUsesCachedFieldsAndOnePermission() throws {
        for kind in ["note", "bookmark"] {
            let permissions = ["extension.page", "storage.private", "\(kind).propose"]
            let detail = try runPlugin("detail", values: ["id": resourceID], replies: [storage([row])],
                                       permissions: permissions)
            let view = try XCTUnwrap(try result(detail)["view"] as? Frame)
            let actions = try XCTUnwrap(view["actions"] as? [Frame])
            XCTAssertEqual(actions.compactMap { $0["action"] as? String }, ["copy", "draft-\(kind)"])
            var values = try XCTUnwrap(actions.last?["values"] as? Frame)
            values["title"] = "外部标题"
            values["url"] = "https://other.invalid"
            let frames = try runPlugin("draft-\(kind)", values: values, replies: [storage([row])],
                                       permissions: permissions, context: ["selection": "sel-1"])
            XCTAssertEqual(callbacks(frames), ["host.storage.get"])
            let output = try result(frames)
            let proposals = try XCTUnwrap(output["proposals"] as? [Frame])
            XCTAssertEqual(proposals.count, 1)
            let proposal = try XCTUnwrap(proposals.first)
            XCTAssertEqual(proposal["kind"] as? String, "\(kind).create")
            XCTAssertEqual(proposal["selection"] as? String, "sel-1")
            XCTAssertEqual(proposal["expectedRevision"] as? Int, 3)
            let key = kind == "note" ? "body" : "url"
            let address = try XCTUnwrap(row["url"] as? String)
            let text = kind == "note" ? "Swift\n示例\n\n" + address : address
            XCTAssertEqual(proposal["values"] as? [String: String], ["title": "中文资料 🧭", key: text])
            XCTAssertEqual((output["view"] as? Frame)?["text"] as? String, text)
        }
    }

    func testDraftRejectsRevocationStaleSelectionAndInvalidURL() throws {
        let values: Frame = ["id": resourceID, "expectedRevision": 3]
        let context: Frame = ["selection": "sel-1"]
        let permissions = grants + ["bookmark.propose"]
        let revoked = try runPlugin("draft-bookmark", values: values, context: context)
        XCTAssertEqual(errorCode(revoked), "permission_denied")
        XCTAssertTrue(callbacks(revoked).isEmpty)
        let missing = try runPlugin("draft-bookmark", values: values, permissions: permissions)
        XCTAssertEqual(errorCode(missing), "invalid_params")
        let stale = try runPlugin("draft-bookmark", values: values, replies: [["revision": 4, "value": [row]]],
                                  permissions: permissions, context: context)
        XCTAssertEqual(errorCode(stale), "conflict")
        var unsafe = row
        unsafe["url"] = "file:///example"
        let invalid = try runPlugin("draft-bookmark", values: values, replies: [storage([unsafe])],
                                    permissions: permissions, context: context)
        XCTAssertEqual(errorCode(invalid), "invalid_params")
        let cancelled = try runPlugin("draft-bookmark", values: values, permissions: permissions, cancel: true, context: context)
        XCTAssertEqual(errorCode(cancelled), "cancelled")
    }

    func testMagnetCaptureAndCopy() throws {
        let hash = String(repeating: "a", count: 40)
        let canonical = "magnet:?xt=urn:btih:" + hash.uppercased()
        let input = "magnet:?xt=urn:btih:" + hash + "&dn=示例&tr=tracker"
        let saved = try runPlugin("save", values: ["url": input], replies: [
            storage(), response(["id": resourceID], status: 201), [:]
        ])
        let body = try XCTUnwrap((saved[2]["params"] as? Frame)?["body"] as? Frame)
        XCTAssertEqual(body["url"] as? String, canonical)
        XCTAssertEqual(body["title"] as? String, "示例")
        let view = try XCTUnwrap(try result(saved)["view"] as? Frame)
        let actions = try XCTUnwrap(view["actions"] as? [Frame]).compactMap { $0["action"] as? String }
        XCTAssertTrue(actions.contains("copy"))
        XCTAssertFalse(actions.contains("open"))
        let rows = try XCTUnwrap((saved[3]["params"] as? Frame)?["value"] as? [Frame])
        let copy = try runPlugin("copy", values: ["id": resourceID], replies: [storage(rows)])
        XCTAssertEqual((try result(copy)["view"] as? Frame)?["text"] as? String, canonical)
        let bad = try runPlugin("save", values: ["url": "magnet:?xt=urn:btih:nope"], replies: [storage()])
        XCTAssertEqual(errorCode(bad), "invalid_params")
        XCTAssertEqual(callbacks(bad), ["host.storage.get"])
    }

    func testDriveSecretIsNotCachedOrProposed() throws {
        let address = "https://pan.baidu.com/s/example?ref=a%2Bb&pwd=demo#page"
        let clean = "https://pan.baidu.com/s/example?ref=a%2Bb#page"
        let saved = try runPlugin("save", values: ["url": address, "extractionCode": "secret-once"], replies: [
            storage(), response(["id": resourceID], status: 201), [:]
        ])
        let request = try XCTUnwrap(saved[2]["params"] as? Frame)
        XCTAssertEqual(request["secretFields"] as? [String: String], ["extractionCode": "secret-once"])
        XCTAssertNil((request["body"] as? Frame)?["extractionCode"])
        let rows = try XCTUnwrap((saved[3]["params"] as? Frame)?["value"] as? [Frame])
        XCTAssertEqual(rows.first?["url"] as? String, clean)
        XCTAssertFalse(String(describing: rows).contains("secret-once"))
        var legacy = row
        legacy["url"] = address
        let draft = try runPlugin("draft-bookmark", values: ["id": resourceID, "expectedRevision": 3],
                                  replies: [storage([legacy])], permissions: grants + ["bookmark.propose"],
                                  context: ["selection": "sel-example"])
        XCTAssertEqual((try result(draft)["view"] as? Frame)?["text"] as? String, clean)
        let wrong = try runPlugin("save", values: ["url": "https://example.invalid/s/example",
                                                   "extractionCode": "secret-once"], replies: [storage()])
        XCTAssertEqual(errorCode(wrong), "invalid_params")
        XCTAssertEqual(callbacks(wrong), ["host.storage.get"])
    }

    func testMetadataAndSummaryOnlyReadSelectedResource() throws {
        let data: Frame = ["description": "网页介绍", "fileCount": 2, "size": 1024,
                           "extra": ["aiSummary": ["status": "completed", "text": "中文摘要"],
                                     "http": ["content": "私有原文"]]]
        let remote: Frame = ["id": resourceID, "metadataStatus": "completed", "type": "http",
                             "metadata": ["provider": "http-page", "data": data]]
        let frames = try runPlugin("metadata", values: ["id": resourceID], replies: [storage([row]), response(remote)])
        XCTAssertEqual(callbacks(frames), ["host.storage.get", "host.network.request"])
        let request = try XCTUnwrap(frames[2]["params"] as? Frame)
        XCTAssertEqual(request["path"] as? String, "/api/v1/resources/" + resourceID)
        XCTAssertEqual(request["method"] as? String, "GET")
        let text = try XCTUnwrap((try result(frames)["view"] as? Frame)?["text"] as? String)
        XCTAssertTrue(text.contains("中文摘要"))
        XCTAssertTrue(text.contains("网页介绍"))
        XCTAssertFalse(text.contains("私有原文"))
        let wrong = try runPlugin("metadata", values: ["id": resourceID],
                                  replies: [storage([row]), response(["id": vaultID])])
        XCTAssertEqual(errorCode(wrong), "provider_unavailable")
    }

    func testAnnotationCreateAndClearRatingWithVersionCheck() throws {
        let blank = response(["id": resourceID, "annotation": NSNull()])
        let editor = try runPlugin("annotation", values: ["id": resourceID], replies: [storage([row]), blank])
        let form = try XCTUnwrap(try result(editor)["view"] as? Frame)
        let submit = try XCTUnwrap(form["submit"] as? Frame)
        var values = try XCTUnwrap(submit["values"] as? Frame)
        values["comment"] = "中文批注\n第二行"
        values["rating"] = 4
        values["checked"] = true
        let current: Frame = ["comment": "中文批注\n第二行", "rating": 4, "checked": true,
                              "updatedAt": "2026-12-01T10:00:00Z", "dataJson": ["custom": 1]]
        let saved = try runPlugin("save-annotation", values: values, replies: [
            storage([row]), blank, response(["annotation": current])
        ])
        _ = try result(saved)
        let request = try XCTUnwrap(saved[3]["params"] as? Frame)
        XCTAssertEqual(request["method"] as? String, "PATCH")
        XCTAssertEqual(request["path"] as? String, "/api/v1/resources/\(resourceID)/annotation")
        let body = try XCTUnwrap(request["body"] as? Frame)
        XCTAssertEqual(body["checked"] as? Bool, true)
        XCTAssertEqual(body["rating"] as? Int, 4)
        XCTAssertEqual(body["comment"] as? String, "中文批注\n第二行")
        let latest = response(["id": resourceID, "annotation": current])
        let conflict = try runPlugin("save-annotation", values: values, replies: [storage([row]), latest])
        XCTAssertEqual(errorCode(conflict), "conflict")
        XCTAssertEqual(callbacks(conflict), ["host.storage.get", "host.network.request"])
        values["version"] = current["updatedAt"]
        values["rating"] = 0
        let cleared = try runPlugin("save-annotation", values: values, replies: [
            storage([row]), latest, response(["annotation": current])
        ])
        let patch = try XCTUnwrap((cleared[3]["params"] as? Frame)?["body"] as? Frame)
        XCTAssertEqual(Array(patch.keys), ["rating"])
        XCTAssertTrue(patch["rating"] is NSNull)
        values["rating"] = 6
        let invalid = try runPlugin("save-annotation", values: values, replies: [storage([row]), latest])
        XCTAssertEqual(errorCode(invalid), "invalid_params")
    }

    private var batch: Frame {
        ["ids": [resourceID, vaultID, resourceID], "revision": 3, "vaultId": vaultID, "spaceId": spaceID,
         "vaultTitle": "新资料库", "spaceName": "新空间"]
    }

    func testBatchPickerTargetsAndAtomicVaultMove() throws {
        var second = row
        second["id"] = vaultID
        let snapshot = storage([row, second])
        let picker = try runPlugin("batch-select", values: batch, replies: [snapshot])
        let form = try XCTUnwrap(try result(picker)["view"] as? Frame)
        let field = try XCTUnwrap((form["fields"] as? [Frame])?.first)
        XCTAssertEqual((field["options"] as? [Frame])?.count, 2)
        let target: Frame = ["id": vaultID, "title": "新资料库", "spaces": [["id": spaceID, "name": "新空间"]]]
        let targets = try runPlugin("batch-targets", values: batch, replies: [snapshot, response(["items": [target]])])
        let list = try XCTUnwrap(try result(targets)["view"] as? Frame)
        let choice = try XCTUnwrap((list["items"] as? [Frame])?.first)
        XCTAssertNotNil(choice["confirm"])
        let confirmed = try XCTUnwrap(choice["values"] as? Frame)
        let moved = try runPlugin("batch-move", values: confirmed, replies: [
            snapshot, response(["action": "move", "items": [["id": resourceID], ["id": vaultID]]]), [:]
        ])
        XCTAssertEqual(callbacks(moved), ["host.storage.get", "host.network.request", "host.storage.set"])
        let request = try XCTUnwrap(moved[2]["params"] as? Frame)
        XCTAssertEqual(request["path"] as? String, "/api/v1/resources/transfer")
        XCTAssertEqual((request["body"] as? Frame)?["resourceIds"] as? [String], [resourceID, vaultID])
        let persisted = try XCTUnwrap((moved[3]["params"] as? Frame)?["value"] as? [Frame])
        XCTAssertEqual(persisted.compactMap { $0["spaceName"] as? String }, ["新空间", "新空间"])
        let failed = try runPlugin("batch-move", values: confirmed, replies: [snapshot, ["status": 409]])
        XCTAssertEqual(errorCode(failed), "conflict")
        XCTAssertEqual(callbacks(failed), ["host.storage.get", "host.network.request"])
    }

    func testStashPartialFailureAndInterruptedMove() throws {
        var first = row
        first["stash"] = true
        var second = first
        second["id"] = vaultID
        let snapshot = storage([first, second])
        let partial = try runPlugin("batch-move", values: batch, replies: [
            snapshot, response(["id": resourceID]), ["status": 409], [:]
        ])
        let report = try XCTUnwrap(try result(partial)["view"] as? Frame)
        XCTAssertEqual(report["title"] as? String, "已移动 1 / 2 条资源")
        let persisted = try XCTUnwrap((partial[4]["params"] as? Frame)?["value"] as? [Frame])
        XCTAssertEqual(persisted.compactMap { $0["stash"] as? Bool }, [false, true])
        let uncertain = try runPlugin("batch-move", values: batch, replies: [snapshot, ["status": 503]])
        XCTAssertEqual(callbacks(uncertain), ["host.storage.get", "host.network.request"])
        let stale = try runPlugin("batch-move", values: batch, replies: [["revision": 4, "value": [first, second]]])
        XCTAssertEqual(errorCode(stale), "conflict")
        XCTAssertEqual(callbacks(stale), ["host.storage.get"])
        let mixed = try runPlugin("batch-move", values: batch, replies: [storage([row, second])])
        XCTAssertEqual(errorCode(mixed), "invalid_params")
    }

    func testInvalidInputAndCancellation() throws {
        let invalid = try runPlugin("save", values: ["url": "file:///example"], replies: [storage()])
        XCTAssertEqual(errorCode(invalid), "invalid_params")
        XCTAssertEqual(callbacks(invalid), ["host.storage.get"])
        XCTAssertEqual(errorCode(try runPlugin("home", major: 1)), "incompatible_version")
        XCTAssertEqual(errorCode(try runPlugin("stash", cancel: true)), "cancelled")
    }
}
