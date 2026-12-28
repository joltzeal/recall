import Foundation
import Testing
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem

@Test @MainActor func dailyProgressExcludesOverdueAndSidebarCountsOnlyPending() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let tasks = try #require(workspace.feature(.tasks))
    let today = try #require(workspace.feature(.today))
    let pending = try await workspace.save(tasks.draft(text: "确认时间"))
    let completed = try await workspace.save(pending.changingStage(to: .completed))
    let active = try await workspace.save(tasks.draft(text: "整理笔记"))
    let overdue = try await workspace.save(tasks.draft(text: "回复邮件", day: "2000-01-01"))
    _ = try await workspace.save(tasks.draft(text: "待安排", day: ""))
    _ = try await workspace.save(tasks.draft(text: "下次讨论", day: "2099-01-01"))
    let projects = try #require(workspace.feature(.projects))
    _ = try await workspace.save(projects.draft(text: "行程"))

    let model = Workbench(workspace)
    model.select(today, grouped: false)
    await model.load(model.request)
    let page = PageContent(model: model, feature: today, metrics: Metrics(size: CGSize(width: 760, height: 540)))
    let agenda = DailyAgenda(tasks: page.tasks)
    #expect(agenda.pending == [active])
    #expect(agenda.completed == [completed])
    #expect(agenda.overdue == [overdue])
    #expect(agenda.total == 2)
    #expect(model.todayCount == agenda.pending.count + agenda.overdue.count)
}

@Test @MainActor func planFiltersCoverYearBoundaryAndReschedulingPreservesSnapshot() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let tasks = try #require(workspace.feature(.tasks))
    let plan = try #require(workspace.feature(.plan))
    let now = try #require(LocalDay.date("2027-12-31"))
    for key in ["", "2027-12-30", "2027-12-31", "2028-01-06", "2028-01-07"] {
        _ = try await workspace.save(tasks.draft(text: "安排行程", day: key))
    }
    var draft = tasks.draft(text: "核对行程", day: "2028-01-01")
    draft.values["startDay"] = "2027-12-31"
    draft.values["stage"] = Stage.active.rawValue
    draft.values["progress"] = "45"
    let task = try await workspace.save(draft)
    let model = Workbench(workspace)
    model.select(plan, grouped: false)
    await model.load(model.request)
    let agenda = PlanAgenda(tasks: model.rows, now: now)
    #expect(agenda.count(.all) == 6)
    #expect(agenda.count(.overdue) == 1)
    #expect(agenda.count(.week) == 3)
    #expect(agenda.count(.unscheduled) == 1)
    #expect(agenda.count(.day(agenda.tomorrow)) == 1)
    model.route.planFilter = .day(agenda.tomorrow)
    model.open(task)
    model.back()
    #expect(model.route.planFilter.draftDay == "2028-01-01")
    #expect(PlanFilter.unscheduled.draftDay == "")

    let changed = try await workspace.save(task.rescheduled(to: "2028-01-04"))
    #expect(changed.id == task.id && changed.taskProgress == 45)
    #expect(changed.taskStartDay == "2027-12-31")
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(task.rescheduled(to: "")) }
    let cleared = try await workspace.save(changed.rescheduled(to: ""))
    #expect(cleared.day.isEmpty && cleared.values["startDay"] == nil)
}

@Test @MainActor func inboxFilterAndFilingUseOriginalRecordAndRejectStaleChanges() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, providers: [])
    let inbox = try #require(workspace.feature(.inbox))
    let projects = try #require(workspace.feature(.projects))
    let project = try await workspace.save(projects.draft(text: "访谈"))
    let task = try await workspace.save(workspace.capture("整理资料", kind: .tasks))
    let note = try await workspace.save(workspace.capture("现场笔记\n下周回访", kind: .notes))
    let link = try await workspace.save(workspace.capture("https://example.org/notes", kind: .bookmarks))
    let model = Workbench(workspace)
    model.select(inbox, grouped: false)
    await model.load(model.request)
    model.route.inboxType = note.id.feature
    model.open(note)
    model.back()
    await model.load(model.request)
    let preferences = ListPreferences()
    #expect(preferences.inbox(model.rows, type: model.route.inboxType) == [note])
    #expect(note.inboxSummary(.notes).contains("下周回访"))
    #expect(link.inboxSummary(.bookmarks).contains("example.org/notes"))
    var edit = Draft(editing: note)
    edit.values["body"] = "修订后的访谈笔记"
    let changed = try await workspace.save(edit)
    await model.fileInboxRecord(note, in: project.id.key)
    #expect(model.error == WorkspaceError.conflict.localizedDescription)
    #expect(try await workspace.list(note.id.feature, query: "") == [changed])
    await model.fileInboxRecord(changed, in: project.id.key)
    await model.load(model.request)
    #expect(model.error == nil && model.inboxCount == 2)
    #expect(Set(model.rows.map(\.id)) == [task.id, link.id])
    let filed = try await workspace.search("访谈笔记", type: note.id.feature, project: .project(project.id.key))
    #expect(filed.map(\.id) == [note.id])
}
