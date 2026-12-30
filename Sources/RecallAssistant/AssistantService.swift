import Foundation
import GRDB
import RecallContracts
import RecallPlatform

public actor AssistantService: BotServing {
    let store: AssistantStore
    let workspace: Workspace
    let channel: (any BotChannel)?
    let files: AssistantFiles
    let lookups: [CollaborationTool]
    var events: AsyncStream<BotEvent>.Continuation?
    private var timer: Task<Void, Never>?
    private var workers = [UUID: Task<Void, Never>]()
    private var pumping = false
    private var requested = false
    private var inspecting = false
    private var changed = false
    private var inspection: Date?
    var preferences = BotPreferences()
    private var poller: Task<Void, Never>?
    private var recipient: Int64?
    private var delivery: Task<Void, Never>?

    public init(storage: Storage, workspace: Workspace, channel: (any BotChannel)? = nil) {
        self.init(storage: storage, workspace: workspace, channel: channel, files: AssistantFiles())
    }

    /// Explicitly injected, statically compiled lookups. They receive only model arguments.
    public init(storage: Storage, workspace: Workspace, channel: (any BotChannel)? = nil,
                lookups: [CollaborationTool]) throws {
        var names = Set(AssistantFunction.allCases.map(\.rawValue))
        names.insert(ResourceReader.name)
        for tool in lookups {
            guard tool.kind == .lookup, names.insert(tool.name).inserted,
                  tool.name.wholeMatch(of: /[A-Za-z0-9_-]{1,64}/) != nil,
                  !tool.arguments.keys.contains(""), tool.required.isSubset(of: tool.arguments.keys) else {
                throw WorkspaceError.invalidRegistration(tool.name)
            }
        }
        self.init(storage: storage, workspace: workspace, channel: channel, files: AssistantFiles(), lookups: lookups)
    }

    init(storage: Storage, workspace: Workspace, channel: (any BotChannel)? = nil,
         files: AssistantFiles, lookups: [CollaborationTool] = []) {
        self.store = AssistantStore(storage: storage)
        self.workspace = workspace
        self.channel = channel
        self.files = files
        self.lookups = lookups
    }

    public func connect() async throws -> AsyncStream<BotEvent> {
        let snapshot = try await store.snapshot()
        let (stream, continuation) = AsyncStream.makeStream(of: BotEvent.self)
        events?.finish()
        events = continuation
        configure(snapshot.book.settings)
        kick()
        return stream
    }

    public func shutdown() {
        timer?.cancel()
        poller?.cancel()
        recipient = nil
        delivery?.cancel()
        for worker in workers.values { worker.cancel() }
        events?.finish()
        events = nil
    }

    public func snapshot() async throws -> BotSnapshot { try await store.snapshot() }
    public func history(job: UUID, query: String, before: UUID?) async throws -> [BotRun] {
        try await store.history(job: job, query: query, before: before)
    }

    func configure(_ value: BotPreferences, reset: Bool = false) {
        preferences = value
        inspection = value.inspectionEnabled ? Date() : nil
        if value.telegramChat != recipient || reset {
            poller?.cancel()
            delivery?.cancel()
            recipient = value.telegramChat
            if let chat = recipient, let channel {
                poller = Task { [weak self] in
                    while !Task.isCancelled {
                        do {
                            guard let self else { return }
                            try await self.poll(channel, chat: chat)
                        } catch {
                            if Task.isCancelled { return }
                            await self?.problem("Telegram 连接失败，稍后自动重试。")
                            try? await Task.sleep(for: .seconds(45))
                        }
                    }
                }
            }
        }
    }

    public func recordChanged(_ id: RecordID) {
        guard events != nil, preferences.inspectionEnabled else { return }
        changed = true
        if !inspecting {
            inspection = Date().addingTimeInterval(3)
            kick()
        }
    }

    public func perform(_ command: BotCommand) async throws {
        if case let .resolveTool(run, tool, action) = command {
            try await resolveTool(run: run, tool: tool, accepting: action)
        } else if case .save(var book, let token) = command {
            let current = try await store.storage.read { try AssistantStore.book($0) }
            guard current.revision == book.revision else { throw WorkspaceError.conflict }
            try AssistantStore.validate(book, now: .now, old: current)
            for job in book.jobs where !job.address.isEmpty && job.requiresConsent {
                guard workspace.provider(for: job.address) != nil else {
                    throw WorkspaceError.invalid(L10n.text("请输入支持的公开 HTTPS 网址。"))
                }
            }
            book.settings.connection = current.settings.connection
            if let chat = book.settings.telegramChat, token != nil || current.settings.telegramChat != chat {
                guard let token, let channel else { throw WorkspaceError.invalid(L10n.text("请填写 Telegram Bot Token。")) }
                if current.settings.telegramChat != nil {
                    for index in book.jobs.indices { book.jobs[index].telegram = false }
                }
                book.settings.connection = UUID()
                try await channel.configure(token: token, connection: book.settings.connection)
            }
            do {
                try await store.command(.save(book, token: token), now: .now)
            } catch {
                if book.settings.connection != current.settings.connection {
                    await channel?.disconnect(book.settings.connection)
                }
                throw error
            }
            if current.settings.telegramChat != nil && (book.settings.telegramChat == nil ||
                book.settings.connection != current.settings.connection) {
                await channel?.disconnect(current.settings.connection)
            }
        } else {
            try await store.command(command, now: .now)
        }
        switch command {
        case .cancel(let id): workers[id]?.cancel()
        case .save(_, let token):
            let snapshot = try await store.snapshot()
            for (id, worker) in workers where !snapshot.runs.contains(where: { $0.id == id && $0.active }) {
                worker.cancel()
            }
            if events != nil { configure(snapshot.book.settings, reset: token != nil) }
        case .inspect: inspection = Date()
        case .wake:
            _ = try await store.queueDue(.now)
            if inspection != nil { inspection = Date() }
        default: break
        }
        events?.yield(.changed)
        kick()
    }

    func kick() {
        guard events != nil else { return }
        requested = true
        timer?.cancel()
        guard !pumping else { return }
        pumping = true
        Task { await drain() }
    }

    private func drain() async {
        defer { pumping = false }
        while requested && events != nil {
            requested = false
            do {
                if try await store.queueDue(.now) { events?.yield(.changed) }
                while workers.count < 2, let work = try await store.claim(now: .now) {
                    events?.yield(.changed)
                    workers[work.run.id] = Task { await execute(work) }
                }
                if let inspection, inspection <= Date(), !inspecting {
                    inspecting = true
                    changed = false
                    self.inspection = nil
                    Task { await inspect() }
                }
                if delivery == nil {
                    let alerts = try await store.takeAlerts(now: .now)
                    if !alerts.isEmpty {
                        delivery = Task {
                            for (run, job) in alerts {
                                if Task.isCancelled { break }
                                await deliver(run, job: job)
                            }
                            delivery = nil
                            kick()
                        }
                    }
                }
                let next = try await store.nextWake()
                if let when = [next, inspection].compactMap({ $0 }).min() {
                    schedule(max(when.timeIntervalSinceNow, delivery == nil ? 0.3 : 2))
                }
            } catch {
                problem("助手无法更新本地队列，稍后自动重试。")
                schedule(30)
            }
        }
    }

    private func schedule(_ delay: Double) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(min(delay, 86400))) } catch { return }
            await self?.kick()
        }
    }

    func problem(_ message: String) { events?.yield(.problem(message)) }

    private final class StreamState {
        var text = ""
        var published: ContinuousClock.Instant?
        var activity: BotActivity?
    }

    // Keep provisional text out of storage. Each lease owns a separate stream.
    private var streams = [String: StreamState]()

    private func append(_ chunk: String, work: Assignment, steps: [BotStep]) {
        guard !Task.isCancelled, workers[work.run.id]?.isCancelled == false,
              let stream = streams[work.token], !chunk.isEmpty else { return }
        guard stream.text.utf8.count + chunk.utf8.count <= 65536 else { return }
        stream.text.append(chunk)
        let now = ContinuousClock.now
        if let last = stream.published, now - last < .milliseconds(48) { return }
        stream.published = now
        let reply = AssistantReply(stream.text, streaming: true, parseStatus: work.usesStatusMarkers)
        events?.yield(.progress(work.run.id, steps, reply.text))
    }

    func publish(_ activity: BotActivity, for work: Assignment) {
        guard let stream = streams[work.token], workers[work.run.id]?.isCancelled == false else { return }
        stream.activity = activity
        stream.text = ""
        stream.published = nil
        events?.yield(.progress(work.run.id, [.context, .generation, .tools], ""))
        events?.yield(.activity(work.run.id, activity))
    }

    func publishCommand(_ output: String, for work: Assignment, title: String) {
        guard let stream = streams[work.token], var activity = stream.activity,
              workers[work.run.id]?.isCancelled == false else { return }
        activity.output = title + "\n" + String(output.suffix(1800))
        events?.yield(.activity(work.run.id, activity))
    }

    private func execute(_ work: Assignment) async {
        defer {
            streams[work.token] = nil
            workers[work.run.id] = nil
            events?.yield(.changed)
            kick()
        }
        var result = work.run
        var fingerprint: String?
        var stop = false
        do {
            if work.run.toolCards.isEmpty {
                (fingerprint, stop) = try await generate(work, result: &result)
            } else {
                result.status = .question
                result.result = "上次运行中断，已新建的项目保留在执行记录中。请核对后继续。"
                result.hasToolAnswer = true
            }
        } catch is CancellationError {
            result.status = .cancelled
        } catch {
            result.status = .failed
            result.result = (error as? WorkspaceError)?.errorDescription ?? L10n.text("处理失败，请检查资料、网络和模型设置后重试。")
        }
        do {
            try await store.finish(work, result: result, fingerprint: fingerprint, stop: stop, now: .now)
        } catch { problem("执行结果未能保存，输入已保留。") }
    }

    private func generate(_ work: Assignment, result: inout BotRun) async throws -> (fingerprint: String?, stop: Bool) {
        var fingerprint: String?
        if work.run.automatic || !result.materials.isEmpty {
            result.steps = [.sources]
            events?.yield(.progress(result.id, [.sources], ""))
        }
        if work.run.automatic {
            guard work.job.authorized else { throw WorkspaceError.invalid(L10n.text("请在任务设置中授权后台运行。")) }
            result.materials = try await evidence(work.job)
            if work.job.schedule == .watch {
                let current = try AssistantDigest.materials(result.materials)
                if work.fingerprint == current {
                    result.status = .quiet
                    result.read = true
                    result.materials = []
                    return (nil, false)
                }
                fingerprint = current
            }
        }
        try Task.checkCancellation()
        for material in result.materials where !result.automatic {
            guard let id = material.record else { continue }
            guard let source = try await workspace.assistantSource(id),
                  source.title == material.title, source.text == material.text else {
                throw WorkspaceError.invalid(L10n.text("工作台资料已变化，请重新选择后发送。"))
            }
        }
        let contextSteps = (result.steps ?? []) + [.context]
        result.steps = contextSteps
        events?.yield(.progress(result.id, contextSteps, ""))
        guard var ai = workspace.ai else { throw WorkspaceError.unavailable }
        if let router = ai as? any ConversationModelRouting {
            ai = try router.conversationModel(id: work.run.modelID)
        }
        let steps = contextSteps + [.generation]
        result.steps = steps
        events?.yield(.progress(result.id, steps, ""))
        streams[work.token] = StreamState()
        let response = try await respond(using: ai, work: work, steps: steps, result: &result)
        streams[work.token] = nil
        try Task.checkCancellation()
        let reply = AssistantReply(response.answer, parseStatus: work.usesStatusMarkers)
        if !response.tools.isEmpty {
            result.steps = steps + [.tools]
            result.hasToolAnswer = !reply.text.isEmpty
            result.result = reply.text
            result.showTools(response.tools)
            if reply.question || result.pauseReason != nil { result.status = .question }
            result.important = result.important || reply.important || result.status == .question
            return (nil, false)
        }
        guard !reply.text.isEmpty else { throw WorkspaceError.invalid(L10n.text("助手只返回了状态，请重试。")) }
        result.status = reply.question ? .question : .done
        let stop = !work.job.stopWhen.isEmpty && reply.achieved && !reply.question
        result.important = reply.important || reply.question || stop
        result.result = reply.text
        return (fingerprint, stop)
    }

    private func respond(using ai: any TextGeneration, work: Assignment,
                         steps: [BotStep], result: inout BotRun) async throws -> (answer: String, tools: [BotTool]) {
        let stream: @Sendable (String) async -> Void = { [weak self] chunk in
            await self?.append(chunk, work: work, steps: steps)
        }
        guard work.run.executionMode != .chat, let model = ai as? any ToolCalling else {
            let request = try await ConversationContext.prepare(work, materials: result.materials)
            try await store.authorize(work, now: .now)
            if let model = ai as? any ConversationModel {
                let answer = try await model.chat(request, onChunk: stream)
                guard answer.utf8.count <= 65536 else { throw WorkspaceError.invalid(L10n.text("AI 返回的文本为空或过长，请重试。")) }
                return (answer, [])
            }
            return (try await request.generate(using: ai, onChunk: stream), [])
        }
        var runtime = AssistantRuntime(work: work, service: self)
        let pool = runtime.tools.processes
        do {
            let response = try await withTaskCancellationHandler {
                try await runtime.run(model: model, stream: stream)
            } onCancel: {
                Task { await pool.shutdown() }
            }
            await pool.shutdown()
            result.pauseReason = runtime.pauseReason
            return response
        } catch {
            await pool.shutdown()
            let receipts = runtime.items.filter { $0.state != .pending }
            if !receipts.isEmpty {
                result.tools = receipts
                result.steps = steps + [.tools]
                result.hasToolAnswer = true
                result.telegramConnection = nil
            }
            throw error
        }
    }

    private func evidence(_ job: BotJob) async throws -> [BotMaterial] {
        var materials = [BotMaterial]()
        for id in job.sources {
            guard let source = try await workspace.assistantSource(id) else {
                throw WorkspaceError.invalid(L10n.text("授权的资料已失效，请重新选择。"))
            }
            materials.append(BotMaterial(title: source.title, text: source.text, record: id))
        }
        if !job.address.isEmpty {
            try Task.checkCancellation()
            guard let url = URL(string: job.address), let provider = workspace.provider(for: job.address) else {
                throw WorkspaceError.invalid(L10n.text("网址不可用。"))
            }
            let source = try await provider.read(url)
            let body = [source.title, source.description, source.text].joined(separator: "\n")
            materials.append(BotMaterial(title: source.title, text: ContextManager.fit(body, bytes: 60000)))
        }
        return materials
    }

    private func inspect() async {
        defer {
            inspecting = false
            if preferences.inspectionEnabled {
                inspection = Date().addingTimeInterval(changed ? 3 : Double(preferences.interval) * 60)
            }
            kick()
        }
        do {
            if try await store.inspect(workspace: workspace, now: .now) { events?.yield(.changed) }
        } catch { problem("巡检失败，请检查工作台资料。") }
    }
}
