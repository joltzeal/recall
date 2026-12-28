import Foundation
import Testing
import RecallContracts
import RecallPlatform
import RecallToday

private struct RecordsReader: RecordReader {
    let records: [WorkspaceRecord]

    func list(query: String) async throws -> [WorkspaceRecord] {
        guard !query.isEmpty else { return records }
        return records.filter { record in
            record.title.localizedStandardContains(query)
                || record.values.values.contains { $0.localizedStandardContains(query) }
        }
    }
}

private func taskRecord(_ title: String, day: String, stage: Stage? = nil,
                        revision: Int = 1, key: UUID = UUID()) -> WorkspaceRecord {
    var values: Values = ["title": title, "day": day]
    if let stage {
        values["stage"] = stage.rawValue
        values["done"] = stage == .completed ? "1" : "0"
    }
    return WorkspaceRecord(id: RecordID("tasks", key: key), revision: revision, title: title,
                           subtitle: "任务原摘要", values: values)
}

private func projectRecord(_ title: String, active: Bool, revision: Int = 1,
                           document: String = "", summary: String = "",
                           key: UUID = UUID()) -> WorkspaceRecord {
    var values: Values = ["name": title, "active": active ? "1" : "0", "path": "~/Projects/\(title)"]
    if !document.isEmpty { values["document"] = document }
    if !summary.isEmpty { values["summary"] = summary }
    return WorkspaceRecord(id: RecordID("projects", key: key), revision: revision, title: title,
                           subtitle: summary.isEmpty ? "项目原摘要" : summary, values: values)
}

private func noteRecord(_ title: String, revision: Int = 1, summary: String = "笔记原摘要",
                        key: UUID = UUID()) -> WorkspaceRecord {
    WorkspaceRecord(id: RecordID("notes", key: key), revision: revision, title: title,
                    subtitle: "笔记预览", values: ["title": title, "body": "笔记正文\n第二行", "summary": summary])
}

private func bookmarkRecord(_ title: String, revision: Int = 1,
                            key: UUID = UUID()) -> WorkspaceRecord {
    WorkspaceRecord(id: RecordID("bookmarks", key: key), revision: revision, title: title,
                    subtitle: "https://example.org/路径", values: [
                        "title": title, "url": "https://example.org/路径", "summary": "收藏原摘要"
                    ])
}

private func invalidRegistration(_ work: () throws -> Feature) -> WorkspaceError? {
    do {
        _ = try work()
        return nil
    } catch let error as WorkspaceError {
        return error
    } catch {
        return nil
    }
}

@Suite(.serialized)
struct TodayBehaviorTests {
    @Test func midnightGroupsAndReopening() {
        let today = "2027-01-01"
        let previous = taskRecord("交接", day: "2026-12-31", stage: .review)
        #expect(previous.dayGroup(on: "2026-12-31") == .today)
        #expect(previous.dayGroup(on: today) == .overdue)
        for stage in Stage.allCases {
            let record = taskRecord("交接", day: previous.day, stage: stage, key: previous.id.key)
            #expect(record.dayGroup(on: today) == (stage == .completed ? .other : .overdue))
            #expect(taskRecord("当天", day: today, stage: stage).dayGroup(on: today) == .today)
        }
        #expect(taskRecord("稍后", day: "", stage: .waiting).dayGroup(on: today) == .other)
        #expect(taskRecord("未来", day: "2027-01-02", stage: .waiting).dayGroup(on: today) == .other)
    }

    @Test func todayIncludesActiveProjectsTodayCompletedAndOverdueUnfinishedOnly() async throws {
        let db = try Storage(file: nil, migrations: [])
        let today = LocalDay.key()
        let overdueDay = "2001-01-01"
        let futureDay = "2999-12-31"
        #expect(LocalDay.date(overdueDay) != nil)
        #expect(LocalDay.date(futureDay) != nil)
        #expect(overdueDay < today && today < futureDay)

        let tasks = RecordsReader(records: [
            taskRecord("今日待办", day: today, stage: .waiting, revision: 2),
            taskRecord("今日进行中", day: today, stage: .active, revision: 3),
            taskRecord("今日待检查", day: today, stage: .review, revision: 4),
            taskRecord("今日已完成", day: today, stage: .completed, revision: 5),
            taskRecord("逾期未完成", day: overdueDay, stage: .active, revision: 6),
            taskRecord("逾期已完成", day: overdueDay, stage: .completed, revision: 7),
            taskRecord("无日期", day: "", stage: .waiting, revision: 8),
            taskRecord("未来未完成", day: futureDay, stage: .waiting, revision: 9),
            taskRecord("未来已完成", day: futureDay, stage: .completed, revision: 10)
        ])
        let active = projectRecord("进行中项目", active: true, revision: 11,
                                   document: "# 活跃项目文档", summary: "活跃项目摘要")
        let paused = projectRecord("暂停项目", active: false, revision: 12,
                                   document: "# 暂停项目文档", summary: "暂停项目摘要")
        let projects = RecordsReader(records: [active, paused])
        let feature = try Today.module.make(Services(storage: db, readers: [
            "tasks": tasks, "projects": projects
        ]))
        #expect(feature.id.value == "today")
        #expect(!feature.searchable)
        #expect(feature.writer == nil)

        let expected = Array(tasks.records.prefix(5)) + [active]
        for _ in 0..<5 {
            let rows = try await feature.reader.list(query: "")
            #expect(rows == expected)
            #expect(rows.map(\.id.key) == expected.map(\.id.key))
            #expect(rows.map(\.revision) == [2, 3, 4, 5, 6, 11])
            #expect(rows.last?.values["document"] == "# 活跃项目文档")
            #expect(rows.last?.values["summary"] == "活跃项目摘要")
        }
        #expect(!expected.contains(paused))
        #expect(!expected.contains { $0.title == "逾期已完成" })
        #expect(!expected.contains { $0.title == "无日期" })
        #expect(!expected.contains { $0.title == "未来未完成" })
        #expect(!expected.contains { $0.title == "未来已完成" })
    }

