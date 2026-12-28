import Foundation
import Testing
import RecallContracts
import RecallPlatform
@testable import RecallAssistant

private actor Model: TextGeneration {
    var prompts = [String]()
    var answers: [String]

    init(_ answers: [String]) { self.answers = answers }

    func generate(_ text: String) async throws -> String {
        prompts.append(text)
        guard !answers.isEmpty else { throw WorkspaceError.unavailable }
        return answers.removeFirst()
    }
}

private actor WebPage: ContentProvider {
    nonisolated let name = "Test"
    nonisolated func supports(_ url: URL) -> Bool { url.host == "example.org" }
    var reads = 0

    func read(_ url: URL) async throws -> SourceMaterial {
        reads += 1
        return SourceMaterial(title: "版本", text: reads < 3 ? "旧版" : "新版")
    }
}

private func completed(_ service: AssistantService, job: UUID = BotProfile.primary, count: Int) async throws -> [BotRun] {
    let deadline = ContinuousClock.now + .seconds(5)
    repeat {
        let runs = try await service.history(job: job, query: "", before: nil)
        if runs.count == count && !runs.contains(where: \.active) { return runs }
        try await Task.sleep(for: .milliseconds(15))
    } while ContinuousClock.now < deadline
    throw WorkspaceError.unavailable
}

@Test func persistentTimerRunsWithNoWindow() async throws {
    let model = Model([])
    let service = try AssistantService(storage: Storage(file: nil, migrations: []), workspace: Workspace([], ai: model))
    _ = try await service.connect()
    var book = BotBook()
    var job = BotJob(name: "定时确认")
    job.goal = "提交"
    job.first = Date().addingTimeInterval(0.6)
    job.schedule = .once
    job.reminder = true
    book.jobs.append(job)
    try await service.perform(.save(book, token: nil))
    let rows = try await completed(service, job: job.id, count: 1)
    #expect(rows.first?.result == job.goal)
    #expect(try await service.snapshot().next[job.id] == nil)
    #expect(await model.prompts.isEmpty)
    await service.shutdown()
}

@Test func pauseCancelsPendingAndRejectsMoreInput() async throws {
    let store = try AssistantStore(storage: Storage(file: nil, migrations: []))
    let run = BotRun(job: BotProfile.primary, text: "补充材料")
    try await store.command(.send(run), now: .now)
    var book = BotBook()
    book.jobs[0].paused = true
    try await store.command(.save(book, token: nil), now: .now)
    await #expect(throws: WorkspaceError.self) { try await store.command(.send(run), now: .now) }
    #expect(try await store.claim(now: .now) == nil)
    #expect(try await store.history(job: run.job, query: "", before: nil).first?.status == .cancelled)
}

@Test func appendInOrderAndIsolateMemory() async throws {
    let ai = Model(["第一轮摘要", "[需要你] 请补充", "独立回复"])
    let service = try AssistantService(storage: Storage(file: nil, migrations: []), workspace: Workspace([], ai: ai))
    _ = try await service.connect()
    let first = BotRun(job: BotProfile.primary, text: "归纳", materials: [BotMaterial(title: "附件", text: "项目蓝图")])
    try await service.perform(.send(first))
    try await service.perform(.send(BotRun(job: first.job, text: "承接上次")))
    let runs = try await completed(service, count: 2)
    #expect(runs.map(\.status) == [.question, .done])
    #expect(runs.last?.id == first.id)
    var book = try await service.snapshot().book
    var other = BotProfile(name: "另一个")
    other.memory = "助手特定偏好"
    book.bots.append(other)
    book.jobs.append(BotJob(id: other.id, bot: other.id, name: other.name))
    try await service.perform(.save(book, token: nil))
    try await service.perform(.send(BotRun(job: other.id, text: "你好")))
    _ = try await completed(service, job: other.id, count: 1)
    let prompts = await ai.prompts
    try #require(prompts.count == 3)
    #expect(prompts[0].contains("项目蓝图"))
    #expect(prompts[1].contains("第一轮摘要"))
    #expect(prompts[1].contains("项目蓝图"))
    #expect(!prompts[2].contains("第一轮摘要"))
    #expect(!prompts[2].contains("项目蓝图"))
    #expect(prompts[2].contains(other.memory))
    await service.shutdown()
}

