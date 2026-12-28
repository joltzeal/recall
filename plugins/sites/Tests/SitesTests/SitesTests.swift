import Foundation
import GRDB
import RecallContracts
import RecallPlatform
import RecallSites
import Testing

private func sampleSite() -> SiteRecord {
    var site = SiteRecord()
    site.name = "相册"
    site.local = "http://photos.local:2283"
    site.remote = "https://photos.example.com"
    return site
}

private func newService(_ storage: Storage) -> SiteService {
    SiteService(storage: storage, probe: { _ in SiteResponse(code: 200, milliseconds: 20) })
}

@Test func sitesRoundTripAndUngroup() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "workspace.sqlite")
    func start() throws -> SiteService {
        SiteService(storage: try Storage(file: url, migrations: []), probe: { url in
            SiteResponse(code: url.host == "photos.local" ? 200 : 502, milliseconds: 12)
        })
    }
    let service = try start()
    var environment = SiteEnvironment()
    environment.name = " 书房主机 "
    environment.note = "备份"
    let saved = try await service.save(environment)
    var site = SiteRecord()
    site.name = "家庭相册"
    site.local = "http://photos.local:2283"
    site.remote = "https://photos.example.com/照片"
    site.environment = saved.id
    let original = try await service.save(site)
    try await service.check(nil)
    let reopened = try start()
    let stored = try await reopened.snapshot()
    #expect(stored.environments.first?.name == "书房主机")
    let report = try #require(stored.reports.first)
    #expect(report.site == original)
    #expect(report.site.matches("相册", environmentName: saved.name))
    #expect(report.site.matches("书房", environmentName: saved.name))
    #expect(report.lines[.local]?.health == .online)
    #expect(report.lines[.remote]?.health == .failed)
    #expect(report.overall.availability == 0)
    try await reopened.remove(saved)
    let after = try await service.snapshot()
    #expect(after.environments.isEmpty)
    #expect(after.reports.first?.site.environment == nil)
    #expect(after.reports.first?.recent.count == 2)
    await #expect(throws: WorkspaceError.conflict) { try await service.save(original) }
}

@Test func siteEnvironmentNamesMovesAndRollback() async throws {
    let storage = try Storage(file: nil, migrations: [])
    let service = newService(storage)
    let initial = try await service.snapshot()
    #expect(initial.environments.isEmpty && initial.reports.isEmpty)
    var group = SiteEnvironment()
    group.name = "   "
    await #expect(throws: WorkspaceError.self) { try await service.save(group) }
    group.name = "自建节点 A"
    let first = try await service.save(group)
    var other = SiteEnvironment()
    other.name = " 自建节点 a "
    await #expect(throws: WorkspaceError.self) { try await service.save(other) }
    other.name = "自建节点 B"
    let second = try await service.save(other)
    var site = sampleSite()
    site.environment = first.id
    site = try await service.save(site)
    try await service.check(site.id)
    site.environment = second.id
    site.starred = true
    site = try await service.save(site)
    var edit = second
    edit.name = "动漫媒体库"
    edit.icon = "cloud"
    let renamed = try await service.save(edit)
    await #expect(throws: WorkspaceError.conflict) { try await service.remove(second) }
    let snapshot = try await service.snapshot()
    #expect(snapshot.environments == [first, renamed])
    #expect(snapshot.reports.first?.site == site)
    #expect(snapshot.reports.first?.recent.count == 2)
    try await storage.write { db in
        try db.execute(sql: """
            CREATE TRIGGER sites_abort BEFORE DELETE ON sites_environments
            BEGIN SELECT RAISE(ABORT, 'failure'); END
            """)
    }
    await #expect(throws: DatabaseError.self) { try await service.remove(renamed) }
    #expect(try await service.snapshot().reports.first?.site == site)
    try await service.remove(site)
    let count = try await storage.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sites_checks") }
    #expect(count == 0)
}

