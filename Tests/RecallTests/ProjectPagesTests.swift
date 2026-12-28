import Foundation
import Testing
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem

@Test @MainActor func projectResourcesMergeExplicitLinksAndRestoreFilteredNavigation() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, providers: [])
    let archive = try #require(workspace.noteArchive)
    let projects = try #require(workspace.feature(.projects))
    let notes = try #require(workspace.feature(.notes))
    let bookmarks = try #require(workspace.feature(.bookmarks))
    let project = try await workspace.save(projects.draft(text: "旅行短片"))
    let other = try await workspace.save(projects.draft(text: "采访"))
    let note = try await workspace.save(notes.draft(text: "摄影提纲\n第三幕补拍海边", project: other.id.key))
    _ = try await workspace.save(notes.draft(text: "其他项目笔记", project: other.id.key))
    let model = Workbench(workspace)
    let page = PageContent(model: model, feature: projects, metrics: Metrics(size: CGSize(width: 760, height: 540)))
    model.showProject(project, tab: .resources)
    await model.load(model.request)
    #expect(model.emptyPage)
    try await archive.setLink(note.id, project.id, enabled: true)
    await model.load(model.request)
    #expect(!model.emptyPage)
    #expect(page.resources.map(\.id) == [note.id])

    let local = try await workspace.save(notes.draft(text: "旁白", project: project.id.key))
    let bookmark = try await workspace.save(bookmarks.draft(text: "https://example.org/coast"))
    let accepted = try await workspace.changeResource(bookmark, project: project.id.key, origin: .accepted)
    for item in [local, accepted] { try await archive.setLink(project.id, item.id, enabled: true) }
    await model.load(model.request)
    #expect(page.resources.count == 3)
    #expect(Set(page.resources.map(\.id)) == [note.id, local.id, accepted.id])
    #expect(accepted.resourceOrigin(in: project.id.key) == .accepted)
    let filter = ProjectResourceFilter(kind: .notes, origin: .manual, query: " 补拍 ")
    model.route.resourceFilter = filter
    let result = filter.results(in: page.resources, project: project.id.key, workspace: workspace)
    #expect(result.visible.map(\.id) == [note.id])
    page.openRecord(note)
    await model.load(model.request)
    #expect(model.current?.id == note.id)
    model.back()
    await model.load(model.request)
    #expect(model.project?.id == project.id)
    #expect(model.route.tab == .resources && model.route.scroll == note.id)
    #expect(model.route.resourceFilter == filter)

    try await archive.setLink(note.id, project.id, enabled: false)
    try await archive.setLink(accepted.id, project.id, enabled: false)
    await model.load(model.request)
    #expect(Set(page.resources.map(\.id)) == [local.id, accepted.id])
}

@Test func projectResourceFiltersRespectProjectOriginAndCountBothTypes() throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil, providers: [])
    let project = UUID()
    let links = """
    [{"id":"\(project)","origin":"automatic","date":0}]
    """
    let link = WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "example.org", subtitle: "",
                               values: ["url": "https://example.org/coast", "resourceLinks": links, "tags": "摄影"])
    let note = WorkspaceRecord(id: RecordID("notes"), revision: 1, title: "日出", subtitle: "**取景** 清单",
                               values: ["insightTags": "摄影 · 剪辑"])
    let rows = [note, link]
    var filter = ProjectResourceFilter(kind: .bookmarks, query: "#摄影")
    let results = filter.results(in: rows, project: project, workspace: workspace)
    #expect(results.visible == [link])
    #expect(results.notes == 1 && results.bookmarks == 1)
    filter.origin = .automatic
    filter.query = "EXAMPLE"
    #expect(filter.results(in: rows, project: project, workspace: workspace).visible == [link])
    #expect(filter.results(in: rows, project: UUID(), workspace: workspace).visible.isEmpty)
    #expect(link.projectExcerpt(title: link.title, note: false).contains("/coast"))
    #expect(note.projectExcerpt(title: note.title, note: true) == "取景 清单")
}

@Test func projectAgendaGroupsSpanningTasksAndOrdersOutstandingWork() {
    func task(_ day: String, start: String = "", stage: Stage = .waiting) -> WorkspaceRecord {
        WorkspaceRecord(id: RecordID("tasks"), revision: 1, title: "剪辑", subtitle: "",
                        values: ["day": day, "startDay": start, "stage": stage.rawValue])
    }
    let overdue = task("2026-03-01")
    let today = task("2026-03-03")
    let spanning = task("2026-03-06", start: "2026-03-02", stage: .review)
    let tomorrow = task("2026-03-09", start: "2026-03-04")
    let later = task("2026-03-05")
    let unscheduled = task("")
    let done = task("2026-03-03", stage: .completed)
    let previous = task("2026-02-28", stage: .completed)
    let agenda = ProjectAgenda([done, later, today, unscheduled, spanning, previous, tomorrow, overdue],
                               today: "2026-03-03")
    #expect(agenda.pending == [overdue, today, spanning, tomorrow, later, unscheduled])
    #expect(agenda.groups[.today] == [today, spanning])
    #expect(agenda.groups[.completed] == [done, previous])
    #expect(agenda.scheduled == 3 && agenda.dueToday == 2)
    #expect(agenda.overdue == 1 && agenda.review == 1)
    #expect(agenda.completed == 2 && agenda.total == 8)
}
