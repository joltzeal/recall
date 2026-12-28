import Foundation
import RecallContracts
import RecallPlatform

public actor SiteService: SiteServing {
    public typealias Probe = @Sendable (URL) async throws -> SiteResponse
    private let store: SiteStore
    private let probe: Probe
    private let now: @Sendable () -> Date
    private var observers = [UUID: AsyncStream<String?>.Continuation]()
    private var schedule: AsyncStream<UUID?>.Continuation?
    private var running = [UUID: Int]()
    private var monitorError: String?

    public init(storage: Storage, probe: @escaping Probe, now: @escaping @Sendable () -> Date = Date.init) {
        store = SiteStore(storage: storage)
        self.probe = probe
        self.now = now
    }

    public func changes() -> AsyncStream<String?> {
        let id = UUID()
        let (stream, observer) = AsyncStream.makeStream(of: String?.self, bufferingPolicy: .bufferingNewest(1))
        observers[id] = observer
        observer.onTermination = { [weak self] _ in Task { await self?.unsubscribe(id) } }
        observer.yield(monitorError)
        return stream
    }

    private func unsubscribe(_ id: UUID) { observers[id] = nil }

    private func notify() {
        for observer in observers.values { observer.yield(monitorError) }
    }

    public func snapshot() async throws -> SiteSnapshot { try await store.snapshot(now: now()) }

    public func save(_ environment: SiteEnvironment) async throws -> SiteEnvironment {
        let saved = try await store.save(environment)
        notify()
        return saved
    }

    public func save(_ site: SiteRecord) async throws -> SiteRecord {
        let saved = try await store.save(site, now: now())
        notify()
        if saved.needsCheck { schedule?.yield(saved.item.id) }
        return saved.item
    }

    public func remove(_ environment: SiteEnvironment) async throws {
        try await store.remove(environment)
        notify()
    }

    public func remove(_ site: SiteRecord) async throws {
        try await store.remove(site)
        notify()
    }

    /// The host owns one cancellable loop. With no enabled sites the stream waits for a save.
    public func monitor() async {
        guard !Task.isCancelled else { return }
        let (requests, continuation) = AsyncStream.makeStream(of: UUID?.self)
        schedule?.finish()
        schedule = continuation
        continuation.yield(nil)
        var timer: Task<Void, Never>?
        defer {
            timer?.cancel()
            continuation.finish()
        }
        for await id in requests {
            if Task.isCancelled { break }
            if id == nil { timer = nil }
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            do {
                let targets = try await store.targets(id)
                if targets.isEmpty && id == nil { continue }
                try await run(targets)
                monitorError = nil
            } catch {
                if Task.isCancelled { break }
                monitorError = L10n.text("监控记录读写失败，将在下一轮重试。")
            }
            notify()
            if timer == nil {
                timer = Task {
                    do { try await Task.sleep(until: deadline, tolerance: .milliseconds(250), clock: .continuous) }
                    catch { return }
                    continuation.yield(nil)
                }
            }
        }
    }

    public func check(_ site: UUID?) async throws {
        let targets = try await store.targets(site)
        try await run(targets)
        notify()
    }

    private func run(_ targets: [SiteRecord]) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, site) in targets.enumerated() {
                if index >= 4 { try await group.next() }
                try Task.checkCancellation()
                group.addTask { try await self.measure(site) }
            }
            try await group.waitForAll()
        }
    }

    private func measure(_ site: SiteRecord) async throws {
        guard running[site.id] != site.revision else { return }
        running[site.id] = site.revision
        defer { if running[site.id] == site.revision { running[site.id] = nil } }
        // A queued item might have been paused, edited or deleted during an earlier batch.
        guard try await store.targets(site.id).first == site else { return }
        try Task.checkCancellation()
        let responses = try await withThrowingTaskGroup(of: (SiteLine, SiteResponse).self) { group in
            for line in SiteLine.allCases {
                guard let url = SiteStore.url(site.address(line)) else { continue }
                group.addTask { [probe] in (line, try await probe(url)) }
            }
            var results = [SiteLine: SiteResponse]()
            for try await (line, response) in group { results[line] = response }
            return results
        }
        try Task.checkCancellation()
        try await store.append(responses, to: site, at: now())
    }
}