@Test func siteValidationAndChangedEndpoints() async throws {
    let service = newService(try Storage(file: nil, migrations: []))
    var site = sampleSite()
    site.local = ""
    for address in ["", "ftp://home.local", "file:///private", "http:///x", "https://a:b@example.org",
                    "https://bad name", "http://localhost:65536", "javascript:alert(0)"] {
        site.remote = address
        await #expect(throws: WorkspaceError.self) { try await service.save(site) }
    }
    site.remote = "https://example.org/文档?a=2#id"
    #expect(site.preferred(.local) == .remote)
    site.environment = UUID()
    await #expect(throws: WorkspaceError.self) { try await service.save(site) }
    site = try await service.save(sampleSite())
    try await service.check(nil)
    site.local = "http://[::1]:8090"
    site.remote = "bad"
    await #expect(throws: WorkspaceError.self) { try await service.save(site) }
    #expect(try await service.snapshot().reports.first?.recent.count == 2)
    site.remote = sampleSite().remote
    site = try await service.save(site)
    let report = try #require(try await service.snapshot().reports.first)
    #expect(report.lines[.local]?.health == .pending)
    #expect(report.lines[.remote]?.health == .online)
    #expect(report.recent.count == 1)
    site.monitored = false
    _ = try await service.save(site)
    try await service.check(nil)
    let paused = try #require(try await service.snapshot().reports.first)
    #expect(paused.overall.health == .paused)
    #expect(paused.recent.count == 1)
}

@Test func siteConcurrentEditHasOneWinner() async throws {
    let service = newService(try Storage(file: nil, migrations: []))
    let site = try await service.save(sampleSite())
    let results = try await withThrowingTaskGroup(of: Bool.self) { group in
        for name in ["新标题甲", "新标题乙"] {
            group.addTask {
                var copy = site
                copy.name = name
                do { _ = try await service.save(copy); return true }
                catch WorkspaceError.conflict { return false }
            }
        }
        return try await group.reduce(into: 0) { if $1 { $0 += 1 } }
    }
    #expect(results == 1)
    #expect(try await service.snapshot().reports.first?.site.revision == 2)
}

@Test func siteStatusChangesDataGapsAndExpiration() async throws {
    let storage = try Storage(file: nil, migrations: [])
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    func service(_ seconds: TimeInterval, _ response: SiteResponse) -> SiteService {
        SiteService(storage: storage, probe: { _ in response }, now: { start.addingTimeInterval(seconds) })
    }
    let ok = SiteResponse(code: 302, milliseconds: 500)
    let timeout = SiteResponse(failure: .timeout, milliseconds: 6000)
    var site = sampleSite()
    site.remote = ""
    _ = try await service(0, ok).save(site)
    try await service(0, ok).check(nil)
    try await service(60, SiteResponse(code: 200, milliseconds: 501)).check(nil)
    try await service(120, timeout).check(nil)
    try await service(180, timeout).check(nil)
    let snapshot = try await service(180, ok).snapshot()
    let report = try #require(snapshot.reports.first)
    #expect(report.overall.health == .failed)
    #expect(report.overall.latest?.since == start.addingTimeInterval(120))
    #expect(report.overall.availability == 0.5)
    #expect(report.overall.day.last == .some(.failed))
    #expect(snapshot.events.map(\.response.health) == [.failed, .slow])
    try await service(240, ok).check(nil)
    #expect(try await service(240, ok).snapshot().events.first?.response.health == .online)
    #expect(try await service(600, ok).snapshot().reports.first?.overall.health == .pending)
    try await service(600, ok).check(nil)
    let after = try #require(try await service(600, ok).snapshot().reports.first)
    #expect(after.overall.hour[58] == nil)
    #expect(after.overall.hour.compactMap { $0 }.count == 6)
    #expect(after.overall.availability == 4.0 / 6.0)
    #expect(try await service(88000, ok).snapshot().reports.first?.overall.availability == nil)
}

private actor SiteGate {
    private var waiters = [CheckedContinuation<Void, Never>]()
    var count: Int { waiters.count }

    func waitForPair() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(count == 2)
    }

    func probe(_ url: URL) async -> SiteResponse {
        await withCheckedContinuation { waiters.append($0) }
        return SiteResponse(code: 200, milliseconds: 10)
    }

    func release() {
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

@Test func siteStaleProbeAndCancellation() async throws {
    let gate = SiteGate()
    let service = SiteService(storage: try Storage(file: nil, migrations: []), probe: gate.probe)
    var site = try await service.save(sampleSite())
    #expect(await gate.count == 0)
    let loop = Task { await service.monitor() }
    try await gate.waitForPair()
    try await service.check(nil)
    #expect(await gate.count == 2)
    site.monitored = false
    site = try await service.save(site)
    await gate.release()
    loop.cancel()
    await loop.value
    #expect(try await service.snapshot().reports.first?.recent.isEmpty == true)
    site.monitored = true
    site = try await service.save(site)
    let task = Task { try await service.check(nil) }
    try await gate.waitForPair()
    site.local = "http://photos.local:4000"
    _ = try await service.save(site)
    await gate.release()
    try await task.value
    #expect(try await service.snapshot().reports.first?.recent.isEmpty == true)
}
