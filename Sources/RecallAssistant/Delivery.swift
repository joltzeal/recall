import Foundation
import GRDB
import RecallContracts

extension AssistantService {
    func poll(_ channel: any BotChannel, chat: Int64) async throws {
        let connection = preferences.connection
        let offset = try await store.storage.read { db in
            try Int64.fetchOne(db, sql: "SELECT telegram_offset FROM assistant_book") ?? 0
        }
        let updates = try await channel.receive(connection: connection, chat: chat, offset: offset)
        try Task.checkCancellation()
        guard !updates.isEmpty else { return }
        try await store.storage.write { db in
            let book = try AssistantStore.book(db)
            guard book.settings.connection == connection, book.settings.telegramChat == chat else { return }
            var next = try Int64.fetchOne(db, sql: "SELECT telegram_offset FROM assistant_book") ?? 0
            for update in updates.sorted(by: { $0.number < $1.number }) where update.number >= next {
                next = update.number + 1
                guard let text = update.text?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty, text != "/start" else { continue }
                let jobID: UUID?
                if let reply = update.replyTo {
                    let rows = try AssistantStore.read(db, "WHERE remote_id=?", [reply])
                    jobID = rows.first { $0.telegramConnection == connection }?.job
                } else {
                    jobID = BotProfile.primary
                }
                guard let job = book.jobs.first(where: { $0.id == jobID && $0.telegram && !$0.paused }) else { continue }
                var run = BotRun(job: job.id, text: text)
                run.remote = true
                try AssistantStore.enqueue(run, in: db)
            }
            try db.execute(sql: "UPDATE assistant_book SET telegram_offset=?", arguments: [next])
        }
        events?.yield(.changed)
        kick()
    }

    func deliver(_ run: BotRun, job: BotJob) async {
        guard let book = try? await store.storage.read({ try AssistantStore.book($0) }),
              let currentJob = book.jobs.first(where: { $0.id == job.id }),
              currentJob.delivery != .silent else { return }
        if book.settings.desktop && !run.deliveryFailed { events?.yield(.alert(run, currentJob)) }
        guard currentJob.telegram, run.telegramMessage == nil,
              let chat = book.settings.telegramChat, let channel, !run.advisory,
              let connection = run.telegramConnection, connection == book.settings.connection,
              !Task.isCancelled else { return }
        let message: Int64?
        do {
            let text = currentJob.name + "\n" + run.result
            message = try await channel.deliver(connection: connection, chat: chat, text: text)
        } catch { message = nil }
        do {
            try await store.storage.write { db in
                let book = try AssistantStore.book(db)
                guard book.settings.connection == connection, book.settings.telegramChat == chat,
                      var current = try AssistantStore.read(db, "WHERE id=?", [run.id.uuidString]).first else { return }
                current.telegramMessage = message
                current.deliveryFailed = message == nil
                current.notifyAt = nil
                if message == nil { current.read = false }
                try AssistantStore.update(current, db)
            }
            events?.yield(.changed)
        } catch { problem("Telegram 投递状态保存失败。") }
    }
}
