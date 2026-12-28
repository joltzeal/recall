import Foundation
import RecallContracts
import RecallPlatform
import RecallProjects

/// Only this projection crosses the local process boundary.
struct ProjectSnapshot: Codable {
    struct TaskItem: Codable {
        let id: UUID
        let revision: Int
        let title: String
        let stage: String
        let progress: Int?
        let day: String

        init(_ row: WorkspaceRecord) {
            id = row.id.key
            revision = row.revision
            title = row.title
            stage = row.stage.rawValue
            progress = row.taskProgress
            day = row.day
        }
    }

    let id: UUID
    let revision: Int
    let name: String
    let projectStage: String
    let fields: Values
    let properties: [ProjectProperty]
    let tasks: [TaskItem]

    init(project: WorkspaceRecord, tasks: [WorkspaceRecord]) {
        id = project.id.key
        revision = project.revision
        name = project.title
        projectStage = project.projectStage.rawValue
        let allowed = ["summary", "projectKind", "tags", "aliases", "goal", "last", "next", "document",
                       "reporter", "reportedAt", "reportStatus"]
        fields = project.values.filter { allowed.contains($0.key) }
        properties = project.values.projectProperties.filter { !$0.localOnly }
        self.tasks = tasks.map(TaskItem.init)
    }
}

private struct ProjectReport: Decodable {
    struct Change: Decodable {
        let id: UUID?
        let revision: Int?
        let title: String?
        let stage: String
        let progress: Int?
    }

    let id: UUID
    let revision: Int
    let actor: String
    let last: String?
    let next: String?
    let projectStage: String?
    let properties: Values?
    let tasks: [Change]?

    func edit(_ project: WorkspaceRecord) throws -> Draft {
        guard id == project.id.key, revision == project.revision else { throw WorkspaceError.conflict }
        guard !actor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              actor.count <= 48, actor.rangeOfCharacter(from: .controlCharacters) == nil,
              last != nil || next != nil || projectStage != nil || properties?.isEmpty == false || tasks?.isEmpty == false
        else { throw WorkspaceError.invalid(L10n.text("请提供工具名称和本次更新。")) }
        var draft = Draft(editing: project)
        if let projectStage {
            guard let stage = ProjectStage(rawValue: projectStage) else { throw WorkspaceError.invalid(L10n.text("项目状态无效。")) }
            draft = project.changingProjectStage(to: stage)
        }
        if let last { draft.values["last"] = last }
        if let next { draft.values["next"] = next }
        if let properties {
            var attributes = draft.values.projectProperties
            for key in properties.keys.sorted() {
                let name = key.trimmingCharacters(in: .whitespacesAndNewlines)
                let value = properties[key] ?? ""
                if let index = attributes.firstIndex(where: {
                    $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == name.lowercased()
                }) {
                    guard attributes[index].source == "工具 · " + actor else {
                        throw WorkspaceError.invalid(L10n.text("已有属性由用户或其他来源维护，请在 Recall 内确认。"))
                    }
                    attributes[index].value = value
                } else {
                    attributes.append(ProjectProperty(name: name, value: value, source: "工具 · " + actor))
                }
            }
            draft.values.projectProperties = attributes
        }
        return draft
    }

    func taskDrafts(_ current: [WorkspaceRecord], owner: Feature) throws -> [Draft] {
        let existing = Dictionary(uniqueKeysWithValues: current.map { ($0.id.key, $0) })
        var seen = Set<UUID>()
        return try (tasks ?? []).map { change in
            guard let stage = Stage(rawValue: change.stage) else { throw WorkspaceError.invalid(L10n.text("任务状态无效。")) }
            var draft: Draft
            if let key = change.id {
                guard let task = existing[key], change.revision == task.revision, seen.insert(key).inserted,
                      change.title == nil || change.title == task.title else { throw WorkspaceError.conflict }
                draft = task.changingStage(to: stage)
            } else {
                guard let title = change.title, change.revision == nil else { throw WorkspaceError.conflict }
                draft = owner.draft(text: title, project: id, day: "")
                draft.values["stage"] = stage.rawValue
            }
            if stage == .waiting || stage == .completed { draft.values["progress"] = nil }
            if let percent = change.progress {
                guard (stage == .active || stage == .review) ? (0...99).contains(percent)
                        : percent == (stage == .completed ? 100 : 0) else { throw WorkspaceError.invalid(L10n.text("任务进度无效。")) }
                if stage == .active || stage == .review { draft.values["progress"] = String(percent) }
            }
            draft.values["completedBy"] = stage == .completed ? actor : nil
            draft.values["reportedBy"] = actor
            draft.values["reportedRevision"] = String((draft.expectedRevision ?? 0) + 1)
            return draft
        }
    }
}

