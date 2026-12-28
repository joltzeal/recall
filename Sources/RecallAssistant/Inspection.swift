import Foundation
import GRDB
import RecallContracts

extension BotPreferences {
    var inspectionEnabled: Bool {
        initiative == .active || (initiative == .proactive && (inspectProjects || inspectTasks || discover))
    }
}

extension AssistantStore {
    /// Local, read-only inspection. Candidate text is never part of a later AI turn.
    func inspect(workspace: Workspace, now: Date) async throws -> Bool {
        let (book, last) = try await storage.read { db in
            (try Self.book(db), try Double.fetchOne(db, sql: "SELECT checked FROM assistant_book"))
        }
        let settings = book.settings
        guard settings.inspectionEnabled else { return false }
        let since = Date(timeIntervalSince1970: last ?? now.addingTimeInterval(-86400).timeIntervalSince1970)
        var candidates = [(String, String, [RecordID])]()
        let day = LocalDay.key(now)
        if settings.inspectTasks {
            for row in try await workspace.assistantRows(.tasks) where row.stage != .completed && !row.day.isEmpty && row.day <= day {
                candidates.append(("due-\(row.id.key)-\(row.day)", "\(row.day < day ? "已逾期" : "今日待办") · \(row.title)", [row.id]))
            }
        }
        if settings.inspectProjects {
            for row in try await workspace.assistantRows(.projects) where row.active {
                if let date = row.updated, now.timeIntervalSince(date) >= 7 * 86400 {
                    candidates.append(("project-\(row.id.key)-\(row.revision)", "「\(row.title)」已超过一周没有更新，需要跟进吗？", [row.id]))
                }
            }
        }
        if settings.discover, let knowledge = workspace.knowledge {
            for layout in [FeatureLayout.bookmarks, .notes] {
                let rows = try await workspace.assistantRows(layout)
                for row in rows.filter({ ($0.updated ?? .distantPast) >= since }).prefix(20) {
                    guard let source = workspace.collaborationSource(for: row) else { continue }
                    let words = workspace.discoveryTerms(for: source)
                    if words.isEmpty { continue }
                    let related = try await knowledge.search(words.joined(separator: " "), project: row.projectID,
                                                             excluding: row.id, semantic: false, limit: 3)
                    if let other = related.first {
                        let pair = [row.id.key.uuidString, other.id.key.uuidString].sorted().joined(separator: "-")
                        candidates.append(("pair-\(pair)", "重新发现 · 「\(row.title)」与「\(other.title)」可能有关。",
                                           [row.id, other.id]))
                    }
                }
            }
        }
        if settings.initiative == .active {
            let recent = try await storage.read { db in
                try Self.read(db, "WHERE stamp>=? AND status=? ORDER BY rowid DESC LIMIT 100",
                              [since.timeIntervalSince1970, BotStatus.done.rawValue])
            }
            let count = recent.filter { !$0.advisory }.count
            if count >= 3 { candidates.append(("summary-" + day, "已有 \(count) 份新成果，可以整理成阶段总结。", [])) }
        }
        let proposals = candidates
        return try await storage.write { db in
            guard try Self.book(db).revision == book.revision else { return false }
            let start = Calendar.current.startOfDay(for: now).timeIntervalSince1970
            let used = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM assistant_runs WHERE stamp>=? AND event LIKE 'advice-%'",
                                        arguments: [start]) ?? 0
            var remaining = settings.dailyLimit - used
            var created = false
            guard let job = book.jobs.first(where: { $0.id == BotProfile.primary && !$0.paused }) else { return false }
            for (key, message, ids) in proposals where remaining > 0 {
                var run = BotRun(job: job.id, text: "工作台巡检", date: now)
                run.materials = ids.map { BotMaterial(title: "查看关联记录", text: "", record: $0) }
                run.advisory = true
                run.status = .done
                run.result = message
                run.important = true
                run.finished = now
                run.notifyAt = Self.notifyDate(run, job: job, settings: settings, now: now)
                try Self.insert(run, in: db, event: "advice-" + key)
                if db.changesCount > 0 { remaining -= 1; created = true }
            }
            try db.execute(sql: "UPDATE assistant_book SET checked=?", arguments: [now.timeIntervalSince1970])
            return created
        }
    }
}
