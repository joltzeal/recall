import Foundation
import RecallContracts
import RecallPlatform
import RecallProjects
import RecallNotes
import RecallTasks
import RecallBookmarks
import RecallInbox
import RecallToday
import RecallAssistant
import RecallSites

public enum Composition {
    public static var builtins: [Module] {
        [Today.module, Inbox.module, Tasks.plan, Projects.module, Tasks.module,
         Notes.module, Bookmarks.module, Today.board, Projects.tools]
    }

    public static func start() async throws -> Workspace {
        let magpie = ConfiguredMagpie()
        var workspace = try assemble(builtins, file: Storage.defaultURL(), ai: magpie,
                            media: FileCollectionProvider(settings: { CollectionProcessingOptions.stored() }),
                            decision: magpie)
        workspace.updates = GitHubUpdates(bundle: .main)
        workspace.conversations = LocalConversations()
        if let binary = Bundle.main.executableURL { workspace.projectHooks = ProjectHookFiles(binary: binary) }
        return workspace
    }

    public static func assemble(_ modules: [Module], file: URL?, ai: (any TextGeneration)? = nil,
                                tools: [CollaborationTool] = [], embedding: (any LocalEmbedding)? = SystemEmbedding(),
                                adapters: [any KnowledgeAdapter] = [TextFileAdapter(), MediaFileAdapter()],
                                providers: [any ContentProvider]? = nil,
                                assistantLookups: [CollaborationTool] = [],
                                collectionFactory: CollectionFactory? = nil,
                                media: any CollectionMediaAnalyzing = FileCollectionProvider(),
                                decision: (any DecisionServing)? = nil, collectionAI: CollectionAI = CollectionAI(),
                                webSettings: WebPreferences = WebPreferences()) throws -> Workspace {
        let ordered = try Module.ordered(modules)
        let storage = try Storage(file: file, migrations: ordered.flatMap(\.migrations))
        var features = [FeatureID: Feature]()
        for module in ordered {
            let readers = features.filter { module.dependencies.contains($0.key) }.mapValues(\.reader)
            let feature = try module.make(Services(storage: storage, ai: ai, readers: readers))
            guard feature.id == module.id else { throw WorkspaceError.invalidRegistration(module.id.value) }
            features[module.id] = feature
        }
        let installed = modules.compactMap { features[$0.id] }
        let knowledge = LocalKnowledge(storage: storage, features: installed, embedding: embedding, adapters: adapters)
        var workspace = try Workspace(installed, ai: ai, recognition: LocalRecognition(),
                             speechCapture: { LocalSpeechCapture() }, tools: tools,
                             knowledge: knowledge, sessions: LocalSessions(storage: storage),
                             externalPlugins: file.map { LocalPluginHost(database: $0) },
                             providers: providers ?? SiteProvider.builtins(settings: webSettings),
                             decision: decision, collectionAI: collectionAI, webSettings: webSettings,
                             collectionFactory: collectionFactory ?? CollectionFactory([media]),
                             media: media, embedding: embedding)
        workspace.makeVault = { LocalVault(storage: storage) }
        workspace.makeSites = { SiteService(storage: storage, probe: SiteHTTP.check) }
        workspace.makeProximity = { ProximityService(system: $0) }
        workspace.assistant = try AssistantService(storage: storage, workspace: workspace,
                                                   channel: file == nil ? nil : TelegramChannel(),
                                                   lookups: assistantLookups)
        return workspace
    }
}