@Test func watchSkipsUnchangedContentAndStops() async throws {
    let ai = Model(["继续", "[已达成] 发布新版"])
    let page = WebPage()
    let service = try AssistantService(storage: Storage(file: nil, migrations: []),
                                       workspace: Workspace([], ai: ai, providers: [page]))
    var book = BotBook()
    var job = BotJob(name: "版本跟踪")
    job.schedule = .watch
    job.goal = "检查发布"
    job.stopWhen = "发布新版"
    job.address = "https://example.org/version"
    book.jobs.append(job)
    let unauthorized = book
    await #expect(throws: WorkspaceError.self) { try await service.perform(.save(unauthorized, token: nil)) }
    book.jobs[1].authorized = true
    book.settings.aiBudget = 2
    try await service.perform(.save(book, token: nil))
    _ = try await service.connect()
    for count in 1...3 {
        try await service.perform(.runNow(job.id))
        let rows = try await completed(service, job: job.id, count: count)
        #expect(rows.first?.status == (count == 2 ? .quiet : .done))
    }
    #expect(await ai.prompts.count == 2)
    #expect(try await service.snapshot().book.jobs[1].paused)
    #expect(try await service.snapshot().next[job.id] == nil)
    await service.shutdown()
}

@Test func calendarPlans() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12)))
    func plan(_ text: String) -> BotJob? {
        BotJob.suggested(text, bot: BotProfile.primary, now: now, calendar: calendar)
    }
    let weekly = try #require(plan("每周五下午6点半，汇总变化"))
    #expect(weekly.next(after: now, calendar: calendar) == now.addingTimeInterval(6.5 * 3600))
    #expect(weekly.goal == "汇总变化")
    let weekdays = try #require(plan("工作日09:00 整理"))
    #expect(weekdays.next(after: now, calendar: calendar) == now.addingTimeInterval(69 * 3600))
    let once = try #require(plan("30分钟后提醒我喝水"))
    #expect(once.reminder && once.goal == "喝水")
    #expect(once.first == now.addingTimeInterval(1800))
    #expect(once.next(after: once.first) == nil)
    #expect(plan("每隔3小时查询")?.next(after: now.addingTimeInterval(4 * 3600)) == now.addingTimeInterval(6 * 3600))
    #expect(plan("每天25点提交") == nil)
    #expect(plan("普通对话") == nil)
}

@Test func coalescesMissedRemindersAndSnoozes() async throws {
    let store = try AssistantStore(storage: Storage(file: nil, migrations: []))
    let now = Date()
    var book = BotBook()
    var job = BotJob(name: "喝水")
    job.first = now.addingTimeInterval(60)
    job.schedule = .interval
    job.minutes = 1
    job.goal = "喝水"
    job.reminder = true
    book.jobs.append(job)
    try await store.command(.save(book, token: nil), now: now)
    let wake = now.addingTimeInterval(603)
    #expect(try await store.queueDue(wake))
    #expect(try await !store.queueDue(wake))
    #expect(try await store.claim(now: wake) == nil)
    let alerts = try await store.takeAlerts(now: wake)
    try #require(alerts.count == 1)
    let id = alerts[0].0.id
    #expect(try await store.takeAlerts(now: wake).isEmpty)
    let next = try #require(try await store.snapshot().next[job.id])
    #expect(abs(next.timeIntervalSince(now) - 660) < 0.001)
    try await store.command(.snooze(id, wake.addingTimeInterval(900)), now: wake)
    #expect(try await store.takeAlerts(now: wake.addingTimeInterval(899)).isEmpty)
    #expect(try await store.takeAlerts(now: wake.addingTimeInterval(900)).count == 1)
}

@Test func concurrentClaimsLeasesRollbackAndRetry() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "test.sqlite")
    let a = try AssistantStore(storage: Storage(file: file, migrations: []))
    let b = try AssistantStore(storage: Storage(file: file, migrations: []))
    let now = Date()
    let run = BotRun(job: BotProfile.primary, text: "待处理")
    try await a.command(.send(run), now: now)
    async let one = a.claim(now: now)
    async let two = b.claim(now: now)
    let claims = try await [one, two].compactMap { $0 }
    try #require(claims.count == 1)
    let late = now.addingTimeInterval(181)
    let new = try #require(try await b.claim(now: late))
    var stale = claims[0].run
    stale.result = "过期"
    stale.status = .done
    try await a.finish(claims[0], result: stale, fingerprint: nil, stop: false, now: late)
    #expect(try await b.snapshot().runs.first?.status == .running)
    try await a.command(.cancel(run.id), now: late)
    try await b.finish(new, result: stale, fingerprint: nil, stop: false, now: late)
    #expect(try await a.history(job: run.job, query: "", before: nil).first?.status == .cancelled)
    try await a.command(.retry(run.id), now: late)
    try await b.command(.retry(run.id), now: late)
    #expect(try await b.snapshot().runs.map(\.text) == [run.text])
    await #expect(throws: WorkspaceError.self) {
        try await a.storage.write { db in
            try AssistantStore.cancelActive(db, job: run.job)
            throw WorkspaceError.conflict
        }
    }
    #expect(try await a.snapshot().runs.first?.active == true)
}

