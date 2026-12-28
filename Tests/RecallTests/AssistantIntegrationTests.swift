import AppKit
import SwiftUI
import Testing
import RecallContracts
import RecallComposition
@testable import RecallDesignSystem
@testable import RecallShell

private actor LocalAssistantModel: TextGeneration {
    var prompts = [String]()
    func generate(_ text: String) -> String {
        prompts.append(text)
        return "整理后的成果"
    }
}

@Test @MainActor func assistantDeletesCustomProfileAndCancelsRelatedWork() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "assistant.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file, embedding: nil)
    let service = try #require(workspace.assistant)
    let desk = AssistantDesk(workspace: workspace, service: service)
    let profile = BotProfile(name: "观察员")
    var book = BotBook()
    let primary = try #require(book.bots.first)
    book.bots.append(profile)
    book.jobs.append(BotJob(id: profile.id, bot: profile.id, name: "观察员对话"))
    var job = BotJob(bot: profile.id, name: "日报")
    job.schedule = .daily
    job.reminder = true
    job.goal = "填写日报"
    book.jobs.append(job)
    try await desk.save(book)
    desk.select(profile.id)
    desk.quickJob = job.id
    try await service.perform(.send(BotRun(job: profile.id, text: "整理资料")))
    await #expect(throws: WorkspaceError.conflict) { try await desk.deleteProfile(profile, from: book) }
    await #expect(throws: WorkspaceError.conflict) { try await desk.deleteProfile(primary, from: desk.snapshot.book) }
    #expect(try await service.snapshot().next[job.id] != nil)
    try await desk.deleteProfile(profile, from: desk.snapshot.book)
    #expect(desk.selected == BotProfile.primary && desk.quickJob == nil)
    let reopened = try Composition.assemble(Composition.builtins, file: file, embedding: nil)
    let saved = try #require(reopened.assistant)
    let state = try await saved.snapshot()
    #expect(state.book.bots == [primary] && state.book.jobs.map(\.id) == [primary.id])
    #expect(state.next[job.id] == nil && state.runs.isEmpty)
    #expect(try await saved.history(job: profile.id, query: "", before: nil).first?.status == .cancelled)
}

@Test @MainActor func assistantAdoptionThroughWorkspace() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let service = try #require(workspace.assistant)
    let desk = AssistantDesk(workspace: workspace, service: service)
    let notes = try #require(workspace.feature(.notes))
    let tasks = try #require(workspace.feature(.tasks))
    let projects = try #require(workspace.feature(.projects))
    func adopt(_ text: String, _ destination: AssistantDesk.Destination, target: WorkspaceRecord? = nil) async throws {
        try await desk.adopt(text, title: "工作成果", to: destination, target: target,
                             botID: BotProfile.primary, book: desk.snapshot.book)
    }
    try await adopt("笔记初版", .note)
    let first = try #require(try await notes.reader.list(query: "初版").first)
    try await adopt("增量", .appendNote, target: first)
    do {
        try await adopt("过期内容", .appendNote, target: first)
        Issue.record("旧版本未被拦截")
    } catch WorkspaceError.conflict {}
    let latest = try #require(try await notes.reader.list(query: "增量").first)
    #expect(latest.values["body"] == "笔记初版\n\n增量")
    try await adopt("确认方案", .task)
    #expect(try await tasks.reader.list(query: "确认").count == 1)
    let project = try await workspace.save(projects.draft(text: "工作台"))
    try await adopt("阶段进度", .project, target: project)
    #expect(try await projects.reader.list(query: "").first?.values["document"]?.contains("阶段进度") == true)
    try await adopt("偏好中文", .memory)
    #expect(try await service.snapshot().book.bots.first?.memory.contains("偏好中文") == true)
}

@Test func assistantLocalInspectionAndSourceValidation() async throws {
    let model = LocalAssistantModel()
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: model, embedding: nil)
    let service = try #require(workspace.assistant)
    let notes = try #require(workspace.feature(.notes))
    let tasks = try #require(workspace.feature(.tasks))
    _ = try await workspace.save(tasks.draft(text: "联络客户", day: "2001-02-03"))
    let first = try await workspace.save(notes.draft(text: "晨间计划 工作台 AlphaRecall 资料汇总"))
    _ = try await workspace.save(notes.draft(text: "晨间计划 工作台 AlphaRecall 跟进记录"))
    let material = try #require(try await workspace.assistantSource(first.id))
    var book = BotBook()
    book.settings.initiative = .proactive
    book.settings.inspectTasks = true
    book.settings.discover = true
    book.settings.dailyLimit = 2
    try await service.perform(.save(book, token: nil))
    _ = try await service.connect()
    let deadline = ContinuousClock.now + .seconds(4)
    while try await service.snapshot().runs.count < 2 && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    let alerts = try await service.history(job: BotProfile.primary, query: "", before: nil)
    #expect(alerts.count == 2)
    #expect(alerts.contains { $0.advisory && $0.result.contains("联络客户") })
    #expect(alerts.contains { $0.advisory && $0.materials.count == 2 })
    #expect(await model.prompts.isEmpty)
    let share = BotMaterial(title: material.title, text: material.text, record: material.id)
    var changed = Draft(editing: first)
    changed.values["body"] = "已经更新"
    _ = try await workspace.save(changed)
    try await service.perform(.inspect)
    try await service.perform(.send(BotRun(job: BotProfile.primary, text: "整理旧资料", materials: [share])))
    try await service.perform(.send(BotRun(job: BotProfile.primary, text: "独立请求")))
    let finish = ContinuousClock.now + .seconds(4)
    while try await service.snapshot().runs.contains(where: \.active) && ContinuousClock.now < finish {
        try await Task.sleep(for: .milliseconds(20))
    }
    let rows = try await service.history(job: BotProfile.primary, query: "", before: nil)
    #expect(rows.filter(\.advisory).count == 2)
    #expect(rows.first(where: { $0.text == "整理旧资料" })?.status == .failed)
    let prompts = await model.prompts
    #expect(prompts.count == 1)
    #expect(!prompts.contains { $0.contains("联络客户") || $0.contains("AlphaRecall") })
    await service.shutdown()
}

