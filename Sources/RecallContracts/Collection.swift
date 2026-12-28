import Foundation

public enum CollectionInput: Sendable {
    case text(String)
    case file(URL)
    case data(Data, name: String)
}

public enum CollectionKind: String, Sendable, CaseIterable {
    case web, repository, image, pdf, text, document, audio, video, archive, folder, file

    public var label: String { L10n.text(labelKey) }

    package var labelKey: String {
        switch self {
        case .web: "网页"
        case .repository: "代码仓库"
        case .image: "图片"
        case .pdf: "PDF"
        case .text: "文本"
        case .document: "文档"
        case .audio: "音频"
        case .video: "视频"
        case .archive: "压缩包"
        case .folder: "文件夹"
        case .file: "文件"
        }
    }

    public static func link(_ address: String) -> Self {
        URL(string: address).flatMap(CapturedLink.repository) == nil ? .web : .repository
    }
}

/// The payload travels with the draft, never in the searchable field dictionary.
public enum CollectionOriginal: Sendable {
    case bytes(Data)
    case file(URL, size: Int, modified: Date?)
}

public struct CollectionPreview: Sendable {
    public let data: Data
    public let aspect: Double

    public init(data: Data, aspect: Double) {
        self.data = data
        self.aspect = aspect
    }
}

public struct CollectionMaterial: Sendable {
    public var fields: Values
    public var original: CollectionOriginal?
    public var preview: CollectionPreview?

    public init(fields: Values, original: CollectionOriginal? = nil, preview: CollectionPreview? = nil) {
        self.fields = fields
        self.original = original
        self.preview = preview
    }
}

public protocol CollectionProvider: Sendable {
    /// Return nil for unsupported inputs and throw on failure.
    func resolve(_ input: CollectionInput) async throws -> CollectionMaterial?
}

public struct CollectionFactory: Sendable {
    private let providers: [any CollectionProvider]

    public init(_ providers: [any CollectionProvider] = []) {
        self.providers = providers + [LinkCollectionProvider(), TextCollectionProvider()]
    }

    public func resolve(_ input: CollectionInput) async throws -> CollectionMaterial {
        for provider in providers {
            try Task.checkCancellation()
            if let result = try await provider.resolve(input) { return result }
        }
        throw WorkspaceError.invalid(L10n.text("请添加文件、图片、文字或链接。"))
    }
}

private struct LinkCollectionProvider: CollectionProvider {
    func resolve(_ input: CollectionInput) async throws -> CollectionMaterial? {
        guard case .text(let text) = input, let link = CapturedLink(text) else { return nil }
        return CollectionMaterial(fields: link.fields(original: text))
    }
}

private struct TextCollectionProvider: CollectionProvider {
    func resolve(_ input: CollectionInput) async throws -> CollectionMaterial? {
        guard case .text(let text) = input, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return CollectionMaterial(fields: ["collectionKind": CollectionKind.text.rawValue, "body": text])
    }
}

public protocol CollectionReading: PendingSourceReading, RecordBatchReading {
    func preview(for id: RecordID) async throws -> Data?
    func export(_ id: RecordID, to destination: URL) async throws
    func folder(for id: RecordID) async throws -> URL
}

public protocol CollectionOrganizing: Sendable {
    func organize(_ drafts: [Draft]) async throws -> [WorkspaceRecord]
}

public extension Workspace {
    var collectionReader: (any CollectionReading)? { feature(.bookmarks)?.reader as? any CollectionReading }

    func organizeCollection(_ drafts: [Draft]) async throws -> [WorkspaceRecord] {
        guard let organizer = feature(.bookmarks)?.writer as? any CollectionOrganizing else {
            throw WorkspaceError.unavailable
        }
        let saved = try await organizer.organize(drafts)
        for row in saved where row.needsWebWork {
            await reading.add(row, workspace: self)
        }
        return saved
    }

    func collectionDraft(_ input: CollectionInput, project: UUID? = nil) async throws -> Draft {
        guard let owner = feature(.bookmarks) else { throw WorkspaceError.unavailable }
        let material = try await collectionFactory.resolve(input)
        var draft = Draft(new: owner.id, values: material.fields)
        draft.values["projectID"] = project?.uuidString
        draft.original = material.original
        draft.preview = material.preview
        return draft
    }
}

public extension WorkspaceRecord {
    var collectionKind: CollectionKind {
        values["collectionKind"].flatMap(CollectionKind.init) ?? .link(values["url"] ?? "")
    }

    var collectionTags: [String] {
        let automatic: String?
        if webResource == .repository, values["sourceURL"] != nil {
            // Old automatic tags include the host, owner and frequent README words.
            let topics = values["sourceTags"]?.replacingOccurrences(of: " · ", with: " ")
            automatic = values["insightTags"]?.isEmpty == false ? values["meta.language"] : topics
        } else {
            automatic = values["autoTags"] ?? values["url"].flatMap { URL(string: $0)?.host }
        }
        let excluded = Set(NoteTags.parse(values["excludedTags"] ?? "").map { $0.lowercased() })
        let generated = NoteTags.parse([values["insightTags"]?.replacingOccurrences(of: " · ", with: " "), values["providerTags"], automatic].compactMap { $0 }.joined(separator: " "))
            .filter { !excluded.contains($0.lowercased()) }
        return NoteTags.parse(([values["tags"] ?? ""] + generated).joined(separator: " "))
    }
}
