import Foundation

package enum NoteFileSource: Sendable {
    case pasted(NoteFile)
    case merged(RecordID)
}

public struct NoteFile: Sendable, Equatable {
    public let name: String
    public let data: Data

    package static let maxBytes = 20 * 1024 * 1024
    package static let scheme = "recall-file"

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }

    package static func key(for url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        let key = String(url.absoluteString.dropFirst(scheme.count + 1))
        guard key.count == 12, key.allSatisfy(\.isHexDigit) else { return nil }
        return key
    }

    package static func keys(in body: String) -> Set<String> {
        let matches = body.ranges(of: scheme + ":")
        return Set(matches.compactMap { match in
            let key = body[match.upperBound...].prefix(12)
            guard key.count == 12, key.allSatisfy(\.isHexDigit) else { return nil }
            return String(key)
        })
    }
}

public protocol NoteArchive: Sendable {
    func revisions(for id: RecordID, before: Int, limit: Int) async throws -> [WorkspaceRecord]
    func image(for id: RecordID, key: UUID) async throws -> Data
    func file(for id: RecordID, key: String) async throws -> NoteFile
    func related(to id: RecordID) async throws -> Set<RecordID>
    func setLink(_ first: RecordID, _ second: RecordID, enabled: Bool) async throws
}

@MainActor public protocol SpeechCapture: AnyObject {
    func start(_ receive: @escaping @MainActor @Sendable (String, Bool) -> Void) async throws
    func finish()
    func cancel()
}

public protocol ImageRecognition: Sendable {
    func captureRegion() async throws -> Data?
    func recognize(_ image: Data) async throws -> String
}

public extension Workspace {
    var noteArchive: (any NoteArchive)? {
        feature(.notes)?.reader as? any NoteArchive
    }

    func clippedDraft(text: String) throws -> Draft {
        try quickDraft(text, defaultKind: .notes)
    }
}

public extension WorkspaceRecord {
    var imageID: UUID? { values["imageID"].flatMap(UUID.init(uuidString:)) }

    func restoring(_ previous: WorkspaceRecord) throws -> Draft {
        guard previous.id == id, previous.revision < revision else { throw WorkspaceError.conflict }
        var draft = Draft(editing: self)
        draft.values = previous.values
        draft.noteInsightBody = previous.values["body"]
        return draft
    }
}
