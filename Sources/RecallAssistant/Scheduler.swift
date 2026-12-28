import Foundation
import GRDB
import RecallContracts

struct Assignment: Sendable {
    let run: BotRun
    let job: BotJob
    let profile: BotProfile
    let token: String
    let history: [BotRun]
    let fingerprint: String?
}

extension AssistantStore {
    func queueDue(_ now: Date) async throws -> Bool {
        try await storage.write { db in
            let book = try Self.book(db)
            let jobs = Dictionary(uniqueKeysWithValues: book.jobs.map { ($0.id.uuidString, $0) })
            let due = try Row.fetchAll(db, sql: "SELECT job,due FROM assistant_schedule WHERE due<=?",
                                       arguments: [now.timeIntervalSince1970])
            for row in due {
                let key: String = row["job"]
                guard let job = jobs[key], !job.paused else { continue }
                let stamp: Double = row["due"]
                var run = BotRun(job: job.id, text: job.goal, date: now)
                run.automatic = true
                run.telegramConnection = job.telegram ? book.settings.connection : nil
                run.scheduledFor = Date(timeIntervalSince1970: stamp)
                if job.reminder {
                    run.status = .done
                    run.result = job.goal
                    run.finished = now
                    run.important = true
                    run.notifyAt = now
                }
                let pending = try Bool.fetchOne(db, sql: """
                    SELECT EXISTS(SELECT 1 FROM assistant_runs WHERE job=? AND status=? AND event LIKE 'due-%')
                    """, arguments: [key, BotStatus.queued.rawValue]) ?? false
                if !pending || job.reminder || job.schedule == .once {
                    try Self.insert(run, in: db, event: "due-\(key)-\(stamp)")
                }
                try db.execute(sql: "UPDATE assistant_schedule SET due=? WHERE job=?",
                               arguments: [job.next(after: now)?.timeIntervalSince1970, key])
            }
            return !due.isEmpty
        }
    }

    func claim(now: Date) async throws -> Assignment? {
        try await storage.write { db in
            let book = try Self.book(db)
            let stamp = now.timeIntervalSince1970
            let active = BotStatus.running.rawValue
            let sql = """
                AS r WHERE (r.status=? OR (r.status=? AND r.lease<=?))
                AND NOT EXISTS (SELECT 1 FROM assistant_runs x WHERE x.job=r.job AND x.status=? AND x.lease>?)
                ORDER BY r.rowid LIMIT 1
                """
            guard var run = try Self.read(db, sql, [BotStatus.queued.rawValue, active, stamp, active, stamp]).first,
                  let job = book.jobs.first(where: { $0.id == run.job && !$0.paused }),
                  let profile = book.bots.first(where: { $0.id == job.bot }) else { return nil }
            let token = UUID().uuidString
            run.status = .running
            try Self.update(run, db)
            try db.execute(sql: "UPDATE assistant_runs SET lease=?,attempt=? WHERE id=?",
                           arguments: [stamp + 180, token, run.id.uuidString])
            let history = try Self.read(db, """
                WHERE job=? AND status IN (?,?) AND rowid < (SELECT rowid FROM assistant_runs WHERE id=?)
                ORDER BY rowid DESC LIMIT 8
                """, [job.id.uuidString, BotStatus.done.rawValue, BotStatus.question.rawValue, run.id.uuidString])
            let fingerprint = try String.fetchOne(db, sql: "SELECT fingerprint FROM assistant_schedule WHERE job=?",
                                                   arguments: [job.id.uuidString])
            return Assignment(run: run, job: job, profile: profile, token: token, history: history, fingerprint: fingerprint)
        }
    }

    func authorize(_ work: Assignment, now: Date) async throws {
        try await storage.write { db in
            let book = try Self.book(db)
            let token = try String.fetchOne(db, sql: "SELECT attempt FROM assistant_runs WHERE id=?",
                                            arguments: [work.run.id.uuidString])
            guard token == work.token, book.jobs.contains(work.job), book.bots.contains(work.profile) else {
                throw CancellationError()
            }
            try db.execute(sql: "UPDATE assistant_runs SET lease=? WHERE attempt=?",
                           arguments: [now.timeIntervalSince1970 + 180, work.token])
            if work.run.automatic {
                let today = LocalDay.key(now)
                let used = try Int.fetchOne(db, sql: "SELECT count(*) FROM assistant_runs WHERE budget_day=?", arguments: [today]) ?? 0
                guard work.job.authorized && used < book.settings.aiBudget else {
                    throw WorkspaceError.invalid(L10n.text("后台调用未授权或已达到今日预算。"))
                }
                try db.execute(sql: "UPDATE assistant_runs SET budget_day=? WHERE attempt=?", arguments: [today, token])
            }
        }
    }

