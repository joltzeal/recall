import Foundation
import GRDB
import RecallContracts
import RecallPlatform

extension AssistantService {
    func resolveTool(run id: UUID, tool key: UUID, accepting action: BotAction?) async throws {
        if let action {
            try action.validate()
            guard let function = action.function, enabledFunctions.contains(function) else {
                throw WorkspaceError.invalid(L10n.text("工具已停用，请先在设置中启用。"))
            }
        }

        // The owner saves the record and checks the pending card in the same transaction.
        // A duplicate confirmation or a concurrent decline rolls back the entire write.
        let draft: Draft
        switch action {
        case let .task(title, day):
            guard let owner = workspace.feature(.tasks) else { throw WorkspaceError.unavailable }
            draft = owner.draft(text: title, day: day)
        case let .note(title, body):
            guard let owner = workspace.feature(.notes) else { throw WorkspaceError.unavailable }
            var note = owner.draft(text: body)
            note.values["title"] = title
            note.values["kind"] = NoteKind.article.rawValue
            draft = note
        case .reminder, .disk, .trash, .file, nil:
            try await store.storage.write { db in
                try AssistantStore.resolveTool(id, key, action, files: self.files, in: db)
            }
            return
        case .observation, .clock, .search, .command, .inspect, .process, .plan: throw WorkspaceError.conflict
        }
        guard let writer = workspace[draft.id.feature]?.writer as? any TransactionalRecordWriter else {
            throw WorkspaceError.unavailable
        }
        let saved = try await writer.save(draft) { db, record in
            try AssistantStore.resolveTool(id, key, action, record: record, files: self.files, in: db)
        }
        recordChanged(saved.id)
    }
}

extension AssistantStore {
    static func resolveTool(_ id: UUID, _ key: UUID, _ action: BotAction?, record: WorkspaceRecord? = nil,
                            files: AssistantFiles, in db: Database) throws {
        guard var run = try read(db, "WHERE id=?", [id.uuidString]).first,
              run.status == .question, !run.remote, !run.automatic, !run.advisory, run.messageOnly != true,
              let index = run.toolCards.firstIndex(where: { $0.id == key }),
              run.toolCards[index].state == .pending else { throw WorkspaceError.conflict }
        var tools = run.toolCards
        var item = tools[index]
        var target: BotFile?
        if let action {
            var book = try self.book(db)
            guard let function = action.function, ToolRegistry(run: run).permits(function), item.action.function == function,
                  let job = book.jobs.first(where: { $0.id == run.job && !$0.paused }) else {
                throw WorkspaceError.conflict
            }
            let proposed = item.action
            item.action = action
            item.state = .completed
            switch action {
            case .task, .note:
                guard let record else { throw WorkspaceError.conflict }
                item.record = record.id
                item.receipt = "已" + action.title + " · " + String(record.title.prefix(80))
            case let .reminder(message, date):
                var reminder = BotJob(id: item.id, bot: job.bot, name: String(message.prefix(26)))
                reminder.reminder = true
                reminder.schedule = .once
                reminder.goal = message
                reminder.first = date
                book.jobs.append(reminder)
                try save(book, in: db, now: .now)
                item.receipt = "已安排提醒 · " + date.formatted(date: .abbreviated, time: .shortened)
            case .disk: item.receipt = try AssistantEnvironment.diskSpace()
            case .file(let op, _):
                guard action == proposed, op.writes, item.change != nil else { throw WorkspaceError.conflict }
                item.directoryIdentity = try AssistantFiles.apply(item, in: run)
                item.receipt = "已执行 · " + op.title
            case let .trash(ref, _):
                guard action == proposed, let file = item.files?.first, file.id == ref else {
                    throw WorkspaceError.conflict
                }
                if run.folderIdentity != nil {
                    let folder = try AssistantFiles.authorizedRoot(run)
                    guard file.url.path.hasPrefix(folder.path + "/") else { throw WorkspaceError.conflict }
                }
                target = file
                item.receipt = "已移入废纸篓 · " + ref
            case .observation, .clock, .search, .command, .inspect, .process, .plan: throw WorkspaceError.conflict
            }
        } else {
            item.state = .declined
            item.receipt = "已取消 · " + item.action.title
        }
        tools[index] = item
        run.showTools(tools)
        run.read = run.status != .question
        run.notifyAt = nil
        run.finished = .now
        try update(run, db)
        // Stage the receipt first. A failed move rolls back this transaction.
        if let target { try files.trash(target) }
    }
}
