import Foundation
import SwiftUI
import GRDB
import Testing
import RecallContracts
import RecallComposition
import RecallPlatform
@testable import RecallDesignSystem

private func boardDatabase() -> URL {
    FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).appending(path: "kanban.sqlite")
}

@Test @MainActor func ganttUsesProjectRowsAndEditsTheOriginalRevision() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let owner = try #require(workspace.feature(.projects))
    let tasks = try #require(workspace.feature(.tasks))
    let project = try await workspace.save(owner.draft(text: "出版计划"))
    var draft = tasks.draft(text: "校对", project: project.id.key, day: "2028-03-01")
    draft.values["startDay"] = "2028-02-28"
    draft.values["stage"] = Stage.active.rawValue
    draft.values["progress"] = "45"
    let active = try await workspace.save(draft)
    let single = try await workspace.save(tasks.draft(text: "定稿", project: project.id.key, day: "2028-03-02"))
    let pending = try await workspace.save(tasks.draft(text: "归档", project: project.id.key, day: ""))
    _ = try await workspace.save(tasks.draft(text: "其他项目", project: UUID()))
    model.showProject(project, tab: .kanban)
    model.route.showsGantt = true
    await model.load(model.request)
    let metrics = Metrics(size: CGSize(width: 760, height: 540))
    let page = PageContent(model: model, feature: owner, metrics: metrics)
    let board = KanbanView(model: model, project: project, tasks: page.tasks, metrics: metrics)
    let items = board.ganttItems(board.columns.flatMap(\.cards), today: "2028-03-02")
    #expect(items.map(\.id) == [active.id.key, single.id.key, pending.id.key])
    #expect(items.map(\.percent) == [45, 0, 0])
    #expect(items.map(\.overdue) == [true, false, false])
    #expect(items[1].dates?.lowerBound == items[1].dates?.upperBound)
    #expect(items[2].dates == nil)
    let range = try #require(items[0].dates)
    let now = try #require(LocalDay.date("2028-02-29"))
    let scale = GanttScale(ranges: [range], width: 350, now: now)
    #expect(scale.today == 3)
    #expect(scale.bar(for: range, width: 350).width == 150)
    #expect(scale.bar(for: range, width: 350).minX == 100)
    items[0].open()
    guard case .edit(var edit) = model.sheet else { Issue.record("任务行未打开编辑器"); return }
    #expect(edit.id == active.id && edit.expectedRevision == active.revision)
    edit.values["progress"] = "65"
    model.didSave(try await workspace.save(edit))
    await model.load(model.request)
    #expect(model.route.showsGantt && model.route.tab == .kanban)
    #expect(page.tasks.first(where: { $0.id == active.id })?.taskProgress == 65)
    model.route.todayOnly = true
    var spanning = tasks.draft(text: "跨日任务", project: project.id.key, day: "9999-12-31")
    spanning.values["startDay"] = "2000-01-01"
    let scheduled = try await workspace.save(spanning)
    model.didSave(scheduled)
    #expect(model.route.todayOnly)
    let filtered = KanbanView(model: model, project: project, tasks: [scheduled, pending], metrics: metrics)
    #expect(filtered.columns.flatMap(\.cards) == [scheduled])
}

@Test func ganttScaleBoundsSparseMultiYearSchedules() throws {
    let first = try #require(LocalDay.date("2000-01-01"))
    let last = try #require(LocalDay.date("2099-12-31"))
    let week = try #require(LocalDay.date("2000-01-08"))
    let compact = GanttScale(ranges: [first...week], width: 296, now: first)
    #expect(compact.daily && compact.ticks == Array(0..<8))
    for width: CGFloat in [280, 520, 730] {
        let scale = GanttScale(ranges: [first...last], width: width, now: last)
        #expect(scale.ticks.count <= Int(width / ControlMetrics.ganttTickWidth))
        #expect(scale.bar(for: first...first, width: width).minX == 0)
        #expect(scale.bar(for: last...last, width: width).maxX == width)
        #expect(scale.bar(for: last...last, width: width).width >= ControlMetrics.ganttMinimumBar)
        #expect(scale.today == scale.days - 1)
    }
}

