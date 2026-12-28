import Foundation
import GRDB
import RecallContracts
import RecallPlatform

struct SiteStore: Sendable {
    let storage: Storage

    private static func environment(_ row: Row) -> SiteEnvironment {
        var item = SiteEnvironment(id: row["id"])
        item.revision = row["revision"]
        item.name = row["name"]
        item.icon = row["icon"]
        item.note = row["note"]
        return item
    }

    private static func record(_ row: Row) -> SiteRecord {
        var item = SiteRecord(id: row["id"])
        item.revision = row["revision"]
        item.name = row["name"]
        item.environment = row["environment"]
        item.local = row["local"]
        item.remote = row["remote"]
        item.starred = row["starred"]
        item.monitored = row["monitored"]
        return item
    }

    private static func check(_ row: Row) throws -> SiteCheck {
        guard let line = SiteLine(rawValue: row["line"]) else { throw WorkspaceError.unavailable }
        let response: SiteResponse
        if let code: Int = row["code"] {
            response = SiteResponse(code: code, milliseconds: row["milliseconds"])
        } else if let value: String = row["failure"], let failure = SiteResponse.Failure(rawValue: value) {
            response = SiteResponse(failure: failure, milliseconds: row["milliseconds"])
        } else { throw WorkspaceError.unavailable }
        return SiteCheck(id: row["id"], site: row["site"], line: line,
                         date: Date(timeIntervalSince1970: row["stamp"]), response: response,
                         since: Date(timeIntervalSince1970: row["since"]), isEvent: row["event"])
    }

    func snapshot(now: Date) async throws -> SiteSnapshot {
        try await storage.read { db in
            let environments = try Row.fetchAll(db, sql: "SELECT * FROM sites_environments ORDER BY rowid")
                .map(Self.environment)
            let rows = try Row.fetchAll(db, sql: "SELECT * FROM sites_entries ORDER BY rowid")
            let cursor = try Row.fetchCursor(db, sql: """
                SELECT * FROM sites_checks WHERE stamp > ? AND stamp <= ? ORDER BY stamp, id
                """, arguments: [now.timeIntervalSince1970 - 86400, now.timeIntervalSince1970])
            var history = [UUID: [SiteCheck]]()
            var events = [SiteCheck]()
            while let row = try cursor.next() {
                let check = try Self.check(row)
                history[check.site, default: []].append(check)
                if check.isEvent { events.append(check) }
            }
            let reports = rows.map { row in
                let site = Self.record(row)
                return SiteReport(site: site, checks: history[site.id] ?? [], now: now,
                                  resumed: Date(timeIntervalSince1970: row["resumed"]))
            }
            return SiteSnapshot(environments: environments, reports: reports, events: events.reversed(), date: now)
        }
    }

    func save(_ draft: SiteEnvironment) async throws -> SiteEnvironment {
        try await storage.write { db in
            var item = draft
            item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            item.note = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.name.isEmpty, item.name.count <= 48 else { throw WorkspaceError.invalid(L10n.text("请填写 1 至 48 字的环境名称。")) }
            guard item.note.count <= 80 else { throw WorkspaceError.invalid(L10n.text("环境备注最多 80 字。")) }
            let revision = try Int.fetchOne(db, sql: "SELECT revision FROM sites_environments WHERE id = ?", arguments: [item.id])
            guard (revision ?? 0) == item.revision else { throw WorkspaceError.conflict }
            let key = item.name.precomposedStringWithCanonicalMapping.lowercased()
            guard try Int.fetchOne(db, sql: """
                SELECT 1 FROM sites_environments WHERE nameKey = ? AND id != ?
                """, arguments: [key, item.id]) == nil else { throw WorkspaceError.invalid("已有同名环境，请换一个名称。") }
            item.revision += 1
            try db.execute(sql: """
                INSERT INTO sites_environments (id, revision, name, nameKey, icon, note) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET revision = excluded.revision, name = excluded.name,
                    nameKey = excluded.nameKey, icon = excluded.icon, note = excluded.note
                """, arguments: [item.id, item.revision, item.name, key, item.icon, item.note])
            return item
        }
    }

    func remove(_ item: SiteEnvironment) async throws {
        try await storage.write { db in
            try db.execute(sql: """
                UPDATE sites_entries SET environment = NULL, revision = revision + 1 WHERE environment = ?
                """, arguments: [item.id])
            try db.execute(sql: "DELETE FROM sites_environments WHERE id = ? AND revision = ?",
                           arguments: [item.id, item.revision])
            guard db.changesCount == 1 else { throw WorkspaceError.conflict }
        }
    }