    func finish(_ work: Assignment, result: BotRun, fingerprint: String?, stop: Bool, now: Date) async throws {
        try await storage.write { db in
            let key = work.job.id.uuidString
            let token = try String.fetchOne(db, sql: "SELECT attempt FROM assistant_runs WHERE id=?",
                                            arguments: [result.id.uuidString])
            guard token == work.token else { return }
            var run = result
            if result.toolCards.isEmpty, result.status == .failed || result.status == .cancelled,
               let saved = try Self.read(db, "WHERE id=?", [result.id.uuidString]).first, !saved.toolCards.isEmpty {
                run.tools = saved.tools
                run.hasToolAnswer = true
                run.telegramConnection = nil
            }
            var book = try Self.book(db)
            run.finished = now
            if let fingerprint {
                try db.execute(sql: "UPDATE assistant_schedule SET fingerprint=? WHERE job=?", arguments: [fingerprint, key])
            }
            if run.unread, let job = book.jobs.first(where: { $0.id == run.job }) {
                run.notifyAt = Self.notifyDate(run, job: job, settings: book.settings, now: now)
                if run.status == .failed, let previous = try Self.read(db, """
                    WHERE job=? AND status=? AND unread=1 AND stamp>? ORDER BY rowid DESC LIMIT 1
                    """, [key, BotStatus.failed.rawValue, now.addingTimeInterval(-86400).timeIntervalSince1970]).first,
                   previous.result == run.result { run.notifyAt = nil }
            }
            if run.status == .quiet {
                // Keep the most recent unchanged check without accumulating a row every minute.
                try db.execute(sql: "DELETE FROM assistant_runs WHERE job=? AND status=?",
                               arguments: [key, BotStatus.quiet.rawValue])
            }
            try Self.update(run, db)
            if stop, let index = book.jobs.firstIndex(of: work.job) {
                book.jobs[index].paused = true
                try Self.save(book, in: db, now: now)
            }
        }
    }

    static func notifyDate(_ run: BotRun, job: BotJob, settings: BotPreferences, now: Date) -> Date? {
        guard job.delivery != .silent else { return nil }
        if run.remote { return now }
        guard settings.initiative != .quiet else { return nil }
        if job.delivery == .important && !run.needsMe && !run.important { return nil }
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: now)
        if job.delivery == .daily || hour < settings.startHour || hour >= settings.endHour {
            return calendar.nextDate(after: now, matching: DateComponents(hour: settings.startHour, minute: 0),
                                     matchingPolicy: .nextTime)
        }
        return max(settings.mutedUntil ?? now, now).addingTimeInterval(run.needsMe ? 0 : 3)
    }

    func takeAlerts(now: Date) async throws -> [(BotRun, BotJob)] {
        try await storage.write { db in
            let book = try Self.book(db)
            let rows = try Self.read(db, "WHERE notify<=? ORDER BY rowid DESC", [now.timeIntervalSince1970])
            var alerts = [(BotRun, BotJob)]()
            var groups = [UUID: [BotRun]]()
            for var run in rows {
                run.notifyAt = nil
                if let job = book.jobs.first(where: { $0.id == run.job }), job.delivery != .silent,
                   book.settings.initiative != .quiet || run.remote || job.reminder || run.deliveryFailed {
                    if run.deliveryFailed {
                        alerts.append((run, job))
                    } else if let until = book.settings.mutedUntil, until > now && !run.remote && !job.reminder {
                        run.notifyAt = until
                    } else if run.remote || run.advisory || job.reminder || (run.needsMe && job.delivery != .daily) {
                        alerts.append((run, job))
                    } else {
                        groups[job.id, default: []].append(run)
                    }
                }
                try Self.update(run, db)
            }
            for job in book.jobs {
                guard let group = groups[job.id], var digest = group.first else { continue }
                if group.count > 1 {
                    let summaries = group.filter { $0.telegramConnection == digest.telegramConnection }
                    let lines = summaries.prefix(8).map { "• " + String($0.result.prefix(180)) }
                    digest.result = "\(summaries.count) 条新进展\n" + lines.joined(separator: "\n")
                }
                alerts.append((digest, job))
            }
            // A process exit during a send leaves an explicit retry instead of a second automatic send.
            for (run, job) in alerts where job.telegram && run.telegramMessage == nil && !run.advisory &&
                run.telegramConnection == book.settings.connection && !run.deliveryFailed {
                if var pending = try Self.read(db, "WHERE id=?", [run.id.uuidString]).first {
                    pending.deliveryFailed = true
                    try Self.update(pending, db)
                }
            }
            return alerts
        }
    }

    func nextWake() async throws -> Date? {
        try await storage.read { db in
            let time = try Double.fetchOne(db, sql: """
                SELECT min(t) FROM (
                    SELECT min(due) t FROM assistant_schedule
                    UNION ALL SELECT min(notify) FROM assistant_runs
                    UNION ALL SELECT min(lease) FROM assistant_runs
                )
                """)
            return time.map(Date.init(timeIntervalSince1970:))
        }
    }
}
