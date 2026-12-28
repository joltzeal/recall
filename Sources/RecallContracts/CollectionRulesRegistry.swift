import Foundation

/// Serialize edits across windows and registries backed by the same preferences.
public final class CollectionRuleRegistry: @unchecked Sendable {
    public struct Entry: Codable, Sendable, Equatable, Identifiable {
        public let id: UUID
        public fileprivate(set) var enabled: Bool
        public fileprivate(set) var version: Int
        public fileprivate(set) var rule: CollectionRule
        public fileprivate(set) var history: [CollectionRule]
    }

    private static let lock = NSLock()
    private static let key = "recall.collection.providers.v1"
    private let defaults: UserDefaults
    private var cachedData: Data?
    private var cached = [Entry]()

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private func read() throws -> [Entry] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        if cachedData == data { return cached }
        guard data.count <= 1_048_576, let entries = try? JSONDecoder().decode([Entry].self, from: data),
              entries.count <= 100, Set(entries.map(\.id)).count == entries.count,
              entries.allSatisfy({ $0.history.count <= 10 && $0.version > $0.history.count && $0.version < Int.max })
        else { throw WorkspaceError.invalid(L10n.text("收藏规则存档无效。")) }
        for entry in entries {
            try entry.rule.validate()
            for rule in entry.history { try rule.validate() }
        }
        cachedData = data
        cached = entries
        return entries
    }

    public func entries() throws -> [Entry] {
        try Self.lock.withLock { try read() }
    }

    private func write(_ entries: [Entry]) throws {
        let data = try JSONEncoder().encode(entries)
        guard entries.count <= 100, data.count <= 1_048_576 else {
            throw WorkspaceError.invalid(L10n.text("收藏规则已达容量上限，请先删除闲置规则。"))
        }
        defaults.set(data, forKey: Self.key)
        cachedData = data
        cached = entries
    }

    private func index(of entry: Entry, in entries: [Entry]) throws -> Int {
        guard let position = entries.firstIndex(of: entry) else { throw WorkspaceError.conflict }
        return position
    }

    /// Saving or restoring puts this version first. Only one enabled rule can own a card.
    @discardableResult
    public func save(_ rule: CollectionRule, replacing previous: Entry? = nil, enabled: Bool = true) throws -> Entry {
        try rule.validate()
        return try Self.lock.withLock {
            var entries = try read()
            var entry = Entry(id: UUID(), enabled: enabled, version: 1, rule: rule, history: [])
            if let previous {
                let position = try index(of: previous, in: entries)
                entry = entries.remove(at: position)
                entry.enabled = enabled
                if entry.rule != rule {
                    entry.history = Array(([entry.rule] + entry.history).prefix(10))
                    entry.version += 1
                    entry.rule = rule
                }
            }
            entries.insert(entry, at: 0)
            try write(entries)
            return entry
        }
    }

    public func remove(_ entry: Entry) throws {
        try Self.lock.withLock {
            var entries = try read()
            let position = try index(of: entry, in: entries)
            entries.remove(at: position)
            try write(entries)
        }
    }

    func apply(to values: inout Values) throws {
        let entries = try entries()
        for key in ["providerName", "providerCategory", "providerTags", "providerTitle", "providerSubtitle",
                    "providerAttributes", "providerID", "providerVersion"] { values[key] = nil }
        for key in values.keys where key.hasPrefix("provider.") { values[key] = nil }
        guard !entries.isEmpty else { return }
        let sample = CollectionRule.Sample(values)
        for entry in entries where entry.enabled {
            guard let result = entry.rule.preview(sample) else { continue }
            values.merge(result) { _, new in new }
            values["providerID"] = entry.id.uuidString
            values["providerVersion"] = String(entry.version)
            break
        }
    }
}
