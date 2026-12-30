import Foundation

public struct BotProfile: Identifiable, Codable, Equatable, Sendable {
    public static let primary = UUID(uuid: (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,1))
    public let id: UUID
    public var name: String
    public var instructions = ""
    public var memory = ""

    public init(id: UUID = UUID(), name: String = "") {
        self.id = id
        self.name = name
    }
}

public enum BotSchedule: String, Codable, CaseIterable, Sendable {
    case manual = "随时追加", once = "一次", daily = "每天", weekdays = "工作日", weekly = "每周", interval = "按间隔", watch = "变化时"
}

public enum BotDelivery: String, Codable, CaseIterable, Sendable {
    case normal = "完成时", important = "重要发现", daily = "每日汇总", silent = "仅站内"
}

public enum Initiative: String, Codable, CaseIterable, Sendable {
    case quiet = "安静", normal = "正常", proactive = "主动", active = "积极"
}

public struct BotMaterial: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var text: String
    public var record: RecordID?
    public var kind: String?
    public init(title: String, text: String, record: RecordID? = nil) {
        self.id = UUID()
        self.title = title
        self.text = text
        self.record = record
    }
}

public struct BotJob: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var bot: UUID
    public var name: String
    public var goal = ""
    public var instruction = ""
    public var schedule = BotSchedule.manual
    public var first = Date().addingTimeInterval(3600)
    public var minutes = 30
    public var reminder = false
    public var paused = false
    public var delivery = BotDelivery.normal
    public var telegram = false
    public var sources = [RecordID]()
    public var address = ""
    public var stopWhen = ""
    public var temporary = false
    public var authorized = false

    public init(id: UUID = UUID(), bot: UUID = BotProfile.primary, name: String = "") {
        self.id = id
        self.bot = bot
        self.name = name
    }

    public var requiresConsent: Bool { schedule != .manual && !reminder }

    public func next(after date: Date, calendar: Calendar = .current) -> Date? {
        guard !paused else { return nil }
        switch schedule {
        case .manual: return nil
        case .once: return first > date ? first : nil
        case .interval, .watch:
            let seconds = Double(max(1, minutes)) * 60
            let steps = max(0, floor(date.timeIntervalSince(first) / seconds) + 1)
            return first.addingTimeInterval(steps * seconds)
        case .daily, .weekdays, .weekly:
            var parts = calendar.dateComponents([.hour, .minute], from: first)
            if schedule == .weekly { parts.weekday = calendar.component(.weekday, from: first) }
            var cursor = date
            for _ in 0..<4 {
                guard let next = calendar.nextDate(after: cursor, matching: parts, matchingPolicy: .nextTime) else { return nil }
                if schedule != .weekdays || (2...6).contains(calendar.component(.weekday, from: next)) { return next }
                cursor = next
            }
            return nil
        }
    }
}

public struct BotPreferences: Codable, Equatable, Sendable {
    public var initiative = Initiative.normal
    public var desktop = false
    public var telegramChat: Int64?
    public var connection = UUID()
    public var inspectTasks = false
    public var inspectProjects = false
    public var discover = false
    public var interval = 30
    public var startHour = 9
    public var endHour = 23
    public var dailyLimit = 3
    public var aiBudget = 10
    public var mutedUntil: Date?
    public init() {}
}

public struct BotBook: Codable, Equatable, Sendable {
    public var revision = 0
    public var bots = [BotProfile(id: BotProfile.primary, name: "Recall")]
    public var jobs = [BotJob(id: BotProfile.primary, name: L10n.text("与 Recall 对话"))]
    public var settings = BotPreferences()
    public var skills = [String: String]()
    public init() {
        jobs[0].first = .distantPast
        settings.connection = BotProfile.primary
    }
}

public enum BotStatus: String, Codable, Sendable {
    case queued = "排队中", running = "处理中", done = "已完成", failed = "执行失败"
    case cancelled = "已取消", question = "需要你", quiet = "没有变化"
}

public enum BotStep: String, Codable, Sendable {
    case sources, context, generation, storage, tools
}

public struct BotRun: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let job: UUID
    public var date: Date
    public var text: String
    public var materials: [BotMaterial]
    public var result = ""
    public var status = BotStatus.queued
    public var read = false
    public var automatic = false
    public var advisory = false
    public var remote = false
    public var messageOnly: Bool?
    package var localFolder: URL?
    package var folderIdentity: String?
    package var mode: BotMode?
    package var modelID: String?
    package var shareNames: Bool?
    package var shareText: Bool?
    package var hasToolAnswer: Bool?
    package var pauseReason: String?
    package var continuationContext: String?
    public var revision = 0
    public var finished: Date?
    public var notifyAt: Date?
    public var telegramMessage: Int64?
    public var telegramConnection: UUID?
    public var scheduledFor: Date?
    public var deliveryFailed = false
    public var retried: Bool?
    public var important = false
    public var steps: [BotStep]?
    public package(set) var tools: [BotTool]?

    public init(id: UUID = UUID(), job: UUID, text: String, materials: [BotMaterial] = [], date: Date = .now) {
        self.id = id
        self.job = job
        self.text = text
        self.materials = materials
        self.date = date
    }
    public var active: Bool { status == .queued || status == .running }
    public var needsMe: Bool { status == .failed || status == .question || deliveryFailed }
    public var unread: Bool { !read && !active && status != .quiet && status != .cancelled }
}

public struct BotSnapshot: Sendable {
    public var book = BotBook()
    public var next = [UUID: Date]()
    public var runs = [BotRun]()
    public init() {}
}

public enum BotCommand: Sendable {
    case save(BotBook, token: String?)
    case send(BotRun)
    case sendTemporary(BotRun)
    case resolveTool(run: UUID, tool: UUID, accepting: BotAction?)
    case runNow(UUID)
    case cancel(UUID)
    case retry(UUID)
    case redeliver(UUID)
    case read(UUID)
    case snooze(UUID, Date)
    case inspect
    case wake
}

public enum BotEvent: Sendable {
    case changed
    case activity(UUID, BotActivity)
    case progress(UUID, [BotStep], String)
    case alert(BotRun, BotJob)
    case problem(String)
}

public protocol BotServing: Sendable {
    func recordChanged(_ id: RecordID) async
    func connect() async throws -> AsyncStream<BotEvent>
    func snapshot() async throws -> BotSnapshot
    func history(job: UUID, query: String, before: UUID?) async throws -> [BotRun]
    func perform(_ command: BotCommand) async throws
    func shutdown() async
}

public struct BotUpdate: Sendable {
    public let number: Int64
    public let text: String?
    public let replyTo: Int64?
    public init(number: Int64, text: String?, replyTo: Int64? = nil) {
        self.number = number
        self.text = text
        self.replyTo = replyTo
    }
}

public protocol BotChannel: Sendable {
    func configure(token: String, connection: UUID) async throws
    func disconnect(_ connection: UUID) async
    func receive(connection: UUID, chat: Int64, offset: Int64) async throws -> [BotUpdate]
    func deliver(connection: UUID, chat: Int64, text: String) async throws -> Int64
}