@Test func failureRetainsMaterialsAndBudget() async throws {
    let ai = Model(["", "重试成功"])
    let service = try AssistantService(storage: Storage(file: nil, migrations: []), workspace: Workspace([], ai: ai))
    _ = try await service.connect()
    let run = BotRun(job: BotProfile.primary, text: "提取", materials: [BotMaterial(title: "清单", text: "旧内容")])
    try await service.perform(.send(run))
    #expect(try await completed(service, count: 1).first?.status == .failed)
    try await service.perform(.retry(run.id))
    let rows = try await completed(service, count: 2)
    #expect(rows.first?.materials == run.materials)
    #expect(rows.first?.result == "重试成功")
    var book = BotBook()
    var job = BotJob(name: "日程")
    job.goal = "整理"
    job.authorized = true
    job.schedule = .daily
    book.jobs.append(job)
    book.settings.aiBudget = 0
    try await service.perform(.save(book, token: nil))
    try await service.perform(.runNow(job.id))
    let failed = try await completed(service, job: job.id, count: 1)
    #expect(failed.first?.result.contains((AppLanguage.current == .english ? "budget" : "预算")) == true)
    #expect(await ai.prompts.count == 2)
    await service.shutdown()
}

private actor StreamingAssistant: TextGeneration {
    private(set) var prompt = ""
    private(set) var late: (@Sendable (String) async -> Void)?

    func generate(_ text: String) async throws -> String { throw WorkspaceError.unavailable }

    func generate(_ text: String, onChunk: @escaping @Sendable (String) async -> Void) async throws -> String {
        prompt = text
        late = onChunk
        await onChunk("摘要")
        try await Task.sleep(for: .milliseconds(60))
        await onChunk("内容\n[需")
        try await Task.sleep(for: .milliseconds(60))
        await onChunk("要你] 请确认")
        return "摘要内容\n[需要你] 请确认"
    }
}

@Test func assistantStreamAndInlineStatus() async throws {
    let model = StreamingAssistant()
    let service = try AssistantService(storage: Storage(file: nil, migrations: []), workspace: Workspace([], ai: model))
    let events = try await service.connect()
    let run = BotRun(job: BotProfile.primary, text: "汇总")
    try await service.perform(.send(run))
    let saved = try #require(try await completed(service, count: 1).first)
    #expect(saved.result == "摘要内容\n请确认")
    #expect(saved.status == .question && saved.important)
    #expect(saved.steps == [.context, .generation])
    #expect(await model.prompt.contains("macOS"))
    await model.late?("过期回复")
    await service.shutdown()
    var frames = [String]()
    for await event in events {
        if case .progress(let id, _, let text) = event, !text.isEmpty {
            #expect(id == run.id)
            frames.append(text)
        }
    }
    #expect(frames == ["摘要", "摘要内容", saved.result])
}

@Test func assistantCancelledStreamDoesNotPublishLateText() async throws {
    let model = StreamingAssistant()
    let service = try AssistantService(storage: Storage(file: nil, migrations: []), workspace: Workspace([], ai: model))
    let events = try await service.connect()
    let run = BotRun(job: BotProfile.primary, text: "整理")
    try await service.perform(.send(run))
    let deadline = ContinuousClock.now + .seconds(4)
    while await model.late == nil && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
    }
    try #require(await model.late != nil)
    try await service.perform(.cancel(run.id))
    await model.late?("取消后的文字")
    let saved = try #require(try await completed(service, count: 1).first)
    #expect(saved.status == .cancelled && saved.result.isEmpty)
    await service.shutdown()
    for await event in events {
        if case .progress(_, _, let text) = event { #expect(!text.contains("取消后的文字")) }
    }
}

@Test func freeTextAlwaysReachesTheSelectedModel() async throws {
    let inputs = ["清理系统盘垃圾", "待办：检查进度", "查资料：工作台", "30分钟后提醒我喝水"]
    let model = Model(inputs)
    let service = try AssistantService(storage: Storage(file: nil, migrations: []), workspace: Workspace([], ai: model))
    _ = try await service.connect()
    for input in inputs {
        try await service.perform(.send(BotRun(job: BotProfile.primary, text: input)))
    }
    let rows = try await completed(service, count: inputs.count)
    #expect(rows.allSatisfy { $0.status == .done && $0.result == $0.text && $0.toolCards.isEmpty })
    #expect(await model.prompts.count == inputs.count)
    await service.shutdown()
}

@Test func legacyStatusAndMarkdownAreDistinguished() {
    var legacy = BotRun(job: BotProfile.primary, text: "整理")
    legacy.status = .done
    legacy.result = "旧回复\n[需要你] 告诉我版本"
    let row = legacy.presented(in: BotBook())
    #expect(row.status == .question)
    #expect(row.result == "旧回复\n告诉我版本")
    let sample = "```swift\n[需要你]\n```\n> [重要]\n[需要你](https://example.org)"
    let reply = AssistantReply(sample)
    #expect(reply.text == sample && !reply.question && !reply.important)
    #expect(!AssistantReply("示例\n[已达成] 仍需跟进").achieved)
    #expect(AssistantReply("[重要] 进展").text == "进展")
}
