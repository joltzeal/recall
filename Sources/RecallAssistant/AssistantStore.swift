import Foundation
import GRDB
import RecallContracts
import RecallPlatform

struct AssistantStore: Sendable {
    let storage: Storage

    static func book(_ db: Database) throws -> BotBook {
        if let data = try Data.fetchOne(db, sql: "SELECT body FROM assistant_book") {
            return try JSONDecoder().decode(BotBook.self, from: data)
        }
        return BotBook()
    }

    static func validate(_ book: BotBook, now: Date, old: BotBook) throws {
        let bots = Set(book.bots.map(\.id))
        let settings = book.settings
        guard bots.count == book.bots.count, bots.contains(BotProfile.primary),
              book.jobs.contains(where: { $0.id == BotProfile.primary }),
              Set(book.jobs.map(\.id)).count == book.jobs.count,
              (1...1440).contains(settings.interval), (0...23).contains(settings.startHour),
              (1...24).contains(settings.endHour), settings.startHour < settings.endHour,
              (0...1000).contains(settings.aiBudget), (0...100).contains(settings.dailyLimit),
              settings.telegramChat.map({ $0 > 0 }) ?? true else {
            throw WorkspaceError.invalid(L10n.text("请检查助手、通知时段和预算。"))
        }
        for bot in book.bots {
            guard !bot.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  bot.name.utf8.count <= 256, bot.instructions.utf8.count + bot.memory.utf8.count <= 16000 else {
                throw WorkspaceError.invalid(L10n.text("请填写助手名称，指令与记忆合计最多 16 KB。"))
            }
        }
        for job in book.jobs {
            let previous = old.jobs.first { $0.id == job.id }
            guard bots.contains(job.bot), previous.map({ $0.bot == job.bot }) ?? true,
                  !job.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (1...525600).contains(job.minutes), job.sources.count <= 24,
                  job.name.utf8.count <= 512,
                  job.goal.utf8.count + job.instruction.utf8.count + job.stopWhen.utf8.count <= 16000,
                  job.schedule == .manual || (!job.temporary && job.id != job.bot),
                  !job.reminder || (job.schedule != .manual && job.schedule != .watch),
                  !job.authorized || job.requiresConsent else {
                throw WorkspaceError.invalid(L10n.text("检查任务名、所属助手、间隔和资料数量。"))
            }
            if job.schedule != .manual && !job.paused {
                guard !job.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw WorkspaceError.invalid(L10n.text("请填写任务目标或提醒内容。"))
                }
                if !job.reminder && !job.authorized {
                    throw WorkspaceError.invalid(L10n.text("请确认定时发送给模型的内容。"))
                }
                if job.schedule == .once && job.first <= now &&
                    (previous?.first != job.first || previous?.schedule != .once || previous?.paused == true) {
                    throw WorkspaceError.invalid(L10n.text("请选择未来的时间。"))
                }
                if job.schedule == .watch && (job.reminder || (job.sources.isEmpty && job.address.isEmpty)) {
                    throw WorkspaceError.invalid(L10n.text("变化巡检需要选择记录或指定网页。"))
                }
            }
            if job.telegram && settings.telegramChat == nil {
                throw WorkspaceError.invalid(L10n.text("请先在通知设置里连接 Telegram。"))
            }
        }
    }

    static func save(_ book: BotBook, in db: Database, now: Date, resetChannel: Bool = false) throws {
        let old = try self.book(db)
        guard old.revision == book.revision else { throw WorkspaceError.conflict }
        try validate(book, now: now, old: old)
        var updated = book
        updated.revision += 1
        let bytes = try JSONEncoder().encode(updated)
        try db.execute(sql: """
            INSERT INTO assistant_book(singleton,body) VALUES (1,?)
            ON CONFLICT(singleton) DO UPDATE SET body=excluded.body
            """, arguments: [bytes])
        if resetChannel || old.settings.telegramChat != book.settings.telegramChat {
            try db.execute(sql: "UPDATE assistant_book SET telegram_offset=0")
            try db.execute(sql: "UPDATE assistant_runs SET remote_id=NULL")
        }
        let prior = Dictionary(uniqueKeysWithValues: old.jobs.map { ($0.id, $0) })
        for job in book.jobs {
            let before = prior[job.id]
            guard before != job || old.bots.first(where: { $0.id == job.bot }) != book.bots.first(where: { $0.id == job.bot }) else { continue }
            let key = job.id.uuidString
            if before?.schedule != job.schedule || before?.first != job.first ||
                before?.minutes != job.minutes || before?.paused != job.paused {
                let due = job.next(after: now)?.timeIntervalSince1970
                try db.execute(sql: "INSERT OR REPLACE INTO assistant_schedule(job,due) VALUES (?,?)", arguments: [key, due])
            } else if before?.sources != job.sources || before?.address != job.address || before?.goal != job.goal ||
                        before?.instruction != job.instruction || before?.stopWhen != job.stopWhen ||
                        old.bots.first(where: { $0.id == job.bot }) != book.bots.first(where: { $0.id == job.bot }) {
                try db.execute(sql: "UPDATE assistant_schedule SET fingerprint=NULL WHERE job=?", arguments: [key])
            }
            // Never send pending work under a different scope or a newly edited identity.
            if job.paused || before?.telegram != job.telegram || before?.sources != job.sources || before?.address != job.address ||
                before?.authorized != job.authorized || before?.schedule != job.schedule ||
                before?.reminder != job.reminder || before?.stopWhen != job.stopWhen ||
                before?.instruction != job.instruction || before?.goal != job.goal ||
                old.bots.first(where: { $0.id == job.bot }) != book.bots.first(where: { $0.id == job.bot }) {
                try cancelActive(db, job: job.id)
            }
        }
        for job in old.jobs where !updated.jobs.contains(where: { $0.id == job.id }) {
            try cancelActive(db, job: job.id)
            let pending = try read(db, "WHERE job=? AND (unread=1 OR notify IS NOT NULL OR remote_id IS NOT NULL)",
                                   [job.id.uuidString])
            for var run in pending {
                run.read = true
                run.notifyAt = nil
                run.telegramMessage = nil
                try update(run, db)
            }
            try db.execute(sql: "DELETE FROM assistant_schedule WHERE job=?", arguments: [job.id.uuidString])
        }
    }

    static func cancelActive(_ db: Database, job: UUID) throws {
        let runs = try read(db, "WHERE job=? AND status IN (?,?)",
                            [job.uuidString, BotStatus.queued.rawValue, BotStatus.running.rawValue])
        for var run in runs {
            run.status = .cancelled
            run.finished = .now
            try update(run, db)
        }
    }

    static func read(_ db: Database, _ clause: String, _ arguments: StatementArguments = []) throws -> [BotRun] {
        try Data.fetchAll(db, sql: "SELECT body FROM assistant_runs " + clause, arguments: arguments)
            .map { try JSONDecoder().decode(BotRun.self, from: $0) }
    }

    static func insert(_ run: BotRun, in db: Database, event: String? = nil) throws {
        let body = try JSONEncoder().encode(run)
        try db.execute(sql: """
            INSERT INTO assistant_runs(id,job,status,body,unread,stamp,event,notify) VALUES (?,?,?,?,?,?,?,?)
            ON CONFLICT(event) DO NOTHING
            """, arguments: [run.id.uuidString, run.job.uuidString, run.status.rawValue, body,
                              run.unread, run.date.timeIntervalSince1970, event, run.notifyAt?.timeIntervalSince1970])
    }

    static func update(_ value: BotRun, _ db: Database) throws {
        var run = value
        run.revision += 1
        try db.execute(sql: """
            UPDATE assistant_runs SET body=?,status=?,unread=?,notify=?,remote_id=?,attempt=NULL,lease=NULL WHERE id=?
            """, arguments: [try JSONEncoder().encode(run), run.status.rawValue, run.unread,
                              run.notifyAt?.timeIntervalSince1970, run.telegramMessage, run.id.uuidString])
    }

    func snapshot() async throws -> BotSnapshot {
        try await storage.read { db in
            var result = BotSnapshot()
            result.book = try Self.book(db)
            for row in try Row.fetchAll(db, sql: "SELECT job,due FROM assistant_schedule WHERE due IS NOT NULL") {
                if let id = UUID(uuidString: row["job"]) {
                    result.next[id] = Date(timeIntervalSince1970: row["due"])
                }
            }
            result.runs = try Self.read(db, "WHERE status IN (?,?) ORDER BY rowid DESC",
                                        [BotStatus.queued.rawValue, BotStatus.running.rawValue])
            let unread = try Data.fetchCursor(db, sql: """
                SELECT body FROM assistant_runs WHERE unread=1 ORDER BY rowid DESC LIMIT 200
                """)
            while let bytes = try unread.next() {
                var run = try JSONDecoder().decode(BotRun.self, from: bytes).presented(in: result.book)
                run.materials = []
                run.tools = nil
                run.localFolder = nil
                run.result = String(run.result.prefix(360))
                result.runs.append(run)
            }
            return result
        }
    }

    func history(job: UUID, query: String, before: UUID?) async throws -> [BotRun] {
        try await storage.read { db in
            var rows = [BotRun]()
            var anchor = before?.uuidString
            while rows.count < 40 {
                var clause = "WHERE job=?"
                var args: StatementArguments = [job.uuidString]
                if let anchor {
                    clause += " AND rowid < (SELECT rowid FROM assistant_runs WHERE id=?)"
                    args += [anchor]
                }
                let batch = try Self.read(db, clause + " ORDER BY rowid DESC LIMIT 40", args)
                try Task.checkCancellation()
                rows += batch.filter { run in
                    query.isEmpty || run.text.localizedStandardContains(query) || run.result.localizedStandardContains(query)
                        || run.materials.contains { $0.title.localizedStandardContains(query) || $0.text.localizedStandardContains(query) }
                }
                if batch.count < 40 { break }
                anchor = batch.last?.id.uuidString
            }
            let book = try Self.book(db)
            return rows.prefix(40).map { $0.presented(in: book) }
        }
    }

    static func enqueue(_ input: BotRun, in db: Database) throws {
        let book = try self.book(db)
        guard let job = book.jobs.first(where: { $0.id == input.job }), !job.paused else {
            throw WorkspaceError.invalid(L10n.text("请先选择或恢复任务。"))
        }
        let text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !input.materials.isEmpty, text.utf8.count <= 48000,
              input.materials.count <= 24,
              input.materials.reduce(0, { $0 + $1.title.utf8.count + $1.text.utf8.count }) <= 1_048_576 else {
            throw WorkspaceError.invalid(L10n.text("请填写内容，单次最多 48 KB 文字和 24 份资料，资料合计最多 1 MB。"))
        }
        var run = BotRun(id: input.id, job: job.id, text: text, materials: input.materials)
        run.remote = input.remote
        run.messageOnly = input.messageOnly
        run.mode = input.executionMode
        if !input.remote { run.modelID = input.modelID }
        if run.executionMode != .chat, let folder = input.localFolder, folder.isFileURL {
            run.localFolder = input.localFolder
            run.folderIdentity = try AssistantFiles.identity(folder)
            run.shareText = input.shareText
            run.shareNames = input.shareNames
            run.telegramConnection = nil
        } else {
            run.telegramConnection = job.telegram ? book.settings.connection : nil
        }
        try insert(run, in: db, event: "send-" + input.id.uuidString)
    }

    func command(_ command: BotCommand, now: Date) async throws {
        try await storage.write { db in
            let id: UUID
            switch command {
            case .save(let book, let token):
                return try Self.save(book, in: db, now: now, resetChannel: token != nil)
            case .send(let run):
                return try Self.enqueue(run, in: db)
            case .sendTemporary(let run):
                guard !run.remote, !run.automatic, !run.advisory else { throw WorkspaceError.conflict }
                var book = try Self.book(db)
                if book.jobs.contains(where: { $0.id == run.job }) {
                    guard try Self.read(db, "WHERE id=? AND job=?", [run.id.uuidString, run.job.uuidString]).first != nil
                    else { throw WorkspaceError.conflict }
                    return
                }
                let text = run.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = text.isEmpty ? "附件对话" : String(text.prefix(24)).replacingOccurrences(of: "\n", with: " ")
                var job = BotJob(id: run.job, name: ContextManager.fit(title, bytes: 256))
                job.temporary = true
                book.jobs.append(job)
                try Self.save(book, in: db, now: now)
                return try Self.enqueue(run, in: db)
            case .runNow(let key):
                let book = try Self.book(db)
                guard let job = book.jobs.first(where: { $0.id == key && !$0.paused }),
                      job.authorized, job.requiresConsent else { throw WorkspaceError.unavailable }
                var run = BotRun(job: key, text: job.goal)
                run.automatic = true
                run.telegramConnection = job.telegram ? book.settings.connection : nil
                try Self.insert(run, in: db)
                return
            case .cancel(let key), .read(let key), .retry(let key), .redeliver(let key), .snooze(let key, _): id = key
            case .inspect, .wake: return
            case .resolveTool: throw WorkspaceError.unavailable
            }
            guard var run = try Self.read(db, "WHERE id=?", [id.uuidString]).first else { throw WorkspaceError.unavailable }
            switch command {
            case .cancel where run.active:
                run.status = .cancelled
                run.finished = now
            case .read where !run.active:
                run.read = true
                run.notifyAt = nil
            case .snooze(_, let when) where !run.active:
                run.notifyAt = when
                run.read = false
                run.scheduledFor = nil
            case .redeliver where run.deliveryFailed:
                let book = try Self.book(db)
                guard run.telegramConnection == book.settings.connection,
                      book.jobs.contains(where: { $0.id == run.job && $0.telegram && $0.delivery != .silent }) else {
                    throw WorkspaceError.invalid(L10n.text("请检查这项工作的 Telegram 授权和通知设置。"))
                }
                run.notifyAt = now
            case .retry where run.status == .cancelled || run.status == .failed || run.interruption != nil:
                guard run.retried != true else { return }
                let book = try Self.book(db)
                guard let job = book.jobs.first(where: { $0.id == run.job && !$0.paused }) else {
                    throw WorkspaceError.invalid(L10n.text("请先恢复任务。"))
                }
                if run.automatic && !(job.requiresConsent && job.authorized) {
                    throw WorkspaceError.invalid(L10n.text("请重新设置定时任务。"))
                }
                var retry = BotRun(job: run.job, text: run.automatic ? job.goal : run.text,
                                   materials: run.automatic ? [] : run.materials)
                retry.telegramConnection = job.telegram ? book.settings.connection : nil
                run.retried = true
                retry.automatic = run.automatic
                retry.remote = run.remote
                retry.messageOnly = run.messageOnly
                retry.modelID = run.modelID
                retry.localFolder = run.localFolder
                retry.folderIdentity = run.folderIdentity
                retry.mode = run.mode == .create ? .assist : run.mode
                retry.shareNames = run.shareNames
                retry.shareText = run.shareText
                if run.interruption != nil {
                    let plan = run.latestPlan.map { $0.state.rawValue + " " + $0.text }.joined(separator: "\n")
                    let receipts = run.toolCards.reversed().map {
                        $0.action.title + " " + ContextManager.fit($0.output(for: run), bytes: 900)
                    }.joined(separator: "\n")
                    retry.continuationContext = """
                    继续上次未完成的工作。先核对剩余步骤，避免重复已完成的操作。文件编号按本次范围重新获取。
                    上次计划
                    \(ContextManager.fit(plan, bytes: 4000))
                    上次进展
                    \(ContextManager.fit(run.result, bytes: 2400))
                    最近回执
                    \(ContextManager.fit(receipts, bytes: 9000))

                    """
                    retry.telegramConnection = nil
                }
                if retry.localFolder != nil { retry.telegramConnection = nil }
                try Self.insert(retry, in: db, event: "retry-" + id.uuidString)
                run.read = true
                run.notifyAt = nil
            default: return
            }
            try Self.update(run, db)
        }
    }
}
