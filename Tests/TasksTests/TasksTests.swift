import Foundation
import Testing
import RecallContracts
import RecallPlatform
import RecallTasks

private func temporaryDatabase() -> URL {
    FileManager.default.temporaryDirectory
        .appending(path: "RecallTasksTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        .appending(path: "tasks.sqlite")
}

private func makeTaskWorkspace(_ storage: Storage, includePlan: Bool = false) throws -> (Feature, Feature?, Workspace) {
    let tasks = try Tasks.module.make(Services(storage: storage))
    guard includePlan else { return (tasks, nil, try Workspace([tasks])) }
    let plan = try Tasks.plan.make(Services(storage: storage, readers: ["tasks": tasks.reader]))
    return (tasks, plan, try Workspace([tasks, plan]))
}

private func saveTask(_ workspace: Workspace, feature: Feature, title: String, day: String,
                      stage: Stage = .waiting, project: UUID? = nil, summary: String? = nil) async throws -> WorkspaceRecord {
    var draft = feature.draft(text: title, day: day)
    draft.values["stage"] = stage.rawValue
    if let project { draft.values["projectID"] = project.uuidString }
    if let summary { draft.values["summary"] = summary }
    return try await workspace.save(draft)
}

@Suite(.serialized)
struct TasksBehaviorTests {
    @Test func scheduleAndProgressSurviveReopenAndRejectedEdits() async throws {
        let url = temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let saved: WorkspaceRecord
        do {
            let storage = try Storage(file: url, migrations: Tasks.module.migrations)
            let (feature, _, workspace) = try makeTaskWorkspace(storage)
            var draft = feature.draft(text: "整理音轨", project: UUID(), day: "2027-01-02")
            draft.values["stage"] = Stage.active.rawValue
            draft.values["startDay"] = "2026-12-30"
            draft.values["progress"] = "35"
            saved = try await workspace.save(draft)
            #expect(saved.scheduled(on: "2026-12-30"))
            #expect(saved.scheduled(on: "2027-01-01"))
            #expect(saved.scheduled(on: "2027-01-02"))
            #expect(!saved.scheduled(on: "2027-01-03"))
            #expect(saved.taskProgress == 35)

            for (key, value) in [("day", ""), ("startDay", "2026-02-29"), ("startDay", "2027-01-03"),
                                 ("progress", "-1"), ("progress", "100"), ("progress", "12.5")] {
                var invalid = Draft(editing: saved)
                invalid.values["title"] = "无效修改"
                invalid.values[key] = value
                await #expect(throws: WorkspaceError.self) { try await workspace.save(invalid) }
            }
            #expect(try await workspace.search("无效修改").isEmpty)
        }
        let storage = try Storage(file: url, migrations: Tasks.module.migrations)
        let (_, _, workspace) = try makeTaskWorkspace(storage)
        #expect(try await workspace.search("音轨") == [saved])
        let review = try await workspace.save(saved.changingStage(to: .review))
        #expect(review.taskProgress == 35)
        await #expect(throws: WorkspaceError.conflict) { try await workspace.save(saved.changingStage(to: .waiting)) }
        let done = try await workspace.save(review.changingStage(to: .completed))
        #expect(done.taskProgress == 100)
        let reopened = try await workspace.save(done.changingStage(to: .active))
        #expect(reopened.taskProgress == nil)
        #expect(reopened.taskStartDay == "2026-12-30")
        let waiting = try await workspace.save(reopened.changingStage(to: .waiting))
        #expect(waiting.taskProgress == 0)
    }

    @Test func sortsAcrossYearsAndUnscheduledStablyAfterReopen() async throws {
        let url = temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let migrations = Tasks.module.migrations

        let past: WorkspaceRecord
        let newYear: WorkspaceRecord
        let yearEnd: WorkspaceRecord
        let nextYear: WorkspaceRecord
        let unscheduled: WorkspaceRecord
        let completedEarly: WorkspaceRecord
        let completedToday: WorkspaceRecord
        do {
            let storage = try Storage(file: url, migrations: migrations)
            let (feature, _, workspace) = try makeTaskWorkspace(storage)
            // Deliberately save out of order.
            unscheduled = try await saveTask(workspace, feature: feature, title: "未安排", day: "")
            nextYear = try await saveTask(workspace, feature: feature, title: "跨年未来", day: "2026-01-01")
            newYear = try await saveTask(workspace, feature: feature, title: "跨年首日", day: "2025-01-01", stage: .active)
            yearEnd = try await saveTask(workspace, feature: feature, title: "年末检查", day: "2025-12-31", stage: .review)
            past = try await saveTask(workspace, feature: feature, title: "去年逾期", day: "2024-12-31")
            completedEarly = try await saveTask(workspace, feature: feature, title: "早年已完成", day: "2024-01-01", stage: .completed)
            completedToday = try await saveTask(workspace, feature: feature, title: "今日已完成", day: LocalDay.key(), stage: .completed)

            let expected = [past, newYear, yearEnd, nextYear, unscheduled, completedEarly, completedToday]
            let first = try await feature.reader.list(query: "")
            #expect(first == expected)
            #expect(first.map(\.day) == ["2024-12-31", "2025-01-01", "2025-12-31", "2026-01-01", "", "2024-01-01", LocalDay.key()])
            for _ in 0..<10 {
                #expect(try await feature.reader.list(query: "") == first)
            }
            #expect(try await workspace.list("tasks", query: "") == first)
        }

        let reopenedStorage = try Storage(file: url, migrations: migrations)
        let (reopenedFeature, _, reopenedWorkspace) = try makeTaskWorkspace(reopenedStorage)
        let expected = [past, newYear, yearEnd, nextYear, unscheduled, completedEarly, completedToday]
        for _ in 0..<3 {
            #expect(try await reopenedFeature.reader.list(query: "") == expected)
            #expect(try await reopenedWorkspace.list("tasks", query: "") == expected)
        }
    }

    @Test func sameDayOrderingUsesCompletionThenUpdatedDescendingThenRecordID() async throws {
        let url = temporaryDatabase()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let migrations = Tasks.module.migrations
        let day = "2025-06-15"
        let alpha: WorkspaceRecord
        let bravo: WorkspaceRecord
        let charlie: WorkspaceRecord
        let completed: WorkspaceRecord
        let echo: WorkspaceRecord
        var expectedTitles = [String]()
        var expectedIDs = [UUID]()
        do {
            let storage = try Storage(file: url, migrations: migrations)
            let (feature, _, workspace) = try makeTaskWorkspace(storage)
            alpha = try await saveTask(workspace, feature: feature, title: "Alpha", day: day)
            bravo = try await saveTask(workspace, feature: feature, title: "Bravo", day: day, stage: .active)
            charlie = try await saveTask(workspace, feature: feature, title: "Charlie", day: day, stage: .review)
            completed = try await saveTask(workspace, feature: feature, title: "Completed", day: day, stage: .completed)
            echo = try await saveTask(workspace, feature: feature, title: "Echo", day: day, stage: .review)

            // Pin timestamps so the ordering contract does not depend on clock resolution.
            let timestamps: [(WorkspaceRecord, Double)] = [
                (alpha, 100), (bravo, 300), (charlie, 200), (completed, 400), (echo, 300)
            ]
            try await storage.write { db in
                for (record, timestamp) in timestamps {
                    try db.execute(sql: "UPDATE tasks SET updated = ? WHERE id = ?",
                                   arguments: [timestamp, record.id.key.uuidString])
                }
            }
            let tie = [bravo, echo].sorted { $0.id.key.uuidString < $1.id.key.uuidString }
            expectedTitles = [tie[0].title, tie[1].title, "Charlie", "Alpha", "Completed"]
            expectedIDs = [tie[0].id.key, tie[1].id.key, charlie.id.key, alpha.id.key, completed.id.key]
            for _ in 0..<10 {
                let rows = try await feature.reader.list(query: "")
                #expect(rows.map(\.title) == expectedTitles)
                #expect(rows.map(\.id.key) == expectedIDs)
                #expect(rows.map(\.updated) == [300, 300, 200, 100, 400].map { Date(timeIntervalSince1970: $0) })
            }
        }

        let reopenedStorage = try Storage(file: url, migrations: migrations)
        let (feature, _, _) = try makeTaskWorkspace(reopenedStorage)
        let rows = try await feature.reader.list(query: "")
        #expect(rows.map(\.title) == expectedTitles)
        #expect(rows.map(\.id.key) == expectedIDs)
        #expect(rows.map(\.updated) == [300, 300, 200, 100, 400].map { Date(timeIntervalSince1970: $0) })
    }

    @Test func allFourStagesReopenAndPreserveSummaryAndProject() async throws {
        let storage = try Storage(file: nil, migrations: Tasks.module.migrations)
        let (feature, plan, workspace) = try makeTaskWorkspace(storage, includePlan: true)
        let planFeature = try #require(plan)
        let project = UUID()
        let day = "2026-03-01"
        let independentSummary = "独立摘要🙂：状态变化时保留"
        let original = try await saveTask(workspace, feature: feature, title: "状态流转", day: day,
                                          stage: .waiting, project: project, summary: independentSummary)
        #expect(original.revision == 1)
        #expect(original.stage == .waiting)
        #expect(original.values["done"] == "0")
        #expect(try await planFeature.reader.list(query: "") == [original])

        var current = original
        for (offset, stage) in Stage.allCases.enumerated() {
            if stage != .waiting {
                current = try await workspace.save(current.changingStage(to: stage))
            }
            #expect(current.revision == 1 + offset)
            #expect(current.stage == stage)
            #expect(current.values["stage"] == stage.rawValue)
            #expect(current.values["done"] == (stage == .completed ? "1" : "0"))
            #expect(current.title == "状态流转")
            #expect(current.values["title"] == "状态流转")
            #expect(current.day == day)
            #expect(current.values["day"] == day)
            #expect(current.projectID == project)
            #expect(current.values["projectID"] == project.uuidString)
            #expect(current.values["summary"] == independentSummary)
            #expect(current.subtitle == "\(day) · \(stage.rawValue)")
            let planRows = try await planFeature.reader.list(query: "")
            let taskRows = try await feature.reader.list(query: "")
            if stage == .completed {
                #expect(planRows.isEmpty)
                #expect(taskRows == [current])
                #expect(try await feature.badgeCount?() == 0)
            } else {
                #expect(planRows == [current])
                #expect(taskRows == [current])
                #expect(try await feature.badgeCount?() == 1)
            }
        }

        let reopened = try await workspace.save(current.changingStage(to: .waiting))
        #expect(reopened.revision == 5)
        #expect(reopened.stage == .waiting)
        #expect(reopened.values["done"] == "0")
        #expect(reopened.projectID == project)
        #expect(reopened.values["summary"] == independentSummary)
        #expect(reopened.subtitle == "\(day) · 待办")
        #expect(try await planFeature.reader.list(query: "") == [reopened])
        #expect(try await feature.reader.list(query: "") == [reopened])
        #expect(try await feature.badgeCount?() == 1)
    }

    @Test func planContainsOnlyUnfinishedOriginalRecordsAndRequiresTasksReader() async throws {
        let storage = try Storage(file: nil, migrations: Tasks.module.migrations)
        #expect(throws: WorkspaceError.self) { try Tasks.plan.make(Services(storage: storage)) }
        let (feature, plan, workspace) = try makeTaskWorkspace(storage, includePlan: true)
        let planFeature = try #require(plan)
        #expect(planFeature.id.value == "plan")
        #expect(!planFeature.searchable)
        #expect(planFeature.writer == nil)

        let active = try await saveTask(workspace, feature: feature, title: "进行中", day: "2025-01-01", stage: .active)
        let waiting = try await saveTask(workspace, feature: feature, title: "待办", day: "2025-01-02", stage: .waiting)
        let review = try await saveTask(workspace, feature: feature, title: "待检查", day: "", stage: .review)
        _ = try await saveTask(workspace, feature: feature, title: "已完成有日期", day: "2024-12-31", stage: .completed)
        _ = try await saveTask(workspace, feature: feature, title: "已完成无日期", day: "", stage: .completed)

        let expected = [active, waiting, review]
        for _ in 0..<5 {
            #expect(try await planFeature.reader.list(query: "") == expected)
            #expect(try await workspace.list("plan", query: "") == expected)
        }
        let allTasks = try await feature.reader.list(query: "")
        #expect(allTasks.count == 5)
        #expect(allTasks.suffix(2).allSatisfy { $0.stage == .completed })

        let reviewDone = try await workspace.save(review.changingStage(to: .completed))
        #expect(try await planFeature.reader.list(query: "") == [active, waiting])
        let waitingReview = try await workspace.save(waiting.changingStage(to: .review))
        #expect(try await planFeature.reader.list(query: "") == [active, waitingReview])
        let activeDone = try await workspace.save(active.changingStage(to: .completed))
        #expect(try await planFeature.reader.list(query: "") == [waitingReview])
        #expect([reviewDone, waitingReview, activeDone].allSatisfy { $0.stage == .completed || $0.stage == .review })
    }

    @Test func invalidDatesAndStagesAreRejectedAndLeaveStoredTaskUntouched() async throws {
        let storage = try Storage(file: nil, migrations: Tasks.module.migrations)
        let (feature, _, workspace) = try makeTaskWorkspace(storage)
        let baseline = try await saveTask(workspace, feature: feature, title: "有效闰日", day: "2024-02-29",
                                          stage: .waiting, project: UUID(), summary: "保留")
        let invalidDays = [
            "2026-02-29", "2026-02-30", "2026-04-31", "2026-13-01", "2026-00-10",
            "2026-1-01", "26-01-01", "2026/01/01", "2026-01-01 ", "2026-01-01\n", "abcd-ef-gh"
        ]
        for day in invalidDays {
            var draft = feature.draft(text: "非法日期", day: day)
            draft.values["stage"] = Stage.waiting.rawValue
            await #expect(throws: WorkspaceError.self) { try await workspace.save(draft) }
        }
        for stage in ["", "不存在", "done", "已完成 "] {
            var draft = feature.draft(text: "非法状态", day: "2026-01-01")
            draft.values["stage"] = stage
            await #expect(throws: WorkspaceError.self) { try await workspace.save(draft) }
        }

        var invalidEdit = Draft(editing: baseline)
        invalidEdit.values["day"] = "2025-02-29"
        invalidEdit.values["title"] = "不应覆盖"
        await #expect(throws: WorkspaceError.self) { try await workspace.save(invalidEdit) }

        var invalidStageEdit = Draft(editing: baseline)
        invalidStageEdit.values["stage"] = "损坏状态"
        await #expect(throws: WorkspaceError.self) { try await workspace.save(invalidStageEdit) }

        #expect(try await feature.reader.list(query: "") == [baseline])
        #expect(try await feature.badgeCount?() == 1)
    }
}