@Test @MainActor func assistantNativeViewsAndIndependentInputs() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let service = try #require(workspace.assistant)
    let desk = AssistantDesk(workspace: workspace, service: service)
    var book = BotBook()
    let job = BotJob(name: "持续工作")
    book.jobs.append(job)
    try await desk.save(book)
    desk.visible = true
    desk.input.text = "留在原处"
    desk.select(job.id)
    desk.input.text = "另一条输入"
    desk.inputFor(job.id, quick: true).text = "每周五下午6点半提醒我提交报告"
    desk.select(BotProfile.primary)
    #expect(desk.input.text == "留在原处")
    #expect(desk.inputFor(job.id, quick: false).text == "另一条输入")
    let panel = CapturePanel(desk: desk, dismiss: {})
    #expect(abs(panel.frame.width - 620) <= 1)
    #expect((100...400).contains(panel.frame.height))
    let size = CGSize(width: 760, height: 540)
    let metrics = Metrics(size: size)
    let root = HStack(spacing: 0) {
        AssistantMenu(desk: desk, metrics: metrics).frame(width: metrics.menu)
        AssistantView(desk: desk, metrics: metrics, open: { _ in }, refresh: {})
    }.frame(width: size.width - metrics.rail, height: size.height).recallAppearance()
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    for page in [AssistantDesk.Page.chat, .inbox, .materials, .results, .running] {
        desk.page = page
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.width <= size.width)
        #expect(host.fittingSize.height <= size.height)
    }
    let sheet = AssistantSheet(desk: desk, panel: .job(job), refresh: {})
    #expect(NSHostingView(rootView: sheet).fittingSize == CGSize(width: 510, height: 464))
}

@Test @MainActor func assistantPlanConsentAndPresentation() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil)
    let service = try #require(workspace.assistant)
    let desk = AssistantDesk(workspace: workspace, service: service)
    let book = desk.snapshot.book
    var draft = try #require(BotJob.suggested("每天9点整理待办", bot: BotProfile.primary))
    desk.input.proposed = draft
    let panel = CapturePanel(desk: desk, dismiss: {})
    #expect(panel.frame.width == 620)
    await #expect(throws: WorkspaceError.self) { try await desk.saveJob(draft, in: book) }
    #expect(desk.jobs.count == 1)
    draft.authorized = true
    try await desk.saveJob(draft, in: book)
    #expect(desk.selected == draft.id && desk.snapshot.next[draft.id] != nil)
    await #expect(throws: WorkspaceError.self) { try await desk.saveJob(draft, in: book) }
    var item = BotMaterial(title: "说明", text: "内容")
    item.kind = "pdf"
    #expect(item.symbol == "doc.richtext")
    var first = BotRun(job: draft.id, text: "旧版", materials: [item])
    first.result = "旧内容"
    first.status = .done
    var next = BotRun(job: draft.id, text: "新版")
    next.result = "新版内容"
    next.status = .done
    var review = BotRun(job: draft.id, text: "清理系统盘垃圾")
    review.status = .question
    review.steps = [.storage]
    desk.history = [review, next, first]
    desk.page = .results
    #expect(desk.displayed.map(\.id) == [next.id, first.id])
    desk.page = .materials
    #expect(desk.displayed == [first])
    desk.page = .chat
    #expect(desk.displayed == [first, next, review])
    desk.receive(next.id, steps: [.generation], text: "迟到的片段")
    #expect(desk.progress.isEmpty)
}

#if DEBUG
@Test @MainActor func assistantComponentPreviewSizes() {
    _ = NSApplication.shared
    for width: CGFloat in [360, 520, 760] {
        let host = NSHostingView(rootView: AssistantSamples().frame(width: width).recallAppearance())
        host.layoutSubtreeIfNeeded()
        #expect(abs(host.fittingSize.width - width) < 1)
        #expect((360...720).contains(host.fittingSize.height))
    }
}
#endif
