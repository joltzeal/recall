import Foundation
import Testing
import RecallContracts
import RecallPlatform
import RecallInbox

private enum FakeFailure: Error, Equatable, Sendable {
    case countUnavailable
}

private actor FakeSource: InboxCounting {
    let id: FeatureID
    private var records: [WorkspaceRecord]
    private var failure: FakeFailure?

    init(id: FeatureID, records: [WorkspaceRecord] = []) {
        self.id = id
        self.records = records
    }

    func replace(_ record: WorkspaceRecord) {
        guard let index = records.firstIndex(where: { $0.id == record.id }) else { return }
        records[index] = record
    }

    func setFailure(_ failure: FakeFailure?) {
        self.failure = failure
    }

    func list(query: String) async throws -> [WorkspaceRecord] {
        guard !query.isEmpty else { return records }
        return records.filter { record in
            record.title.localizedStandardContains(query)
                || record.values.values.contains { $0.localizedStandardContains(query) }
        }
    }

    func inboxCount() async throws -> Int {
        if let failure { throw failure }
        return records.reduce(into: 0) { count, record in
            guard record.projectID == nil else { return }
            if id == "tasks", record.stage == .completed { return }
            count += 1
        }
    }
}

private struct ReadOnlyStub: RecordReader {
    func list(query: String) async throws -> [WorkspaceRecord] { [] }
}

private func sampleRecord(_ feature: FeatureID, revision: Int = 1, title: String,
                          project: UUID? = nil, stage: Stage? = nil, day: String = "") -> WorkspaceRecord {
    var values = Values()
    if let project { values["projectID"] = project.uuidString }
    if let stage {
        values["stage"] = stage.rawValue
        values["done"] = stage == .completed ? "1" : "0"
    }
    if !day.isEmpty { values["day"] = day }
    return WorkspaceRecord(id: RecordID(feature), revision: revision, title: title,
                           subtitle: "", values: values)
}

private func assigningProject(_ project: UUID?, to record: WorkspaceRecord) -> WorkspaceRecord {
    var values = record.values
    values["projectID"] = project?.uuidString ?? ""
    return WorkspaceRecord(id: record.id, revision: record.revision + 1, title: record.title,
                           subtitle: record.subtitle, values: values, updated: record.updated)
}

private func assigningStage(_ stage: Stage, to record: WorkspaceRecord) -> WorkspaceRecord {
    var values = record.values
    values["stage"] = stage.rawValue
    values["done"] = stage == .completed ? "1" : "0"
    return WorkspaceRecord(id: record.id, revision: record.revision + 1, title: record.title,
                           subtitle: record.subtitle, values: values, updated: record.updated)
}