@Test @MainActor func overviewInputAndEditorFeedTheSameProjectBoard() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let owner = try #require(workspace.feature(.projects))
    let tasks = try #require(workspace.feature(.tasks))
    let project = try await workspace.save(owner.draft(text: "视频剪辑"))
    let other = try await workspace.save(owner.draft(text: "学习计划"))
    let independent = try await workspace.save(tasks.draft(text: "散步"))
    let elsewhere = try await workspace.save(tasks.draft(text: "复习", project: other.id.key))
    model.showProject(project, tab: .all)
    await model.load(model.request)
    model.projectInputs[project.id] = ProjectInput(text: "整理镜头")
    await model.saveProjectInput(for: project.id)
    let quick = try #require(model.rows.first)
    #expect(quick.id.feature == tasks.id && quick.projectID == project.id.key)
    #expect(quick.stage == .waiting && quick.day == LocalDay.key())
    #expect(model.projectInputs[project.id] == nil)
    model.projectInputs[project.id] = ProjectInput(text: "开场用远景", kind: .notes)
    await model.saveProjectInput(for: project.id)
    await model.load(model.request)
    #expect(model.rows.count == 2)
    model.route.todayOnly = true
    model.create(.tasks)
    guard case .edit(var draft) = model.sheet else { Issue.record("未打开待办"); return }
    draft.values["title"] = "制作字幕"
    draft.values["day"] = ""
    draft.values["stage"] = Stage.review.rawValue
    let review = try await workspace.save(draft)
    model.didSave(review)
    #expect(model.project == project && model.route.tab == .all && !model.route.todayOnly)
    #expect(model.rows.contains(review))
    await model.load(model.request)
    let metrics = Metrics(size: CGSize(width: 1015, height: 800))
    let page = PageContent(model: model, feature: owner, metrics: metrics)
    model.route.tab = .tasks
    #expect(page.tasks == [quick, review])
    #expect(page.resources.map(\.title) == ["开场用远景"])
    model.route.tab = .kanban
    let board = KanbanView(model: model, project: model.project, tasks: page.tasks, metrics: metrics)
    #expect(board.columns.map(\.cards) == [[quick], [], [review], []])
    model.route.todayOnly = true
    #expect(board.columns.flatMap(\.cards) == [quick])
    model.select(tasks, grouped: false)
    await model.load(model.request)
    #expect(Set(model.rows.map(\.id)) == Set([independent.id, elsewhere.id, quick.id, review.id]))
}

@Test @MainActor func projectTrashRequiresConfirmationAndPreservesTasks() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let owner = try #require(workspace.feature(.projects))
    let project = try await workspace.save(owner.draft(text: "手工"))
    let tasks = try #require(workspace.feature(.tasks))
    let task = try await workspace.save(tasks.draft(text: "裁纸", project: project.id.key))
    model.showProject(project, tab: .all)
    await model.load(model.request)
    model.moveToTrash([project])
    #expect(model.pendingProjectTrash == [project] && !model.busy)
    #expect(try await workspace.trashContents().isEmpty)
    model.resolveProjectTrash(confirmed: false)
    #expect(model.pendingProjectTrash == nil && model.project == project)
    #expect(try await workspace.list(owner.id, query: "") == [project])
    model.moveToTrash([project])
    model.resolveProjectTrash(confirmed: true)
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.pendingProjectTrash == nil && model.route.detail == nil)
    #expect(try await workspace.trashContents().map(\.id) == [project.id])
    #expect(try await workspace.list(tasks.id, query: "") == [task])

    let toast = try #require(model.toast)
    toast.dismiss(from: Bindable(model).toast, performingUndo: true)
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.notice == L10n.text("已恢复"))
    #expect(model.toast?.undo == nil)
    #expect(try await workspace.trashContents().isEmpty)
    #expect(try await workspace.list(owner.id, query: "").map(\.id) == [project.id])
    #expect(try await workspace.list(tasks.id, query: "") == [task])
}

