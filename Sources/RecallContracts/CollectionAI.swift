import Foundation

/// Serializes requests and caches validated suggestions for this workspace.
public final class CollectionAI: @unchecked Sendable {
    public struct Settings: Codable, Equatable, Sendable {
        public var enabled = false
        // Older preferences had one switch for all collection features.
        private var webAccess: Bool? = true
        public var webEnabled: Bool {
            get { webAccess ?? enabled }
            set { webAccess = newValue }
        }
        public var sampleLimit = 3
        public var untaggedOnly = false
        public var includeMediaTitles = false
        private var groupSummaries: Bool?
        private var organization: FilingOptions?
        package var filing: FilingOptions {
            get { organization ?? FilingOptions() }
            set { organization = newValue }
        }
        private var fileAccess: Bool?
        public var smartFolders: Bool {
            get { groupSummaries ?? true }
            set { groupSummaries = newValue }
        }
        public var analyzeFiles: Bool {
            get { fileAccess ?? false }
            set { fileAccess = newValue }
        }

        public init() {}

        fileprivate var normalized: Self {
            var result = self
            result.webAccess = webEnabled
            result.sampleLimit = min(max(1, sampleLimit), 5)
            return result
        }
    }

    private let lock = NSLock()
    private static let settingsKey = "recall.collectionAI.settings"
    private let defaults: UserDefaults
    private var busy = false
    // Only validated tag suggestions are reusable. Keep this bounded and in memory.
    private var recent = [(prompt: String, tags: [String])]()

    public convenience init() { self.init(defaults: .standard) }

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public var enabled: Bool { settings.enabled }
    public var webEnabled: Bool { settings.webEnabled }

    public var settings: Settings {
        get { lock.withLock { readSettings() } }
        set {
            lock.withLock {
                guard let data = try? JSONEncoder().encode(newValue.normalized) else { return }
                defaults.set(data, forKey: Self.settingsKey)
                if !newValue.enabled { recent.removeAll() }
            }
        }
    }

    private func readSettings() -> Settings {
        guard let data = defaults.data(forKey: Self.settingsKey) else { return Settings() }
        guard let stored = try? JSONDecoder().decode(Settings.self, from: data) else {
            var fallback = Settings()
            fallback.webEnabled = false
            return fallback
        }
        return stored.normalized
    }

    public func generate(action: WritingAction, values: Values, using ai: any TextGeneration) async throws -> String {
        let request = try await action.prepare(values: values, includeReference: false)
        _ = try begin()
        defer { finish() }
        return try await request.generate(using: ai)
    }

    func generate(action: WritingAction, values: Values, using ai: any TextGeneration, web: Bool) async throws -> String {
        let request = try await action.prepare(values: values, includeReference: false)
        while try !beginGeneration(web: web) {
            try await Task.sleep(for: .milliseconds(100))
        }
        defer { finish() }
        return try await request.generate(using: ai)
    }

    private func beginGeneration(web: Bool) throws -> Bool {
        try lock.withLock {
            try Task.checkCancellation()
            let policy = readSettings()
            guard web ? policy.webEnabled : policy.analyzeFiles else { throw WorkspaceError.unavailable }
            guard !busy else { return false }
            busy = true
            return true
        }
    }

    public func cachedTags(for preview: CollectionAIPlan) -> [String]? {
        lock.withLock {
            guard preview.settings == readSettings() else { return nil }
            return recent.first { $0.prompt == preview.request.text }?.tags
        }
    }

    public func suggestTags(for preview: CollectionAIPlan, using ai: any TextGeneration) async throws -> [String] {
        if let cached = try begin(preview: preview) { return cached }
        var result: [String]?
        defer { finish(prompt: preview.request.text, tags: result) }
        let reply = try await preview.request.generate(using: ai)
        let tags = try CollectionAIPlan.parse(reply)
        try Task.checkCancellation()
        result = tags
        return tags
    }

    private func begin(preview: CollectionAIPlan? = nil) throws -> [String]? {
        try lock.withLock {
            try Task.checkCancellation()
            let current = readSettings()
            guard current.enabled else {
                throw WorkspaceError.invalid(L10n.text("请先在设置中开启收藏 AI。"))
            }
            if let preview {
                guard preview.settings == current else {
                    throw WorkspaceError.invalid(L10n.text("收藏 AI 设置已更改，请重新预览。"))
                }
                if let cached = recent.first(where: { $0.prompt == preview.request.text }) { return cached.tags }
            }
            guard !busy else { throw WorkspaceError.invalid(L10n.text("另一项收藏 AI 请求正在进行，请稍后再试。")) }
            busy = true
            return nil
        }
    }

    private func finish(prompt: String? = nil, tags: [String]? = nil) {
        lock.withLock {
            busy = false
            if let prompt, let tags, readSettings().enabled {
                if recent.count >= 8 { recent.removeFirst() }
                recent.append((prompt, tags))
            }
        }
    }
}