    static func url(_ address: String) -> URL? {
        guard address.utf8.count <= 4096, !address.contains(where: \.isWhitespace), !address.contains("\\"),
              let url = URL(string: address), let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
              url.host?.isEmpty == false, url.user == nil, url.password == nil,
              (1...65535).contains(url.port ?? 80) else { return nil }
        return url
    }

    func save(_ draft: SiteRecord, now: Date) async throws -> (item: SiteRecord, needsCheck: Bool) {
        try await storage.write { db in
            var item = draft
            item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            item.local = item.local.trimmingCharacters(in: .whitespacesAndNewlines)
            item.remote = item.remote.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !item.name.isEmpty, item.name.count <= 50 else { throw WorkspaceError.invalid(L10n.text("请填写 1 至 50 字的站点名称。")) }
            guard !item.local.isEmpty || !item.remote.isEmpty else { throw WorkspaceError.invalid(L10n.text("请至少填写一个访问地址。")) }
            let row = try Row.fetchOne(db, sql: "SELECT * FROM sites_entries WHERE id = ?", arguments: [item.id])
            let old = row.map(Self.record)
            guard (old?.revision ?? 0) == item.revision else { throw WorkspaceError.conflict }
            if let environment = item.environment,
               try Int.fetchOne(db, sql: "SELECT 1 FROM sites_environments WHERE id = ?", arguments: [environment]) == nil {
                throw WorkspaceError.invalid(L10n.text("部署环境已移除，请重新选择。"))
            }
            var needsCheck = old?.monitored != true
            for line in SiteLine.allCases {
                let address = item.address(line)
                guard address.isEmpty || Self.url(address) != nil else {
                    throw WorkspaceError.invalid(L10n.text("请填写有效的%@ HTTP(S) 地址，地址中不能包含账号或密码。", "\(line.title)"))
                }
                if let old, address != old.address(line) {
                    needsCheck = true
                    try db.execute(sql: "DELETE FROM sites_checks WHERE site = ? AND line = ?", arguments: [item.id, line.rawValue])
                }
            }
            let resumed: Double = old?.monitored == true ? (row?["resumed"] ?? now.timeIntervalSince1970) : now.timeIntervalSince1970
            item.revision += 1
            try db.execute(sql: """
                INSERT INTO sites_entries (id, revision, name, environment, local, remote, starred, monitored, resumed)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET revision = excluded.revision, name = excluded.name,
                    environment = excluded.environment, local = excluded.local, remote = excluded.remote,
                    starred = excluded.starred, monitored = excluded.monitored, resumed = excluded.resumed
                """, arguments: [item.id, item.revision, item.name, item.environment, item.local, item.remote,
                                 item.starred, item.monitored, resumed])
            return (item, item.monitored && needsCheck)
        }
    }

    func remove(_ item: SiteRecord) async throws {
        try await storage.write { db in
            try db.execute(sql: "DELETE FROM sites_entries WHERE id = ? AND revision = ?", arguments: [item.id, item.revision])
            guard db.changesCount == 1 else { throw WorkspaceError.conflict }
        }
    }

    func targets(_ id: UUID?) async throws -> [SiteRecord] {
        try await storage.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM sites_entries WHERE monitored = 1 AND (? IS NULL OR id = ?)",
                             arguments: [id, id]).map(Self.record)
        }
    }

    func append(_ results: [SiteLine: SiteResponse], to site: SiteRecord, at time: Date) async throws {
        try await storage.write { db in
            try Task.checkCancellation()
            guard let resumed = try Double.fetchOne(db, sql: """
                SELECT resumed FROM sites_entries WHERE id = ? AND monitored = 1 AND revision = ?
                """, arguments: [site.id, site.revision]) else { return }
            let stamp = time.timeIntervalSince1970
            try db.execute(sql: "DELETE FROM sites_checks WHERE stamp <= ?", arguments: [stamp - 86400])
            for (line, response) in results {
                let previous = try Row.fetchOne(db, sql: """
                    SELECT * FROM sites_checks WHERE site = ? AND line = ? AND stamp >= ?
                    ORDER BY stamp DESC, id DESC LIMIT 1
                    """, arguments: [site.id, line.rawValue, resumed]).map(Self.check)
                let continuous = previous.map { (0..<120).contains(time.timeIntervalSince($0.date)) } ?? false
                let same = continuous && previous?.response.health == response.health
                let since = same ? previous?.since.timeIntervalSince1970 ?? stamp : stamp
                let event = !same && (continuous || response.health != .online)
                try db.execute(sql: """
                    INSERT INTO sites_checks (site, line, stamp, code, failure, milliseconds, since, event)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [site.id, line.rawValue, stamp, response.code, response.failure?.rawValue,
                                     response.milliseconds, since, event])
            }
        }
    }
}
