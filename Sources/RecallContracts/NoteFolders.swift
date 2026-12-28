import Foundation

package struct NoteFolder: Identifiable, Equatable, Sendable {
    package let id: UUID
    package let name: String
    package let projectID: UUID?
    package let revision: Int

    package init(id: UUID = UUID(), name: String, projectID: UUID? = nil, revision: Int = 1) {
        self.id = id
        self.name = name
        self.projectID = projectID
        self.revision = revision
    }
}

package extension WorkspaceRecord {
    var noteFolderID: UUID? { values["noteFolderID"].flatMap(UUID.init(uuidString:)) }
}

package enum NoteChange: Sendable {
    case create(NoteFolder, [WorkspaceRecord])
    case rename(NoteFolder, String)
    case dissolve(NoteFolder, [WorkspaceRecord])
    case move(WorkspaceRecord, NoteFolder?)
    case linkNote(WorkspaceRecord, UUID)
    case linkFolder(NoteFolder, [WorkspaceRecord], UUID?)

    package var records: [WorkspaceRecord] {
        switch self {
        case .create(_, let rows), .dissolve(_, let rows), .linkFolder(_, let rows, _): rows
        case .rename: []
        case .move(let row, _), .linkNote(let row, _): [row]
        }
    }

    var destination: UUID? {
        switch self {
        case .linkNote(_, let project): project
        case .linkFolder(_, _, let project): project
        case .create(let folder, _): folder.projectID
        case .move(_, let folder): folder?.projectID
        case .rename, .dissolve: nil
        }
    }
}

package protocol NoteFiling: Sendable {
    func folders() async throws -> [NoteFolder]
    func apply(_ change: NoteChange) async throws -> [WorkspaceRecord]
}

package extension Workspace {
    func noteFolders() async throws -> [NoteFolder] {
        guard let filing = feature(.notes)?.reader as? any NoteFiling else { return [] }
        return try await filing.folders()
    }

    func organizeNotes(_ change: NoteChange) async throws -> [WorkspaceRecord] {
        guard let notes = feature(.notes), let filing = notes.writer as? any NoteFiling,
              change.records.allSatisfy({ $0.id.feature == notes.id }) else { throw WorkspaceError.unavailable }
        if let project = change.destination {
            guard let projects = feature(.projects),
                  try await projects.reader.list(query: "").contains(where: { $0.id.key == project }) else {
                throw WorkspaceError.invalid(L10n.text("请选择已有项目。"))
            }
        }
        let saved = try await filing.apply(change)
        for row in saved { await assistant?.recordChanged(row.id) }
        return saved
    }
}
