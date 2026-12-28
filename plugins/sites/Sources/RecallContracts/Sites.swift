import Foundation

public enum SiteLine: String, Sendable, CaseIterable, Identifiable {
    case local, remote
    public var id: Self { self }
    public var title: String { self == .local ? L10n.text("内网") : L10n.text("公网") }
}

public struct SiteEnvironment: Sendable, Identifiable, Equatable {
    public let id: UUID
    public var revision = 0
    public var name = ""
    public var icon = "server.rack"
    public var note = ""

    public init(id: UUID = UUID()) { self.id = id }
}

public struct SiteRecord: Sendable, Identifiable, Equatable {
    public let id: UUID
    public var revision = 0
    public var name = ""
    public var environment: UUID?
    public var local = ""
    public var remote = ""
    public var starred = false
    public var monitored = true

    public init(id: UUID = UUID()) { self.id = id }

    public func address(_ line: SiteLine) -> String { line == .local ? local : remote }

    public func preferred(_ line: SiteLine) -> SiteLine {
        if !address(line).isEmpty { return line }
        return line == .local ? .remote : .local
    }

    public func matches(_ query: String, environmentName: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || [name, local, remote, environmentName].contains { $0.localizedStandardContains(term) }
    }
}

public enum SiteHealth: Int, CaseIterable, Sendable {
    case failed, slow, pending, online, paused

    public var title: String {
        switch self {
        case .failed: L10n.text("故障")
        case .slow: L10n.text("缓慢")
        case .pending: L10n.text("待检测")
        case .online: L10n.text("正常")
        case .paused: L10n.text("已暂停")
        }
    }
}

public struct SiteResponse: Sendable, Equatable {
    public enum Failure: String, Sendable {
        case timeout = "请求超时"
        case dns = "域名解析失败"
        case tls = "TLS 验证失败"
        case offline = "网络不可用"
        case blocked = "系统限制明文访问"
        case connection = "连接失败"
    }

    public let code: Int?
    public let milliseconds: Int
    public let failure: Failure?

    public init(code: Int, milliseconds: Int) {
        self.code = code
        self.milliseconds = milliseconds
        failure = nil
    }

    public init(failure: Failure, milliseconds: Int) {
        code = nil
        self.milliseconds = milliseconds
        self.failure = failure
    }

    public var health: SiteHealth {
        guard let code, (200..<400).contains(code) else { return .failed }
        return milliseconds > 500 ? .slow : .online
    }

    public var summary: String {
        if let failure { return failure.rawValue }
        if let code, health == .failed { return "HTTP \(code)" }
        return "\(milliseconds) ms"
    }
}

public struct SiteCheck: Sendable, Identifiable {
    public let id: Int64
    public let site: UUID
    public let line: SiteLine
    public let date: Date
    public let response: SiteResponse
    public let since: Date
    public let isEvent: Bool

    package init(id: Int64, site: UUID, line: SiteLine, date: Date, response: SiteResponse, since: Date, isEvent: Bool) {
        self.id = id
        self.site = site
        self.line = line
        self.date = date
        self.response = response
        self.since = since
        self.isEvent = isEvent
    }
}

public struct SiteHistory: Sendable {
    public let latest: SiteCheck?
    public let health: SiteHealth
    public let availability: Double?
    public let hour: [SiteHealth?]
    public let day: [SiteHealth?]
    public let latency: [Int?]

    package static func bucketDuration(day: Bool) -> TimeInterval {
        day ? 24 * 60 : 60
    }

    /// A site round is available when all its measured lines respond. Missing rounds remain gaps.
    package init(checks: [SiteCheck], monitored: Bool, now: Date, resumed: Date) {
        var hour = [SiteHealth?](repeating: nil, count: 60)
        var day = [SiteHealth?](repeating: nil, count: 60)
        var latency = [Int?](repeating: nil, count: 60)
        var failures = 0
        for check in checks {
            let age = max(0, now.timeIntervalSince(check.date))
            let status = check.response.health
            if status == .failed { failures += 1 }
            let slot = 59 - Int(age / Self.bucketDuration(day: true))
            if slot >= 0, status.rawValue < (day[slot]?.rawValue ?? Int.max) { day[slot] = status }
            let minute = 59 - Int(age / Self.bucketDuration(day: false))
            if minute >= 0 {
                if status.rawValue < (hour[minute]?.rawValue ?? Int.max) { hour[minute] = status }
                latency[minute] = check.response.code == nil ? nil : check.response.milliseconds
            }
        }
        self.hour = hour
        self.day = day
        self.latency = latency
        latest = checks.last
        availability = checks.isEmpty ? nil : Double(checks.count - failures) / Double(checks.count)
        if !monitored { health = .paused }
        else if let latest, latest.date >= resumed, now.timeIntervalSince(latest.date) < 120 {
            health = latest.response.health
        } else { health = .pending }
    }
}

public struct SiteReport: Identifiable, Sendable {
    public var id: UUID { site.id }
    public let site: SiteRecord
    public let lines: [SiteLine: SiteHistory]
    public let overall: SiteHistory
    public let recent: [SiteCheck]

    package init(site: SiteRecord, checks: [SiteCheck], now: Date, resumed: Date) {
        self.site = site
        self.recent = Array(checks.suffix(20).reversed())
        var lines = [SiteLine: SiteHistory]()
        for line in SiteLine.allCases where !site.address(line).isEmpty {
            lines[line] = SiteHistory(checks: checks.filter { $0.line == line }, monitored: site.monitored,
                                      now: now, resumed: resumed)
        }
        self.lines = lines
        var rounds = [SiteCheck]()
        for check in checks {
            if let last = rounds.last, last.date == check.date {
                if last.response.health.rawValue > check.response.health.rawValue { rounds[rounds.count - 1] = check }
            } else { rounds.append(check) }
        }
        overall = SiteHistory(checks: rounds, monitored: site.monitored, now: now, resumed: resumed)
    }
}

public struct SiteSnapshot: Sendable {
    public let environments: [SiteEnvironment]
    public let reports: [SiteReport]
    public let events: [SiteCheck]
    public let date: Date

    package init(environments: [SiteEnvironment], reports: [SiteReport], events: [SiteCheck], date: Date) {
        self.environments = environments
        self.reports = reports
        self.events = events
        self.date = date
    }
}

public protocol SiteServing: Sendable {
    func snapshot() async throws -> SiteSnapshot
    func save(_ environment: SiteEnvironment) async throws -> SiteEnvironment
    func save(_ site: SiteRecord) async throws -> SiteRecord
    func remove(_ environment: SiteEnvironment) async throws
    func remove(_ site: SiteRecord) async throws
    func check(_ site: UUID?) async throws
    func monitor() async
    func changes() async -> AsyncStream<String?>
}