extension Composition {
    static func exchange(in workspace: Workspace, at path: String, report: Data? = nil) async throws -> Data {
        let directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
        var isDirectory: ObjCBool = false
        guard !path.isEmpty, !path.utf8.contains(0),
              FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory), isDirectory.boolValue,
              let project = try await workspace.project(at: directory), project.values["projectAccess"] == "1",
              let tasks = workspace.feature(.tasks) else {
            throw WorkspaceError.invalid(L10n.text("未找到已开放工具读写的本地项目。"))
        }
        let rows = try await tasks.reader.list(query: "").filter { $0.projectID == project.id.key }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = report else {
            guard let latest = try await workspace.project(at: directory), latest.id == project.id,
                  latest.revision == project.revision else { throw WorkspaceError.conflict }
            return try encoder.encode(ProjectSnapshot(project: project, tasks: rows))
        }
        guard data.count <= 131072, let update = try? JSONDecoder().decode(ProjectReport.self, from: data),
              let writer = workspace[project.id.feature]?.writer as? any ProjectReporting,
              let taskWriter = tasks.writer as? DocumentStore else { throw WorkspaceError.invalid(L10n.text("更新格式无效或内容过长。")) }
        let draft = try update.edit(project)
        let items = try update.taskDrafts(rows, owner: tasks)
        var changes = [String]()
        if update.last != nil || update.next != nil { changes.append(L10n.text("更新了进度")) }
        if !items.isEmpty {
            let titles = items.prefix(3).map { item in
                let title = String((item.values["title"] ?? "").prefix(60))
                let stage = item.values["stage"] ?? ""
                let percent = item.values["progress"].map { " " + $0 + "%" } ?? ""
                return title + " → " + stage + percent
            }
            changes.append(L10n.text("看板 %@ 项　%@", String(items.count), titles.joined(separator: L10n.text("、"))))
        }
        if let properties = update.properties, !properties.isEmpty {
            changes.append(L10n.text("属性　%@", properties.keys.sorted().joined(separator: L10n.text("、"))))
        }
        let saved = try await writer.report(draft, at: directory, actor: update.actor, changes: changes, delivery: nil) { db in
            for item in items {
                try Task.checkCancellation()
                _ = try taskWriter.saveInTransaction(item, db: db)
            }
        }
        struct Receipt: Encodable {
            let id: UUID
            let revision: Int
            let tasks: [UUID]
        }
        return try encoder.encode(Receipt(id: saved.id.key, revision: saved.revision, tasks: items.map(\.id.key)))
    }

    public static var isProjectCommand: Bool {
        guard let flag = CommandLine.arguments.dropFirst().first else { return false }
        return ["--project-context", "--project-update", "--project-hook"].contains(flag)
    }

    private static func standardInput() throws -> Data {
        var bytes = Data()
        while let part = try FileHandle.standardInput.read(upToCount: 131073 - bytes.count), !part.isEmpty {
            bytes.append(part)
            if bytes.count > 131072 { throw WorkspaceError.invalid(L10n.text("更新内容过长。")) }
        }
        return bytes
    }

    public static func runProjectCommand() async -> Never {
        do {
            let arguments = CommandLine.arguments
            let hook = arguments[1] == "--project-hook"
            guard hook ? arguments.count == 4 : arguments.count <= 3 else {
                throw WorkspaceError.invalid(L10n.text("请检查项目命令参数。"))
            }
            let client = hook ? ProjectHookClient(rawValue: arguments[2]) : nil
            let projectID = hook ? UUID(uuidString: arguments[3]) : nil
            if hook && (client == nil || projectID == nil) { throw WorkspaceError.invalid(L10n.text("无效的回写来源或项目。")) }
            let file = try Storage.defaultURL()
            guard FileManager.default.fileExists(atPath: file.path) else { throw WorkspaceError.unavailable }
            let workspace = try assemble(builtins, file: file)
            let result: Data
            let changed: Bool
            if let client, let projectID {
                guard let binary = Bundle.main.executableURL else { throw WorkspaceError.unavailable }
                let payload = try JSONDecoder().decode(ProjectHook.self, from: standardInput())
                (result, changed) = try await payload.receive(in: workspace, client: client, projectID: projectID,
                                                             binary: binary, files: ProjectHookFiles(binary: binary))
            } else {
                let path = arguments.count == 3 ? arguments[2] : FileManager.default.currentDirectoryPath
                let report = arguments[1] == "--project-update" ? try standardInput() : nil
                result = try await exchange(in: workspace, at: path, report: report)
                changed = report != nil
            }
            if changed {
                DistributedNotificationCenter.default().postNotificationName(
                    .recallProjectReported, object: nil, userInfo: nil, deliverImmediately: true)
            }
            try FileHandle.standardOutput.write(contentsOf: result + Data([10]))
            exit(0)
        } catch {
            let message = (error as? WorkspaceError)?.errorDescription ?? L10n.text("项目操作失败，请检查数据和权限。")
            try? FileHandle.standardError.write(contentsOf: Data((message + "\n").utf8))
            exit(1)
        }
    }
}
