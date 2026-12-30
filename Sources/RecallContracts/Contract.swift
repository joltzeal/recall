import Foundation

public struct FeatureID: Codable, Hashable, Sendable, ExpressibleByStringLiteral {
    public let value: String
    public init(_ value: String) { self.value = value }
    public init(stringLiteral value: String) { self.init(value) }
}

public struct RecordID: Codable, Hashable, Sendable {
    public let feature: FeatureID
    public let key: UUID

    public init(_ feature: FeatureID, key: UUID = UUID()) {
        self.feature = feature
        self.key = key
    }
}

public enum Symbol: String, Sendable {
    case folder, bookmark, inbox = "tray", note = "note.text", task = "checkmark.circle"
    case today = "sun.max", calendar, document = "doc.text"
    case grid = "square.grid.2x2", terminal
}

public struct Field: Identifiable, Sendable {
    public enum Kind: Sendable, Equatable {
        case text, multiline, copyable, toggle, project, day, stage, progress, projectStage
        case directory(nameField: String)
        case suggestions([String])
        case agent, noteKind, tags
    }
    public let id: String
    public let label: String
    public let kind: Kind
    public let required: Bool
    public let placeholder: String

    public init(_ id: String, _ label: String, kind: Kind = .text, required: Bool = false,
                placeholder: String = "") {
        self.id = id
        self.label = label
        self.kind = kind
        self.required = required
        self.placeholder = placeholder
    }
}

public typealias Values = [String: String]

public struct WorkspaceRecord: Identifiable, Sendable, Equatable {
    public let id: RecordID
    public let revision: Int
    public let title: String
    public let subtitle: String
    public let values: Values
    public let updated: Date?

    public init(id: RecordID, revision: Int, title: String, subtitle: String, values: Values,
                updated: Date? = nil) {
        self.id = id
        self.revision = revision
        self.title = title
        self.subtitle = subtitle
        self.values = values
        self.updated = updated
    }
}

public struct Draft: Identifiable, Sendable {
    public let id: RecordID
    package let originalAddress: String?
    package var originalFolder: String?
    package var folderRename: (from: String, to: String)?
    // Transient provenance for insights generated or restored in the same save.
    package var noteInsightBody: String?
    // Queued by the workspace, committed with the bookmark that authorized it.
    package var requestFolderAnalysis = false
    private var analysisChoice: Bool?
    public var analyzeWebPage: Bool {
        get { analysisChoice ?? (expectedRevision == nil || addressChanged) }
        set { analysisChoice = newValue }
    }
    package var addressChanged: Bool {
        originalAddress != values["url"]?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    public let expectedRevision: Int?
    public var values: Values
    public var image: Data?
    // Pasted bytes stay out of searchable fields and AI requests.
    package var noteFiles: [String: NoteFileSource] = [:]
    public var original: CollectionOriginal?
    public var preview: CollectionPreview?
    package var postImages: [String: Data]?
    public var preservesUpdateDate = false

    public init(new feature: FeatureID, values: Values = [:]) {
        id = RecordID(feature)
        originalAddress = nil
        expectedRevision = nil
        self.values = values
    }

    init(reserved id: RecordID, values: Values) {
        self.id = id
        self.values = values
        originalAddress = nil
        expectedRevision = nil
    }

    public init(editing record: WorkspaceRecord) {
        id = record.id
        originalAddress = record.values["url"]
        originalFolder = record.values["collectionFolder"]
        expectedRevision = record.revision
        values = record.values
    }
}

public enum WorkspaceError: LocalizedError, Equatable {
    case invalid(String)
    case webHTTP(Int)
    case conflict
    case unavailable
    case invalidRegistration(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        case .webHTTP(let status): L10n.text("网站返回 HTTP %@。", "\(status)")
        case .conflict: L10n.text("记录已更新。请保留当前输入，重新打开最新记录后再保存。")
        case .unavailable: L10n.text("此功能当前不可用。")
        case .invalidRegistration(let key): L10n.text("模块配置无效（%@）", "\(key)")
        }
    }
}

public protocol RecordReader: Sendable {
    func list(query: String) async throws -> [WorkspaceRecord]
}

public protocol RecordBatchReading: RecordReader {
    func records(keys: Set<UUID>) async throws -> [WorkspaceRecord]
}

public protocol PendingSourceReading: RecordReader {
    func pendingSources() async throws -> [WorkspaceRecord]
}

public protocol RecordWriter: Sendable {
    var trash: (any RecordTrash)? { get }
    func save(_ draft: Draft) async throws -> WorkspaceRecord
}

public extension RecordWriter {
    var trash: (any RecordTrash)? { nil }
}

public struct Feature: Identifiable, Sendable {
    public let layout: FeatureLayout
    public let id: FeatureID
    public let title: String
    public let symbol: Symbol
    public let fields: [Field]
    public let reader: any RecordReader
    public let writer: (any RecordWriter)?
    public let searchable: Bool
    public let writing: WritingAction?
    public let templates: [WritingAction]
    public let tools: [CollaborationTool]
    public let agents: (any AgentDirectory)?
    public let compose: (@Sendable ([WorkspaceRecord]) throws -> Draft)?
    public let badgeCount: (@Sendable () async throws -> Int)?

    public init(id: FeatureID, title: String, symbol: Symbol, fields: [Field] = [],
                reader: any RecordReader, writer: (any RecordWriter)? = nil,
                searchable: Bool = true, layout: FeatureLayout = .list,
                writing: WritingAction? = nil, templates: [WritingAction] = [], tools: [CollaborationTool] = [],
                agents: (any AgentDirectory)? = nil,
                badgeCount: (@Sendable () async throws -> Int)? = nil,
                compose: (@Sendable ([WorkspaceRecord]) throws -> Draft)? = nil) {
        self.layout = layout
        self.id = id
        self.title = title
        self.symbol = symbol
        self.fields = fields
        self.reader = reader
        self.writer = writer
        self.searchable = searchable
        self.writing = writing
        self.templates = templates
        self.tools = tools
        self.agents = agents
        self.compose = compose
        self.badgeCount = badgeCount
    }
}

public protocol TextGeneration: Sendable {
    var modelSetting: ModelSetting? { get }
    func generate(_ text: String) async throws -> String
    func generate(_ text: String, onChunk: @escaping @Sendable (String) async -> Void) async throws -> String
}

public extension TextGeneration {
    var modelSetting: ModelSetting? { nil }

    func generate(_ text: String, onChunk: @escaping @Sendable (String) async -> Void) async throws -> String {
        try await generate(text)
    }
}

public struct ModelSetting: Sendable {
    public let key: String
    public let label: String
    public let defaultValue: String
    public let models: (@Sendable () async throws -> [String])?

    package var currentValue: String {
        let saved = UserDefaults.standard.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return saved.isEmpty ? defaultValue : saved
    }

    public init(key: String, label: String, defaultValue: String,
                models: (@Sendable () async throws -> [String])? = nil) {
        self.key = key
        self.label = label
        self.defaultValue = defaultValue
        self.models = models
    }
}
