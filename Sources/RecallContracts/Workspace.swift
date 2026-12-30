import Foundation

public enum SearchProject: Hashable, Sendable {
    case all, unassigned, project(UUID)
}

public extension Feature {
    func missingRequiredField(in values: Values) -> Field? {
        fields.first { field in
            field.required && (values[field.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

public struct Workspace: Sendable {
    package var updates: (any UpdateServing)?
    package var projectHooks: (any ProjectHookConfiguring)?
    package var conversations: (any ConversationReading)?
    package var makeVault: (@Sendable () -> any CredentialVault)?
    package var makeSites: (@Sendable () -> any SiteServing)?
    package var makeProximity: (@MainActor @Sendable (any ProximitySystem) -> any ProximityServing)?
    public package(set) var assistant: (any BotServing)?
    public var collectionRules = CollectionRuleRegistry()
    public let collectionAI: CollectionAI
    public let decision: (any DecisionServing)?
    public let webSettings: WebPreferences
    public let collectionFactory: CollectionFactory
    public let processing: CollectionProcessing
    package let intelligence: CollectionIntelligence
    public let providers: [any ContentProvider]
    public let reading = ReadingQueue()
    public let externalPlugins: (any PluginHosting)?
    public let knowledge: (any KnowledgeEngine)?
    public let sessions: (any SessionArchive)?
    public let features: [Feature]

    public let recognition: (any ImageRecognition)?
    public let speechCapture: (@MainActor @Sendable () -> any SpeechCapture)?
    public let ai: (any TextGeneration)?
    public private(set) var plugins = PluginCatalog()

    public init(_ features: [Feature], ai: (any TextGeneration)? = nil, recognition: (any ImageRecognition)? = nil,
                speechCapture: (@MainActor @Sendable () -> any SpeechCapture)? = nil,
                tools: [CollaborationTool] = [], knowledge: (any KnowledgeEngine)? = nil,
                sessions: (any SessionArchive)? = nil, externalPlugins: (any PluginHosting)? = nil,
                providers: [any ContentProvider] = [],
                decision: (any DecisionServing)? = nil, collectionAI: CollectionAI = CollectionAI(),
                webSettings: WebPreferences = WebPreferences(),
                collectionFactory: CollectionFactory = CollectionFactory(),
                media: (any CollectionMediaAnalyzing)? = nil, embedding: (any LocalEmbedding)? = nil) throws {
        self.collectionFactory = collectionFactory
        self.providers = providers
        self.decision = decision
        self.collectionAI = collectionAI
        self.webSettings = webSettings
        self.externalPlugins = externalPlugins
        self.knowledge = knowledge
        self.sessions = sessions
        self.recognition = recognition
        self.speechCapture = speechCapture
        self.ai = ai
        var seen = Set<FeatureID>()
        if knowledge != nil { seen.insert(KnowledgeItem.feature) }
        for feature in features {
            let keys = feature.fields.map(\.id)
            guard !feature.id.value.isEmpty, seen.insert(feature.id).inserted,
                  Set(keys).count == keys.count, !keys.contains(""),
                  feature.writer == nil || !keys.isEmpty else {
                throw WorkspaceError.invalidRegistration(feature.id.value)
            }
        }
        self.features = features
        let bookmarks = features.first { $0.layout == .bookmarks }
        intelligence = CollectionIntelligence(owner: bookmarks, settings: collectionAI, ai: ai,
                                              decision: decision as? any FolderDecisionServing, embedding: embedding)
        processing = CollectionProcessing(owner: bookmarks, media: media, intelligence: intelligence)
        plugins = try PluginCatalog(features.flatMap(\.tools) + tools)
    }

    public subscript(id: FeatureID) -> Feature? { features.first { $0.id == id } }

    public func save(_ draft: Draft) async throws -> WorkspaceRecord {
        try await save(draft, reportingWebLinks: [])
    }

    func save(_ draft: Draft, reportingWebLinks links: Set<UUID>, pageMaterial: String? = nil) async throws -> WorkspaceRecord {
        guard let owner = self[draft.id.feature], let writer = owner.writer else {
            throw WorkspaceError.unavailable
        }
        let hasImage = owner.layout == .notes && (draft.image != nil || draft.values["imageID"] != nil)
        let localItem = owner.layout == .bookmarks && draft.values["collectionKind"] != nil && draft.values["url"] == nil
        if let field = owner.missingRequiredField(in: draft.values), !(hasImage && field.id == "body"),
           !(localItem && field.id == "url") {
            throw WorkspaceError.invalid(L10n.text("请填写%@。", "\(field.label)"))
        }
        var pending = draft
        if owner.layout == .bookmarks, let address = draft.values["url"]?.trimmingCharacters(in: .whitespacesAndNewlines) {
            pending.values["captureBrowserURL"] = nil
            let changed = draft.expectedRevision != nil && draft.addressChanged
            if changed {
                pending.resetWebLinks()
            }
            if changed || (draft.values["sourceURL"].map { $0 != address } ?? false) {
                Enrichment.invalidateSource(&pending.values)
            }
            if draft.addressChanged || draft.analyzeWebPage, provider(for: address) != nil {
                if draft.addressChanged || pending.values["sourceURL"] == nil {
                    pending.values["fetchPending"] = address
                }
                if draft.analyzeWebPage && ai != nil && collectionAI.webEnabled {
                    pending.values["webJob"] = "analyze"
                }
            }
            if pending.values["fetchPending"] != nil || pending.values["webJob"] != nil {
                Enrichment.clearWebFailure(&pending.values)
            }
        }
        if owner.layout == .bookmarks {
            try collectionRules.apply(to: &pending.values)
            let policy = collectionAI.settings
            let vision = policy.smartFolders && policy.filing.automatic && policy.filing.images
                && draft.values["collectionKind"] == CollectionKind.image.rawValue && draft.preview != nil
            if localItem, draft.expectedRevision == nil, ai != nil, policy.analyzeFiles || vision,
               draft.values["collectionKind"] != CollectionKind.folder.rawValue,
               vision || ["body", "assetText", "mediaPending", "visualTags"].contains(where: { draft.values[$0] != nil }) {
                pending.requestFolderAnalysis = true
            }
        }
        let saved = try await writer.save(pending)
        guard saved.id == draft.id else { throw WorkspaceError.invalidRegistration(owner.id.value) }
        await assistant?.recordChanged(saved.id)
        if pending.requestFolderAnalysis { await intelligence.start() }
        if owner.layout == .bookmarks, saved.needsWebWork {
            await reading.add(saved, workspace: self, pageMaterial: pageMaterial)
        } else if owner.layout == .bookmarks, saved.values["url"] != nil {
            await reading.updated(saved.id, linked: links)
        }
        return saved
    }

    public func list(_ id: FeatureID, query: String) async throws -> [WorkspaceRecord] {
        guard let active = self[id] else { throw WorkspaceError.unavailable }
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sources = text.isEmpty ? [active] : features.filter(\.searchable)
        return try await collect(sources, text: text, project: .all)
    }

    public func search(_ query: String, type: FeatureID? = nil,
                       project: SearchProject = .all) async throws -> [WorkspaceRecord] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if let type {
            guard let source = self[type], source.searchable else { throw WorkspaceError.unavailable }
            return try await collect([source], text: text, project: project)
        }
        if text.isEmpty, let board = feature(.board) {
            return try await collect([board], text: text, project: project)
        }
        return try await collect(features.filter(\.searchable), text: text, project: project)
    }

    private func collect(_ sources: [Feature], text: String,
                         project: SearchProject) async throws -> [WorkspaceRecord] {
        if !text.isEmpty { try await knowledge?.prepare() }
        var results = [WorkspaceRecord]()
        var seen = Set<RecordID>()
        for source in sources {
            try Task.checkCancellation()
            let rows = try await source.reader.list(query: text)
            for row in rows {
                guard let owner = self[row.id.feature] else {
                    throw WorkspaceError.invalidRegistration(source.id.value)
                }
                switch project {
                case .all: break
                case .unassigned:
                    guard owner.layout != .projects, row.resourceProjects.isEmpty else { continue }
                case .project(let id):
                    guard owner.layout == .projects ? row.id.key == id : row.resourceProjects.contains(id) else { continue }
                }
                if seen.insert(row.id).inserted { results.append(row) }
            }
        }
        try Task.checkCancellation()
        return results
    }

    /// Each owner commits independently. Only failed IDs need a fresh snapshot for retry.
    public func assignInbox(_ records: [WorkspaceRecord], to project: UUID) async throws -> [RecordID: WorkspaceError] {
        guard let projects = feature(.projects),
              try await projects.reader.list(query: "").contains(where: { $0.id == RecordID(projects.id, key: project) })
        else { throw WorkspaceError.invalid(L10n.text("请选择已有项目。")) }

        var failures = [RecordID: WorkspaceError]()
        var seen = Set<RecordID>()
        for row in records where seen.insert(row.id).inserted {
            guard row.resourceProjects.isEmpty, row.stage != .completed,
                  self[row.id.feature]?.fields.contains(where: { $0.kind == .project && $0.id == "projectID" }) == true else {
                failures[row.id] = .invalid(L10n.text("此记录无法在收集箱归类。"))
                continue
            }
            var draft = Draft(editing: row)
            draft.values["projectID"] = project.uuidString
            do {
                _ = try await save(draft)
            } catch let error as WorkspaceError {
                failures[row.id] = error
            } catch {
                failures[row.id] = .invalid(L10n.text("保存失败，请重试。"))
            }
        }
        return failures
    }
}