@Test func kanbanIndependentStagesAndOrderSurviveRestart() async throws {
    let file = boardDatabase()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let projects = try #require(workspace.feature(.projects))
    let tasks = try #require(workspace.feature(.tasks))
    var sample = projects.draft(text: "旅行短片")
    sample.values["goal"] = "做一支三分钟的纪录片"
    let project = try await workspace.save(sample)
    let first = try await workspace.save(tasks.draft(text: "修复风噪", project: project.id.key))
    let second = try await workspace.save(tasks.draft(text: "准备字幕", project: project.id.key))
    let third = try await workspace.save(tasks.draft(text: "选择配乐", project: project.id.key))
    let initial = BoardColumn("待办", cards: [first, second, third])
    let source = initial.cards[2]
    let edit = try #require(try initial.move(source, before: initial.cards[0].id, isProject: false))
    let moved = try await workspace.save(edit)
    #expect(moved.boardOrder < initial.cards[0].boardOrder)
    let between = try BoardOrder.between(moved, initial.cards[0])
    #expect(moved.boardOrder < between && between < initial.cards[0].boardOrder)
    let completed = try await workspace.save(moved.changingStage(to: .completed))
    #expect(completed.values["done"] == "1")
    #expect(try await tasks.badgeCount?() == 2)
    let column = BoardColumn("进行中", cards: [])
    let reopened = try await workspace.save(#require(try column.move(completed, before: nil, isProject: false)))
    #expect(reopened.values["done"] == "0")
    #expect(try await tasks.badgeCount?() == 3)
    let projectMove = try #require(try BoardColumn("准备中", cards: []).move(project, before: nil, isProject: true))
    let planned = try await workspace.save(projectMove)
    #expect(!planned.active && planned.projectStage == .planned)
    let paused = try await workspace.save(planned.changingProjectStage(to: .paused))
    let finished = try await workspace.save(paused.changingProjectStage(to: .completed))
    let next = try Composition.assemble(Composition.builtins, file: file)
    #expect(try await next.search("旅行短片") == [finished])
    #expect(try await next.search("纪录片") == [finished])
    #expect(try await next.search(reopened.title) == [reopened])
    #expect(try await next.list("today", query: "").allSatisfy { $0.id != project.id })
    let again = try await next.save(finished.changingProjectStage(to: .active))
    #expect(again.active)
    #expect(try await next.list("today", query: "").contains(again))
    let history = try #require(tasks.reader as? any BoardEventReading)
    let events = try await history.events(for: project.id.key, limit: 20)
    #expect(events.count == 5)
    #expect(events.first?.text.contains("进行中") == true)
    await #expect(throws: WorkspaceError.conflict) { try await workspace.save(edit) }
    let old = try #require(workspace.feature(.projects)?.reader as? any BoardEventReading)
    #expect(try await old.events(for: project.id.key, limit: 20).count == 5)
}

@Test func kanbanDelegationIsSingleUseAndRevisionBound() async throws {
    let file = boardDatabase()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let tasks = try #require(workspace.feature(.tasks))
    let delegate = try #require(workspace.handoff)
    let task = try await workspace.save(tasks.draft(text: "回归测试", project: UUID()))
    let revoked = try await delegate.authorizeCompletion(of: task)
    try await delegate.revokeCompletion(of: task)
    await #expect(throws: WorkspaceError.conflict) { try await delegate.complete(using: revoked) }
    let stale = try await delegate.authorizeCompletion(of: task)
    let edited = try await workspace.save(task.changingStage(to: .review))
    await #expect(throws: WorkspaceError.conflict) { try await delegate.complete(using: stale) }
    let replaced = try await delegate.authorizeCompletion(of: edited)
    let valid = try await delegate.authorizeCompletion(of: edited)
    await #expect(throws: WorkspaceError.conflict) { try await delegate.complete(using: replaced) }
    let next = try Composition.assemble(Composition.builtins, file: file)
    let recipient = try #require(next.handoff)
    let result = await withTaskGroup(of: WorkspaceRecord?.self) { group in
        for service in [delegate, recipient] {
            group.addTask { try? await service.complete(using: valid) }
        }
        var saved = [WorkspaceRecord]()
        for await item in group {
            if let item { saved.append(item) }
        }
        return saved
    }
    #expect(result.count == 1)
    let saved = try #require(result.first)
    #expect(saved.stage == .completed && saved.values["completedBy"] == "Agent")
    #expect(saved.revision == edited.revision + 1 && saved.projectID == task.projectID)
    await #expect(throws: WorkspaceError.conflict) { try await delegate.complete(using: valid) }
    #expect(try await tasks.badgeCount?() == 0)
    let open = try await workspace.save(saved.changingStage(to: .waiting))
    #expect(open.values["completedBy"] == nil)
}

@Test func kanbanFailureRollsBackEventGrantAndIndex() async throws {
    let file = boardDatabase()
    defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    let workspace = try Composition.assemble(Composition.builtins, file: file)
    let task = try await workspace.save(Draft(new: "tasks", values: ["title": "木工练习", "projectID": UUID().uuidString]))
    let service = try #require(workspace.handoff)
    let link = try await service.authorizeCompletion(of: task)
    let db = try DatabaseQueue(path: file.path)
    try await db.write { db in
        try db.execute(sql: """
            CREATE TRIGGER reject_event BEFORE INSERT ON tasks_events
            BEGIN SELECT RAISE(ABORT, 'synthetic'); END
            """)
    }
    await #expect(throws: DatabaseError.self) { try await service.complete(using: link) }
    #expect(try await workspace.search("木工") == [task])
    #expect(try await workspace.collaborationSources(matching: "已完成").isEmpty)
    try await db.write { db in try db.execute(sql: "DROP TRIGGER reject_event") }
    let saved = try await service.complete(using: link)
    #expect(try await workspace.collaborationSources(matching: "已完成").first?.id == saved.id)
}

@Test @MainActor func kanbanRouteRetainsProjectWhenCreatingInColumn() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    model.route.tab = .kanban
    #expect(!model.emptyPage)
    let project = try await workspace.save(Draft(new: "projects", values: ["name": "木工"]))
    model.showProject(project, tab: .kanban)
    await model.load(model.request)
    #expect(!model.emptyPage && model.project == project)
    model.proposeTask("测量高度", project: project.id.key)
    guard case .edit(let draft) = model.sheet else { Issue.record("未打开待办"); return }
    let saved = try await workspace.save(draft)
    model.didSave(saved)
    await model.load(model.request)
    #expect(model.route.tab == .kanban && model.project == project && model.rows == [saved])
    model.open(saved)
    model.back()
    #expect(model.route.tab == .kanban && model.route.detail == project.id)
    model.back()
    #expect(model.route.tab == .kanban && model.route.detail == nil)
}