private func snapshot(_ feature: Feature) async throws -> (rows: [WorkspaceRecord], count: Int) {
    guard let badge = feature.badgeCount else { throw WorkspaceError.unavailable }
    let rows = try await feature.reader.list(query: "")
    let count = try await badge()
    return (rows, count)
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
struct InboxBehaviorTests {
    @Test func categorizeUndoCategorizeCompleteAndReopenKeepListAndBadgeInSync() async throws {
        let db = try Storage(file: nil, migrations: [])
        let projectA = UUID()
        let projectB = UUID()
        let projectC = UUID()
        let taskOpen = sampleRecord("tasks", title: "未归类待办", stage: .waiting, day: LocalDay.key())
        let taskProject = sampleRecord("tasks", title: "已归类任务", project: projectA, stage: .waiting)
        let taskDone = sampleRecord("tasks", title: "已完成未归类", stage: .completed)
        let taskReview = sampleRecord("tasks", title: "待检查未归类", stage: .review)
        let noteOpen = sampleRecord("notes", title: "未归类笔记")
        let noteProject = sampleRecord("notes", title: "已归类笔记", project: projectB)
        let bookmarkOpen = sampleRecord("bookmarks", title: "未归类收藏")
        let bookmarkProject = sampleRecord("bookmarks", title: "已归类收藏", project: projectB)
        let tasks = FakeSource(id: "tasks", records: [taskOpen, taskProject, taskDone, taskReview])
        let notes = FakeSource(id: "notes", records: [noteOpen, noteProject])
        let bookmarks = FakeSource(id: "bookmarks", records: [bookmarkOpen, bookmarkProject])
        let inbox = try Inbox.module.make(Services(storage: db, readers: [
            "tasks": tasks, "notes": notes, "bookmarks": bookmarks
        ]))
        #expect(inbox.id.value == "inbox")
        #expect(!inbox.searchable)
        #expect(inbox.writer == nil)

        var state = try await snapshot(inbox)
        #expect(state.rows.map(\.id) == [taskOpen.id, taskReview.id, noteOpen.id, bookmarkOpen.id])
        #expect(state.count == 4)
        #expect(state.count == state.rows.count)

        // Categorize an inbox task: its owner stores the project and both the list and count drop it.
        let categorizedTask = assigningProject(projectC, to: taskOpen)
        await tasks.replace(categorizedTask)
        state = try await snapshot(inbox)
        #expect(state.rows.map(\.id) == [taskReview.id, noteOpen.id, bookmarkOpen.id])
        #expect(state.count == 3)
        #expect(state.count == state.rows.count)

        // Undo categorization with the normalized empty project value.
        let restoredTask = assigningProject(nil, to: categorizedTask)
        await tasks.replace(restoredTask)
        #expect(restoredTask.projectID == nil)
        #expect(restoredTask.values["projectID"] == "")
        state = try await snapshot(inbox)
        #expect(state.rows.map(\.id) == [restoredTask.id, taskReview.id, noteOpen.id, bookmarkOpen.id])
        #expect(state.count == 4)
        #expect(state.count == state.rows.count)

        // Completing removes the task from both views, including its done flag.
        let completedTask = assigningStage(.completed, to: restoredTask)
        await tasks.replace(completedTask)
        #expect(completedTask.values["done"] == "1")
        state = try await snapshot(inbox)
        #expect(state.rows.map(\.id) == [taskReview.id, noteOpen.id, bookmarkOpen.id])
        #expect(state.count == 3)
        #expect(state.count == state.rows.count)

        // Reopening restores the same record with done reset to 0.
        let reopenedTask = assigningStage(.active, to: completedTask)
        await tasks.replace(reopenedTask)
        #expect(reopenedTask.values["done"] == "0")
        state = try await snapshot(inbox)
        #expect(state.rows.map(\.id) == [reopenedTask.id, taskReview.id, noteOpen.id, bookmarkOpen.id])
        #expect(state.count == 4)
        #expect(state.count == state.rows.count)

        // Notes follow the same categorize / undo path through their own fake counter.
        let categorizedNote = assigningProject(projectC, to: noteOpen)
        await notes.replace(categorizedNote)
        state = try await snapshot(inbox)
        #expect(state.rows.map(\.id) == [reopenedTask.id, taskReview.id, bookmarkOpen.id])
        #expect(state.count == 3)
        #expect(state.count == state.rows.count)

        let restoredNote = assigningProject(nil, to: categorizedNote)
        await notes.replace(restoredNote)
        state = try await snapshot(inbox)
        #expect(state.rows.map(\.id) == [reopenedTask.id, taskReview.id, restoredNote.id, bookmarkOpen.id])
        #expect(state.count == 4)
        #expect(state.count == state.rows.count)

        // Repeating the view does not drift the list or the badge.
        for _ in 0..<5 {
            let repeated = try await snapshot(inbox)
            #expect(repeated.rows == state.rows)
            #expect(repeated.count == state.count)
        }
    }

    @Test func missingDependencyOrMissingCounterConformanceIsReported() throws {
        let db = try Storage(file: nil, migrations: [])
        #expect(invalidRegistration { try Inbox.module.make(Services(storage: db)) }
                == .invalidRegistration("tasks"))

        let tasks = FakeSource(id: "tasks")
        let notes = FakeSource(id: "notes")
        #expect(invalidRegistration {
            try Inbox.module.make(Services(storage: db, readers: ["tasks": tasks, "notes": notes]))
        } == .invalidRegistration("bookmarks"))

        let readOnly = ReadOnlyStub()
        #expect(invalidRegistration {
            try Inbox.module.make(Services(storage: db, readers: [
                "tasks": tasks, "notes": readOnly, "bookmarks": FakeSource(id: "bookmarks")
            ]))
        } == .invalidRegistration("notes"))
    }

    @Test func countingFailurePropagatesInsteadOfReturningZeroOrFallbackCount() async throws {
        let db = try Storage(file: nil, migrations: [])
        let tasks = FakeSource(id: "tasks", records: [sampleRecord("tasks", title: "待办", stage: .waiting)])
        let notes = FakeSource(id: "notes", records: [sampleRecord("notes", title: "笔记")])
        let bookmarks = FakeSource(id: "bookmarks", records: [sampleRecord("bookmarks", title: "收藏")])
        let inbox = try Inbox.module.make(Services(storage: db, readers: [
            "tasks": tasks, "notes": notes, "bookmarks": bookmarks
        ]))
        let badge = try #require(inbox.badgeCount)
        await notes.setFailure(.countUnavailable)

        do {
            _ = try await badge()
            Issue.record("badgeCount swallowed a counter failure")
        } catch let error as FakeFailure {
            #expect(error == .countUnavailable)
        } catch {
            Issue.record("badgeCount surfaced an unexpected error: \(error)")
        }

        // The list stays available and the failure is not hidden by a fallback computation.
        let listed = try await inbox.reader.list(query: "")
        #expect(listed.map(\.id.feature) == ["tasks", "notes", "bookmarks"])

        await notes.setFailure(nil)
        let recovered = try await snapshot(inbox)
        #expect(recovered.count == 3)
        #expect(recovered.count == recovered.rows.count)
    }
}
