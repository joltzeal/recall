import Foundation
import Testing
import RecallContracts
import RecallPlatform
@testable import RecallAssistant

private actor Channel: BotChannel {
    var offsets = [Int64]()
    var sent = [String]()
    var replies = [BotUpdate]()
    var failOnce = true
    func configure(token: String, connection: UUID) {}
    func disconnect(_ connection: UUID) {}

    func receive(connection: UUID, chat: Int64, offset: Int64) async throws -> [BotUpdate] {
        offsets.append(offset)
        try await Task.sleep(for: .milliseconds(15))
        return replies
    }

    func deliver(connection: UUID, chat: Int64, text: String) throws -> Int64 {
        if failOnce {
            failOnce = false
            throw WorkspaceError.unavailable
        }
        sent.append(text)
        replies = [BotUpdate(number: 7, text: "接着做", replyTo: 88),
                   BotUpdate(number: 8, text: "无对应任务", replyTo: 99),
                   BotUpdate(number: 9, text: "默认对话未授权")]
        return 88
    }
}

@Test func telegramOnlyAcceptsDesignatedSenderAndPrivateChat() throws {
    let data = Data("""
        {"result":[
          {"update_id":1,"message":{"chat":{"id":42,"type":"private"},"from":{"id":42},"text":"继续","reply_to_message":{"message_id":123}}},
          {"update_id":2,"message":{"chat":{"id":42,"type":"group"},"from":{"id":42},"text":"群聊"}},
          {"update_id":3,"message":{"chat":{"id":42,"type":"private"},"from":{"id":88},"text":"其他人"}},
          {"update_id":4,"message":{"chat":{"id":44,"type":"private"},"from":{"id":42},"text":"其他会话"}},
          {"update_id":5}
        ]}
        """.utf8)
    let rows = try TelegramChannel.decode(data, chat: 42)
    #expect(rows.compactMap(\.text) == ["继续"])
    #expect(rows.first?.replyTo == 123)
    #expect(rows.last?.number == 5)
}

@Test func deliveryRetryAndReplyRouting() async throws {
    let channel = Channel()
    let storage = try Storage(file: nil, migrations: [])
    let service = try AssistantService(storage: storage, workspace: Workspace([]), channel: channel)
    var book = BotBook()
    book.settings.telegramChat = 42
    var job = BotJob(name: "跟进")
    job.telegram = true
    book.jobs.append(job)
    try await service.perform(.save(book, token: "mock"))
    let store = AssistantStore(storage: storage)
    let now = Date()
    try await service.perform(.send(BotRun(job: job.id, text: "请求")))
    let work = try #require(try await store.claim(now: now))
    var result = work.run
    result.status = .done
    result.result = "已完成"
    try await store.finish(work, result: result, fingerprint: nil, stop: false, now: now)
    await service.deliver(result, job: job)
    #expect(try await service.snapshot().runs.first?.deliveryFailed == true)
    try await service.perform(.redeliver(result.id))
    let alert = try #require(try await store.takeAlerts(now: Date().addingTimeInterval(1)).first)
    await service.deliver(alert.0, job: alert.1)
    #expect(try await service.snapshot().runs.first?.telegramMessage == 88)
    _ = try await service.connect()
    let deadline = ContinuousClock.now + .seconds(3)
    while await channel.offsets.count < 2 && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    await service.shutdown()
    #expect(await channel.offsets.prefix(2) == [0, 10])
    let rows = try await service.history(job: job.id, query: "", before: nil)
    #expect(rows.map(\.text) == ["接着做", "请求"])
    #expect(try await service.history(job: BotProfile.primary, query: "", before: nil).isEmpty)
    let prior = await channel.sent.count
    var updated = try await service.snapshot().book
    updated.settings.telegramChat = 55
    try await service.perform(.save(updated, token: "another"))
    await service.deliver(result, job: job)
    #expect(await channel.sent.count == prior)
    #expect(try await service.snapshot().book.jobs.last?.telegram == false)
}

@Test func quietHoursDailyDigestAndMute() async throws {
    let store = try AssistantStore(storage: Storage(file: nil, migrations: []))
    let now = Date()
    var book = BotBook()
    var job = book.jobs[0]
    job.delivery = .daily
    book.jobs[0] = job
    try await store.command(.save(book, token: nil), now: now)
    for text in ["甲", "乙"] {
        try await store.command(.send(BotRun(job: job.id, text: text)), now: now)
        let work = try #require(try await store.claim(now: now))
        var done = work.run
        done.status = .done
        done.result = text
        try await store.finish(work, result: done, fingerprint: nil, stop: false, now: now)
    }
    #expect(try await store.takeAlerts(now: now).isEmpty)
    let next = try #require(try await store.nextWake())
    book = try await store.snapshot().book
    let later = next.addingTimeInterval(900)
    book.settings.mutedUntil = later
    try await store.command(.save(book, token: nil), now: now)
    #expect(try await store.takeAlerts(now: next).isEmpty)
    let alerts = try await store.takeAlerts(now: later)
    try #require(alerts.count == 1)
    #expect(alerts[0].0.result.contains("甲"))
    #expect(alerts[0].0.result.contains("乙"))
    #expect(try await store.takeAlerts(now: later).isEmpty)
    let original = try await store.history(job: job.id, query: "", before: nil)
    #expect(original.map(\.result) == ["乙", "甲"])
    book.settings.initiative = .quiet
    #expect(AssistantStore.notifyDate(original[0], job: job, settings: book.settings, now: now) == nil)
}
