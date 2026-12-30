import AppKit
import SwiftUI
import Foundation
import GRDB
import Testing
import RecallContracts
@testable import RecallComposition
@testable import RecallDesignSystem
@testable import RecallPlatform
@testable import RecallProjects
@testable import RecallShell

struct ConversationTests {
    private func folder() throws -> URL {
        let path = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        return path
    }

    private func index(_ root: URL, _ path: String, _ write: (Database) throws -> Void) throws {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try DatabaseQueue(path: file.path).write(write)
    }

    @Test func detectsIndexesAndReadsOnlyRootTurns() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString.lowercased()
        let turn = UUID().uuidString
        let now = Int(Date().timeIntervalSince1970)
        try index(root, ".codex/state_5.sqlite") { db in
            try db.execute(sql: "CREATE TABLE threads(id, title, cwd, updated_at, source, rollout_path, archived)")
            for source in ["vscode", "subagent"] {
                let key = source == "vscode" ? id : UUID().uuidString
                try db.execute(sql: "INSERT INTO threads VALUES(?,?,?,?,?,NULL,0)",
                               arguments: [key, "调整排版", root.path, now, source])
            }
        }
        let history = ".codex/thread_history_1.sqlite"
        try index(root, history) { db in
            try db.execute(sql: "CREATE TABLE thread_turns(thread_id,turn_id,status,started_at,completed_at,rollout_ordinal)")
            try db.execute(sql: "INSERT INTO thread_turns VALUES(?,?,?, ?,NULL,1)", arguments: [id, turn, "inProgress", now])
            try db.execute(sql: "CREATE TABLE thread_items(thread_id,turn_id,started_at_ms)")
            try db.execute(sql: "INSERT INTO thread_items VALUES(?,?,?)", arguments: [id, turn, now * 1000])
        }
        let agy = ".gemini/antigravity/"
        try index(root, agy + "conversation_summaries.db") { db in
            try db.execute(sql: """
              CREATE TABLE conversation_summaries(conversation_id,title,workspace_uris,status,not_fully_idle,
                killed,last_user_input_time,last_modified_time,parent_conversation_id)
              """)
            let stamp = Date().ISO8601Format()
            try db.execute(sql: "INSERT INTO conversation_summaries VALUES(?,?,?,?,1,0,?,?,NULL)",
                           arguments: [id, "制作封面", "[]", "CASCADE_RUN_STATUS_RUNNING", stamp, stamp])
        }
        try index(root, agy + "conversations/" + id + ".db") { db in
            try db.execute(sql: "CREATE TABLE steps(idx,status); INSERT INTO steps VALUES(1,9)")
        }
        try index(root, "Library/Application Support/Cursor/User/workspaceStorage/example/state.vscdb") { db in
            try db.execute(sql: "CREATE TABLE ItemTable(key,value)")
            let headers: [[String: Any]] = [["composerId": id, "name": "定位", "status": "running", "lastUpdatedAt": now * 1000]]
            let data = try JSONSerialization.data(withJSONObject: ["allComposers": headers])
            try db.execute(sql: "INSERT INTO ItemTable VALUES(?,?)", arguments: ["composer.composerData", data])
        }
        let probe = AgentProbe(home: root, applications: [], binaries: [])
        let found = Set(AgentProbe.rules.filter { probe.detect($0).contains(.configuration) }
            .compactMap { ConversationApp(rawValue: $0.name.lowercased()) })
        #expect(found == [.codex, .antigravity, .cursor])
        let reader = LocalConversations(home: root)
        let first = try await reader.snapshot(sources: found, since: .now.addingTimeInterval(-60))
        #expect(first.unavailable.isEmpty)
        #expect(first.items.count == 3)
        let codex = try #require(first.items.first { $0.app == .codex })
        #expect(codex.phase == .running && codex.turn == turn && codex.title == "调整排版")
        #expect(ConversationOpener.link(for: codex)?.absoluteString == "codex://threads/" + id)
        let cursor = try #require(first.items.first { $0.app == .cursor })
        #expect(ConversationOpener.link(for: cursor)?.query == "id=" + id)
        #expect(first.items.contains { $0.app == .antigravity && $0.phase == .approval })
        try index(root, history) { db in
            try db.execute(sql: "UPDATE thread_turns SET status = ?, completed_at = ?", arguments: ["completed", now])
        }
        let last = try await reader.snapshot(sources: [.codex], since: .distantPast)
        #expect(last.items.first?.phase == .completed)
    }

    @Test func dshFramesAndPartialEvents() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString.lowercased()
        let path = root.appending(path: ".dsh/sessions/group/session-" + id)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let file = path.appending(path: "session.v4.jsonl")
        let header = """
        {"type":"session","id":"session-\(id)","delegationDepth":0}
        {"type":"session/title","data":{"title":"提取摘要"}}
        {"type":"turn/start","time":123000}

        """
        let reader = LocalConversations(home: root)
        func snapshot() async throws -> [AgentConversation] {
            try await reader.snapshot(sources: [.dsh], since: .distantPast).items
        }
        try Data((header + String(repeating: "x", count: 70000) + "\n{\"type\":").utf8).write(to: file)
        let running = try #require(try await snapshot().first)
        #expect(running.phase == .running && running.title == "提取摘要")
        #expect(ConversationOpener.link(for: running) == ConversationOpener.dshWebURL(ProcessInfo.processInfo.environment["DSH_WEB_URL"]))
        #expect(ConversationOpener.dshWebURL(nil).absoluteString == "http://127.0.0.1:3080/")
        #expect(ConversationOpener.dshWebURL("http://localhost:4080/").port == 4080)
        #expect(ConversationOpener.dshWebURL("file:///tmp/example") == ConversationOpener.dshWebURL(nil))
        let pending = header + "{\"type\":\"permission/request\",\"time\":124000}\n"
        try Data(pending.utf8).write(to: file)
        #expect(try await snapshot().first?.phase == .approval)
        let end = "{\"type\":\"turn/end\",\"data\":{\"reason\":{\"kind\":\"completed\"}}}\n"
        try Data((pending + end).utf8).write(to: file)
        #expect(try await snapshot().first?.phase == .completed)
        try Data(header.replacingOccurrences(of: "Depth\":0", with: "Depth\":1").utf8).write(to: file)
        #expect(try await snapshot().isEmpty)
        if ["/opt/homebrew/bin/zstd", "/usr/local/bin/zstd", "/usr/bin/zstd"].contains(where: FileManager.default.isExecutableFile) {
            // Single-segment zstd frames with raw blocks, as appended by a streaming recorder.
            func frame(_ text: String) -> Data {
                let count = text.utf8.count
                return Data([0x28, 0xb5, 0x2f, 0xfd, 0x20, UInt8(count),
                             UInt8(truncatingIfNeeded: count << 3) | 1, UInt8(count >> 5), 0]) + Data(text.utf8)
            }
            let compressed = file.appendingPathExtension("zstd")
            try FileManager.default.removeItem(at: file)
            try frame(header).write(to: compressed)
            #expect(try await snapshot().first?.phase == .running)
            let stream = try FileHandle(forWritingTo: compressed)
            try stream.seekToEnd()
            try stream.write(contentsOf: frame(end))
            try stream.close()
            let item = try #require(try await snapshot().first)
            #expect(item.phase == .completed && item.title == running.title)
        }
    }

    @Test func unavailableClientDoesNotHideOthers() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = UUID().uuidString.lowercased()
        let folder = root.appending(path: ".codex/sessions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "rollout-\(id).jsonl")
        let lines = """
        {"type":"event_msg","payload":{"type":"task_started","turn_id":"a"}}
        {"type":"event_msg","payload":{"type":"turn_aborted","turn_id":"a"}}
        {"type":
        """
        try Data(lines.utf8).write(to: file)
        try index(root, ".codex/state_5.sqlite") { db in
            try db.execute(sql: "CREATE TABLE threads(id, title, cwd, updated_at, source, rollout_path, archived)")
            try db.execute(sql: "INSERT INTO threads VALUES(?,NULL,NULL,?,?,?,0)",
                           arguments: [id, Date().timeIntervalSince1970, "cli", file.path])
        }
        try index(root, ".gemini/antigravity/conversation_summaries.db") { db in
            try db.execute(sql: "CREATE TABLE unknown(id)")
        }
        let reader = LocalConversations(home: root)
        let result = try await reader.snapshot(sources: [.codex, .antigravity], since: .distantPast)
        #expect(result.unavailable == [.antigravity])
        #expect(result.items.count == 1 && result.items.first?.phase == .interrupted)
    }

    @Test @MainActor func remindersHoverAndAcknowledgements() async throws {
        let suite = "RecallTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var workspace = try Composition.assemble(Composition.builtins, file: nil)
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        workspace.conversations = LocalConversations(home: root)
        let center = try #require(ConversationCenter(workspace: workspace, defaults: defaults) { _ in throw WorkspaceError.unavailable })
        let now = Date()
        let turn = UUID()
        var row = AgentConversation(app: .codex, key: UUID(), title: "测试", directory: nil,
                                    phase: .completed, turn: turn.uuidString, updated: now)
        let companion = AgentConversation(app: .dsh, key: UUID(), title: nil, directory: nil,
                                          phase: .running, turn: "1", updated: now)
        center.preferences.enabled = true
        center.receive([row, companion], now: now)
        #expect(center.isSeen(row) && center.flash.isEmpty)
        row.phase = .running
        center.receive([row, companion], now: now)
        center.requestedApproval(key: row.key, turn: UUID())
        #expect(center.active.first?.phase == .running)
        center.requestedApproval(key: row.key, turn: turn)
        #expect(center.active.first?.phase == .approval && center.flash.contains(row.id))
        row.phase = .completed
        center.receive([row, companion], now: now)
        #expect(!center.isSeen(row) && center.flash.contains(row.id))
        center.expand()
        #expect(!center.isSeen(row) && center.flash.isEmpty)
        center.collapse()
        center.receive([row, companion], now: now.addingTimeInterval(299))
        #expect(center.flash.isEmpty)
        center.receive([row, companion], now: now.addingTimeInterval(301))
        #expect(center.flash.contains(row.id))
        center.collapse()
        center.receive([row, companion], now: now.addingTimeInterval(610))
        #expect(center.flash.isEmpty)
        center.mute(row)
        let restored = try #require(ConversationCenter(workspace: workspace, defaults: defaults) { _ in })
        restored.receive([row], now: now)
        #expect(restored.isMuted(row) && !restored.isSeen(row))
        await center.open(row)
        #expect(!center.isSeen(row) && center.feedback != nil)
        restored.mute(row)
        await restored.open(row)
        #expect(restored.active.isEmpty)
        let final = try #require(ConversationCenter(workspace: workspace, defaults: defaults) { _ in })
        final.receive([row], now: now)
        #expect(final.isSeen(row) && !final.isMuted(row))
        center.preferences.enabled = false
    }

    @Test @MainActor func islandStaysMountedAndOnlyWidensForRunningSessions() throws {
        let suite = "RecallTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var workspace = try Composition.assemble(Composition.builtins, file: nil)
        workspace.conversations = IslandReader(items: [])
        let center = try #require(ConversationCenter(workspace: workspace, defaults: defaults) { _ in })
        var changes = [Bool]()
        center.panelChanged = { changes.append($0) }
        center.preferences.enabled = true
        let notch = CGSize(width: 179, height: 32)
        let island = ConversationIsland(center: center, notch: notch, available: CGSize(width: 1470, height: 956))
        func measure() -> CGSize {
            NSHostingView(rootView: island.fixedSize()).fittingSize
        }
        #expect(measure() == notch)
        center.expand()
        #expect(measure().height > notch.height && center.active.isEmpty)
        center.collapse()
        #expect(measure() == notch)
        let now = Date()
        var row = AgentConversation(app: .codex, key: UUID(), title: nil, directory: nil,
                                    phase: .completed, turn: UUID().uuidString, updated: now)
        center.receive([], now: now)
        center.receive([row], now: now)
        row.phase = .approval
        center.receive([row], now: now)
        #expect(measure() == notch && center.flash.isEmpty)
        center.expand()
        #expect(measure().height > notch.height)
        center.collapse()
        row.phase = .running
        center.receive([row], now: now)
        center.receive([row], now: now)
        #expect(measure().width == notch.width + 2 * IslandTheme.wing)
        center.receive([row], now: now, unavailable: [.codex])
        #expect(measure() == notch)
        #expect(center.sessions == [row] && center.active.isEmpty)
        center.receive([row], now: now)
        row.phase = .interrupted
        center.receive([row], now: now)
        center.receive([row], now: now.addingTimeInterval(301))
        #expect(!center.isSeen(row) && center.flash.isEmpty)
        row.phase = .running
        center.receive([row], now: now.addingTimeInterval(86401))
        #expect(measure() == notch)
        center.receive([row], now: now)
        row.phase = .completed
        center.receive([row], now: now)
        #expect(measure() == notch && center.flash.isEmpty)
        #expect(!center.isSeen(row))
        #expect(changes == [true])
        center.expand(pin: true)
        center.preferences.enabled = false
        #expect(changes == [true, false] && !center.expanded && !center.pinned)
    }

    @Test @MainActor func islandQuickActionsMigrateAndPersist() async throws {
        let suite = "RecallTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacy = """
        {"enabled":true,"hover":false,"approvals":true,"completions":false,"followMinutes":15,"style":"pixel"}
        """
        defaults.set(Data(legacy.utf8), forKey: "recall.conversations.preferences")
        var workspace = try Composition.assemble(Composition.builtins, file: nil)
        workspace.conversations = IslandReader(items: [])
        var performed = [ShortcutAction]()
        func load() throws -> ConversationCenter {
            let center = try #require(ConversationCenter(workspace: workspace, defaults: defaults) { _ in })
            center.quickActions = [ShortcutAction.temporaryNote, .screenshot, .clip, .quick].map { action in
                (action, MenuBarPanel.Item("Action", "note.text") { performed.append(action) })
            }
            return center
        }
        let center = try load()
        #expect(center.iconImage(for: .dsh)?.isValid == true)
        var openedWorkspace = false
        center.showWorkspace = { openedWorkspace = true }
        center.expand(pin: true)
        center.show()
        #expect(openedWorkspace && center.destination == nil && !center.expanded)
        #expect(center.preferences.enabled && !center.preferences.hover && center.preferences.followMinutes == 15)
        #expect(center.buttonSlots == [.temporaryNote, .screenshot, nil])
        center.buttonSlots[2] = .clip
        #expect(try load().islandButtons.map(\.action) == [.temporaryNote, .screenshot, .clip])
        center.expand(pin: true)
        center.perform(try #require(center.islandButtons.first))
        #expect(!center.expanded && !center.pinned && performed == [.temporaryNote])
        center.expand()
        center.perform(center.islandButtons[1])
        #expect(!center.expanded && performed == [.temporaryNote])
        try await Task.sleep(for: IslandTheme.captureDelay + .milliseconds(100))
        #expect(performed == [.temporaryNote, .screenshot])
        center.buttonSlots = [.clip, .clip, .settings, .quick]
        #expect(try load().buttonSlots == [.clip, nil, nil])
        center.buttonSlots = [nil, nil, nil]
        #expect(try load().islandButtons.isEmpty)
    }

    @Test @MainActor func islandFooterStaysUnderPointerAfterLeavingLastSession() async throws {
        _ = NSApplication.shared
        let suite = "RecallTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rows = ["整理资料", "修复布局"].map {
            AgentConversation(app: .dsh, key: UUID(), title: $0, directory: nil,
                              phase: .running, turn: "1", updated: .now)
        }
        var workspace = try Composition.assemble(Composition.builtins, file: nil)
        workspace.conversations = IslandReader(items: rows)
        let center = try #require(ConversationCenter(workspace: workspace, defaults: defaults) { _ in })
        center.preferences.enabled = true
        defer { center.preferences.enabled = false }
        center.receive(rows, now: .now)
        center.expand()
        let island = ConversationIsland(center: center, notch: CGSize(width: 180, height: 32),
                                        available: CGSize(width: 1280, height: 760))
        let size = island.panelSize
        var height: CGFloat = 0
        let root = island.fixedSize()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .frame(width: size.width, height: size.height, alignment: .top)
            .transaction { $0.disablesAnimations = true }
        let host = NSHostingView(rootView: root)
        let window = FloatingPanel(title: "", size: size)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let initial = height
        try #require(initial > IslandTheme.row * 2)
        let first = island.sessionHover(try #require(center.active.first).id)
        let last = island.sessionHover(try #require(center.active.last).id)
        first.wrappedValue = true
        host.layoutSubtreeIfNeeded()
        first.wrappedValue = false
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: IslandTheme.actionIn + .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        #expect(height == initial)

        last.wrappedValue = true
        host.layoutSubtreeIfNeeded()
        for _ in 0..<40 where height == initial {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
        }
        try #require(height == initial + IslandTheme.actions)
        // Move from the last row to the footer and pause past both previous dismissal delays.
        last.wrappedValue = false
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        #expect(height == initial + IslandTheme.actions)
        first.wrappedValue = true
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: IslandTheme.actionIn + .milliseconds(50))
        host.layoutSubtreeIfNeeded()
        #expect(height == initial + IslandTheme.actions)
        center.collapse()
        host.layoutSubtreeIfNeeded()
        #expect(!first.wrappedValue)
        center.expand()
        host.layoutSubtreeIfNeeded()
        #expect(height == initial)
    }

    @Test @MainActor func hoverRespectsPinAndSetting() async throws {
        let suite = "RecallTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var workspace = try Composition.assemble(Composition.builtins, file: nil)
        workspace.conversations = IslandReader(items: [])
        let center = try #require(ConversationCenter(workspace: workspace, defaults: defaults) { _ in })
        center.preferences.enabled = true
        defer { center.preferences.enabled = false }
        center.hover(true)
        center.hover(false)
        try await Task.sleep(for: .milliseconds(220))
        #expect(!center.expanded)
        center.hover(true)
        let deadline = ContinuousClock.now + .seconds(4)
        while !center.expanded && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        #expect(center.active.isEmpty && center.expanded && !center.pinned)
        center.receive([], now: .now)
        center.hover(false)
        center.hover(true)
        try await Task.sleep(for: .milliseconds(320))
        #expect(center.expanded)
        center.hover(false)
        try await Task.sleep(for: .milliseconds(320))
        #expect(!center.expanded)
        center.expand(pin: true)
        center.hover(false)
        try await Task.sleep(for: .milliseconds(400))
        #expect(center.expanded && center.pinned)
        center.collapse()
        center.preferences.hover = false
        center.hover(true)
        try await Task.sleep(for: .milliseconds(220))
        #expect(!center.expanded)
        center.clickIdleIsland()
        #expect(center.expanded && center.pinned)
    }

    @Test @MainActor func islandSurfaceStaysBlackAndLeavesClearSpace() throws {
        _ = NSApplication.shared
        let suite = "RecallTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let row = AgentConversation(app: .dsh, key: UUID(), title: nil, directory: nil,
                                    phase: .running, turn: "1", updated: .now)
        var workspace = try Composition.assemble(Composition.builtins, file: nil)
        workspace.conversations = IslandReader(items: [row])
        let center = try #require(ConversationCenter(workspace: workspace, defaults: defaults) { _ in })
        center.preferences.enabled = true
        defer { center.preferences.enabled = false }
        center.receive([row], now: .now)
        let island = ConversationIsland(center: center, notch: CGSize(width: 180, height: 32),
                                        available: CGSize(width: 1280, height: 760))
        let size = island.panelSize
        for (running, expanded) in [(true, false), (true, true), (false, false), (false, true)] {
            center.collapse()
            center.receive(running ? [row] : [], now: .now)
            if expanded { center.expand() }
            let root = island.fixedSize().frame(width: size.width, height: size.height, alignment: .top)
            let host = NSHostingView(rootView: root)
            let window = FloatingPanel(title: "", size: size)
            window.hasShadow = false
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            func sample(_ down: CGFloat, offset: CGFloat = 0) throws -> NSColor {
                let point = host.convert(NSPoint(x: size.width / 2 + offset, y: size.height - down), from: nil)
                let area = CGRect(x: point.x, y: point.y, width: 2, height: 2)
                let image = try #require(host.bitmapImageRepForCachingDisplay(in: area))
                host.cacheDisplay(in: area, to: image)
                return try #require(image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB))
            }
            if !running && !expanded {
                for down: CGFloat in [3, 28, 31, 34] {
                    #expect(try sample(down).alphaComponent == 0)
                }
                continue
            }
            for offset: CGFloat in [-110, 0, 110] {
                let black = try sample(3, offset: offset)
                #expect(black.alphaComponent == 1)
                #expect(black.redComponent == 0 && black.greenComponent == 0 && black.blueComponent == 0)
            }
            #expect(try sample(56).alphaComponent == (expanded ? 1 : 0))
            #expect(try sample(size.height - 10).alphaComponent == 0)
        }
    }

    @Test @MainActor func islandFitsNotchAndCapsLongLists() throws {
        let suite = "RecallTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var workspace = try Composition.assemble(Composition.builtins, file: nil)
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        workspace.conversations = LocalConversations(home: root)
        let center = try #require(ConversationCenter(workspace: workspace, defaults: defaults) { _ in })
        center.preferences.enabled = true
        defer { center.preferences.enabled = false }
        let notch = CGSize(width: 180, height: 38)
        func measure() -> CGSize {
            let island = ConversationIsland(center: center, notch: notch, available: CGSize(width: 1280, height: 760))
            return NSHostingView(rootView: island.fixedSize()).fittingSize
        }
        let items = (0..<40).map { index in
            AgentConversation(app: .dsh, key: UUID(), title: String(repeating: "标题", count: 90), directory: nil,
                              phase: index == 0 ? .approval : .running, turn: String(index), updated: .now)
        }
        center.receive(items, now: .now)
        let preview = measure()
        center.collapse()
        for style in ConversationCenter.Style.allCases {
            center.preferences.style = style.rawValue
            let compact = measure()
            #expect(compact.width == notch.width + 2 * IslandTheme.wing)
            #expect(compact.height == notch.height)
        }
        center.expand(pin: true)
        let full = measure()
        #expect(center.active.count == 40 && center.active.first?.phase == .approval)
        #expect(preview.height > notch.height && full.height > preview.height)
        #expect(full.width == IslandTheme.width && full.height < 760)
    }

    @Test func taskCreationIsAtomicAndPreservesOrigin() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appending(path: "test.sqlite")
        let workspace = try Composition.assemble(Composition.builtins, file: database)
        _ = try await workspace.save(Draft(new: "projects", values: ["name": "外层", "path": root.path]))
        let child = root.appending(path: "子项目")
        try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
        let project = try await workspace.save(Draft(new: "projects", values: ["name": "内部", "path": child.path]))
        let item = AgentConversation(app: .antigravity, key: UUID(), title: "整理会话索引", directory: child.path,
                                     phase: .running, turn: "1", updated: .now)
        async let a = workspace.conversationTask(item)
        async let b = workspace.conversationTask(item)
        let results = try await [a, b]
        #expect(results.filter(\.created).count == 1)
        #expect(results[0].record.id == results[1].record.id)
        #expect(results[0].record.projectID == project.id.key)
        let reopened = try Composition.assemble(Composition.builtins, file: database)
        let saved = try await reopened.conversationTask(item)
        #expect(!saved.created && saved.record.id == results[0].record.id)
        let search = try await reopened.list("tasks", query: "会话索引")
        #expect(search.count == 1)
        #expect(AgentConversation.linked(to: saved.record)?.id == item.id)
    }

    @Test func oldHookConfigurationCanUpgradeInPlace() async throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = UUID()
        let files = ProjectHookFiles(binary: root.appending(path: "Recall"))
        try await files.set(.codex, at: root.path, project: project, enabled: true)
        let path = root.appending(path: ".codex/hooks.json")
        var object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: [String: Any]])
        #expect(object["hooks"]?.removeValue(forKey: "PermissionRequest") != nil)
        try JSONSerialization.data(withJSONObject: object).write(to: path)
        #expect(try await files.state(.codex, at: root.path, project: project) == .legacy)
        try await files.set(.codex, at: root.path, project: project, enabled: true)
        #expect(try await files.state(.codex, at: root.path, project: project) == .installed)
    }
}

private struct IslandReader: ConversationReading {
    let items: [AgentConversation]

    func snapshot(sources: Set<ConversationApp>, since: Date) async throws -> ConversationSnapshot {
        ConversationSnapshot(items: items)
    }
}