    @Test func boardPassesThroughOriginalIDsRevisionsDocumentsAndSummaries() async throws {
        let db = try Storage(file: nil, migrations: [])
        let sharedKey = UUID()
        let today = LocalDay.key()
        let active = projectRecord("进行中项目", active: true, revision: 7,
                                   document: "# 项目文档\n保留原文", summary: "独立项目摘要", key: sharedKey)
        let paused = projectRecord("暂停项目", active: false, revision: 3,
                                   document: "# 暂停文档", summary: "")
        let taskTodayDone = taskRecord("今日已完成", day: today, stage: .completed, revision: 9)
        let taskOverdue = taskRecord("逾期未完成", day: "2001-01-01", stage: .active, revision: 2)
        let taskUndated = taskRecord("无日期", day: "", stage: .waiting, revision: 4)
        let taskFuture = taskRecord("未来任务", day: "2999-12-31", stage: .waiting, revision: 6)
        let note = noteRecord("未归类笔记", revision: 11, summary: "笔记独立摘要", key: sharedKey)
        let bookmark = bookmarkRecord("未归类收藏", revision: 13)
        let projects = RecordsReader(records: [active, paused])
        let tasks = RecordsReader(records: [taskTodayDone, taskOverdue, taskUndated, taskFuture])
        let notes = RecordsReader(records: [note])
        let bookmarks = RecordsReader(records: [bookmark])
        let feature = try Today.board.make(Services(storage: db, readers: [
            "projects": projects, "tasks": tasks, "notes": notes, "bookmarks": bookmarks
        ]))
        #expect(feature.id.value == "board")
        #expect(!feature.searchable)
        #expect(feature.writer == nil)

        let expected = [active, paused, taskTodayDone, taskOverdue, taskUndated, taskFuture, note, bookmark]
        for _ in 0..<5 {
            let rows = try await feature.reader.list(query: "")
            #expect(rows == expected)
            #expect(rows.map(\.id) == expected.map(\.id))
            #expect(rows.map(\.revision) == [7, 3, 9, 2, 4, 6, 11, 13])
            #expect(rows[0].id.feature == "projects" && rows[0].id.key == sharedKey)
            #expect(rows[6].id.feature == "notes" && rows[6].id.key == sharedKey)
            #expect(rows[0].id != rows[6].id)
            #expect(rows[0].values["document"] == "# 项目文档\n保留原文")
            #expect(rows[0].values["summary"] == "独立项目摘要")
            #expect(rows[0].subtitle == "独立项目摘要")
            #expect(rows[1].values["document"] == "# 暂停文档")
            #expect(rows[6].values["summary"] == "笔记独立摘要")
            #expect(rows[7].values["summary"] == "收藏原摘要")
            #expect(rows[2].stage == .completed)
            #expect(rows[3].day == "2001-01-01")
            #expect(rows[4].day == "")
            #expect(rows[5].day == "2999-12-31")
        }
    }

    @Test func todayAndBoardReportMissingReadersExplicitly() async throws {
        let db = try Storage(file: nil, migrations: [])
        let tasks = RecordsReader(records: [])
        let projects = RecordsReader(records: [])
        let notes = RecordsReader(records: [])
        let bookmarks = RecordsReader(records: [])

        #expect(invalidRegistration { try Today.module.make(Services(storage: db)) }
                == .invalidRegistration("tasks"))
        #expect(invalidRegistration {
            try Today.module.make(Services(storage: db, readers: ["tasks": tasks]))
        } == .invalidRegistration("projects"))
        #expect(invalidRegistration { try Today.board.make(Services(storage: db)) }
                == .invalidRegistration("projects"))
        #expect(invalidRegistration {
            try Today.board.make(Services(storage: db, readers: [
                "projects": projects, "tasks": tasks, "notes": notes
            ]))
        } == .invalidRegistration("bookmarks"))

        let today = try Today.module.make(Services(storage: db, readers: ["tasks": tasks, "projects": projects]))
        #expect(try await today.reader.list(query: "").isEmpty)
        let board = try Today.board.make(Services(storage: db, readers: [
            "projects": projects, "tasks": tasks, "notes": notes, "bookmarks": bookmarks
        ]))
        #expect(try await board.reader.list(query: "").isEmpty)
    }
}
