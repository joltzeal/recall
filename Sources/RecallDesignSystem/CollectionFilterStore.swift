import SwiftUI
import RecallContracts

@MainActor
final class CollectionFilterStore: ObservableObject {
    private let defaults: UserDefaults
    private static let key = "Recall.collection.filters.v1"
    private struct Saved: Codable {
        var pinned = CollectionFacet.defaults

        init() {}

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            // Retired facet identifiers must not invalidate the entire v1 library.
            let identifiers = try values.decode([String].self, forKey: .pinned)
            var seen = Set<CollectionFacet>()
            pinned = identifiers.compactMap(CollectionFacet.init(rawValue:)).filter { seen.insert($0).inserted }
        }
    }
    private var lastData: Data?
    @Published private var saved = Saved()
    var pinned: [CollectionFacet] { saved.pinned }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        refresh()
    }

    func refresh() {
        guard let data = defaults.data(forKey: Self.key), data != lastData,
              let value = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        lastData = data
        saved = value
    }

    private func update(_ edit: (inout Saved) -> Void) {
        refresh()
        var next = saved
        edit(&next)
        guard let data = try? JSONEncoder().encode(next) else { return }
        defaults.set(data, forKey: Self.key)
        lastData = data
        saved = next
    }

    func toggle(_ facet: CollectionFacet) {
        update {
            if let i = $0.pinned.firstIndex(of: facet) { $0.pinned.remove(at: i) }
            else { $0.pinned.append(facet) }
        }
    }

    func move(_ facet: CollectionFacet, by offset: Int) {
        update {
            guard let i = $0.pinned.firstIndex(of: facet), $0.pinned.indices.contains(i + offset) else { return }
            $0.pinned.swapAt(i, i + offset)
        }
    }

    func reset() { update { $0.pinned = CollectionFacet.defaults } }
}

struct CollectionFilterOption: Hashable, Sendable {
    var value: String
    var title: String
    var field: String = ""

    static func matching(_ query: String, in options: [Self]) async -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return options }
        var matches = [Self]()
        for option in options {
            if Task.isCancelled { return [] }
            if option.title.localizedCaseInsensitiveContains(term) { matches.append(option) }
        }
        return matches
    }

    // Build only the requested facet.
    static func options(_ facet: CollectionFacet, rows: [WorkspaceRecord], projects: [WorkspaceRecord]) async -> [Self] {
        switch facet {
        case .project:
            return [Self(value: "", title: L10n.text("未关联项目"))] + projects.map {
                Self(value: $0.id.key.uuidString, title: $0.title)
            }
        case .kind:
            return CollectionKind.allCases.map { Self(value: $0.rawValue, title: $0.label) }
        case .batch:
            var counts: [String: Int] = [:]
            var dates: [String: Date] = [:]
            for row in rows {
                if Task.isCancelled { return [] }
                guard let id = row.values["batchID"], !id.isEmpty else { continue }
                counts[id, default: 0] += 1
                if dates[id] == nil { dates[id] = row.filterDate }
            }
            let ordered = counts.keys.sorted {
                let a = dates[$0] ?? .distantPast
                let b = dates[$1] ?? .distantPast
                return a == b ? $0 < $1 : a > b
            }
            return [Self(value: "", title: L10n.text("无批次"))] + ordered.map { id in
                let date = dates[id]?.formatted(.dateTime.month().day().hour().minute()) ?? L10n.text("未知时间")
                return Self(value: id, title: L10n.text("%@ · %@ 项 · %@", "\(date)", "\(counts[id] ?? 0)", "\(id.prefix(6))"))
            }
        default: break
        }
        var terms: [String: String] = [:]
        var extra = Set<Self>()
        for row in rows {
            if Task.isCancelled { return [] }
            switch facet {
            case .tag:
                for name in row.collectionTags { terms[name.lowercased()] = name }
            case .format:
                for format in row.filterFormats { terms[format] = format }
            case .source:
                let source = row.filterSource
                terms[source] = source
            case .xAuthor:
                if let handle = row.xAuthorHandle {
                    let key = handle.lowercased()
                    let name = row.value("sourceTitle")
                    if terms[key] == nil { terms[key] = name.isEmpty ? handle : name + " " + handle }
                }
            case .folder:
                var path = ""
                for part in (row.values["collectionFolder"] ?? "").split(separator: "/") {
                    if !path.isEmpty { path += "/" }
                    path += part
                    terms[path] = path
                }
            case .provider:
                for (key, value) in row.values where !value.isEmpty {
                    let label: String
                    switch key {
                    case "providerName": label = L10n.text("规则")
                    case "providerCategory": label = L10n.text("分类")
                    default:
                        guard key.hasPrefix("provider.") else { continue }
                        label = String(key.dropFirst("provider.".count))
                    }
                    extra.insert(Self(value: value, title: "\(label) · \(value)", field: key))
                }
            default: return []
            }
        }
        if facet == .xAuthor {
            return terms.map { Self(value: $0.key, title: $0.value) }.sorted { $0.title < $1.title }
        }
        if facet == .format || facet == .source {
            return terms.keys.sorted().map { Self(value: $0, title: L10n.text($0)) }
        }
        var result = terms.values.map { Self(value: $0, title: $0) } + extra
        result.sort { $0.title < $1.title }
        if facet == .folder {
            return [Self(value: "", title: L10n.text("未归类"))] + result
        }
        return result
    }
}
