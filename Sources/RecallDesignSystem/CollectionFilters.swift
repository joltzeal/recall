import SwiftUI
import RecallContracts

enum CollectionFacet: String, CaseIterable, Codable, Sendable {
    case tag, folder, shape, rating, format, kind, size, dimensions, source, duration
    case project, time, batch, stack, duplicate, provider, xAuthor

    static let defaults: [Self] = [.tag, .folder, .shape, .rating, .format]
}

struct CollectionBounds: Codable, Hashable, Sendable {
    var minimum: Double?
    var maximum: Double?

    var isEmpty: Bool { minimum == nil && maximum == nil }

    func matches(_ number: Double?) -> Bool {
        guard !isEmpty else { return true }
        guard let number, number.isFinite, number >= 0 else { return false }
        return number >= (minimum ?? 0) && number <= (maximum ?? .infinity)
    }
}

struct CollectionFilters: Hashable, Sendable, Codable {
    enum Shape: String, CaseIterable, Codable, Sendable {
        case landscape, portrait, square, long, custom
    }

    enum Period: String, CaseIterable, Codable, Sendable {
        case today, week, month, previousMonth, custom
    }

    var tags: Set<String> = []
    var excludedTags: Set<String> = []
    var untagged = false
    var folder: String?
    var shape: Shape?
    var ratio = 1.0
    var rating: Int?
    var formats: Set<String> = []
    var kinds: Set<String> = []
    var size = CollectionBounds()
    var width = CollectionBounds()
    var height = CollectionBounds()
    var sources: Set<String> = []
    var xAuthors: Set<String>?
    var duration = CollectionBounds()
    var project: String?
    var period: Period?
    var firstDay: Date?
    var lastDay: Date?
    var batch: String?
    var stacked: Bool?
    var duplicates: Bool?
    var attributes: [String: Set<String>] = [:]

    var isEmpty: Bool { !CollectionFacet.allCases.contains(where: active) }

    func active(_ facet: CollectionFacet) -> Bool {
        switch facet {
        case .tag: untagged || !tags.isEmpty || !excludedTags.isEmpty
        case .folder: folder != nil
        case .shape: shape != nil
        case .rating: rating != nil
        case .format: !formats.isEmpty
        case .kind: !kinds.isEmpty
        case .size: !size.isEmpty
        case .dimensions: !width.isEmpty || !height.isEmpty
        case .source: !sources.isEmpty
        case .xAuthor: xAuthors?.isEmpty == false
        case .duration: !duration.isEmpty
        case .project: project != nil
        case .time: period != nil
        case .batch: batch != nil
        case .stack: stacked != nil
        case .duplicate: duplicates != nil
        case .provider: !attributes.isEmpty
        }
    }

    mutating func clear(_ facet: CollectionFacet) {
        switch facet {
        case .tag:
            tags.removeAll()
            excludedTags.removeAll()
            untagged = false
        case .folder:
            folder = nil
        case .shape:
            shape = nil
            ratio = 1
        case .rating: rating = nil
        case .format: formats.removeAll()
        case .kind: kinds.removeAll()
        case .size: size = CollectionBounds()
        case .dimensions:
            width = CollectionBounds()
            height = CollectionBounds()
        case .source: sources.removeAll()
        case .xAuthor: xAuthors = nil
        case .duration: duration = CollectionBounds()
        case .project: project = nil
        case .time:
            period = nil
            firstDay = nil
            lastDay = nil
        case .batch: batch = nil
        case .stack: stacked = nil
        case .duplicate: duplicates = nil
        case .provider: attributes.removeAll()
        }
    }

    mutating func toggleTag(_ tag: String, excluding: Bool) {
        let key = tag.lowercased()
        let selected = (excluding ? excludedTags : tags).contains { $0.lowercased() == key }
        untagged = false
        tags = tags.filter { $0.lowercased() != key }
        excludedTags = excludedTags.filter { $0.lowercased() != key }
        if !selected {
            if excluding { excludedTags.insert(tag) }
            else { tags.insert(tag) }
        }
    }

    func apply(_ rows: [WorkspaceRecord], all: [WorkspaceRecord]) -> [WorkspaceRecord] {
        apply(rows, all: all, now: Date(), calendar: .current)
    }

    func apply(_ rows: [WorkspaceRecord], all: [WorkspaceRecord], now: Date, calendar: Calendar) -> [WorkspaceRecord] {
        guard !rows.isEmpty, !isEmpty else { return rows }
        var repeated = Set<String>()
        if duplicates != nil {
            var seen = Set<String>()
            for row in all {
                if let key = row.duplicateKey, !seen.insert(key).inserted { repeated.insert(key) }
            }
        }
        let included = Set(tags.map { $0.lowercased() })
        let excluded = Set(excludedTags.map { $0.lowercased() })
        let dates = dateRange(now: now, calendar: calendar)
        let path = folder.map(Self.path)
        let descendantPrefix = path.map { $0 + "/" } ?? ""
        let projectID = project?.lowercased()
        return rows.filter { row in
            let fields = row.values
            if let path {
                let actual = Self.path(fields["collectionFolder"] ?? "")
                if actual != path && (path.isEmpty || !actual.hasPrefix(descendantPrefix)) { return false }
            }
            if let duplicates, repeated.contains(row.duplicateKey ?? "") != duplicates { return false }
            if let stacked, (fields["stackID"] ?? "").isEmpty == stacked { return false }
            if let projectID {
                let primary = (fields["projectID"] ?? "").lowercased()
                let matches = projectID.isEmpty ? primary.isEmpty && row.resourceLinks.isEmpty
                    : primary == projectID || row.resourceLinks.contains { $0.id.uuidString.lowercased() == projectID }
                if !matches { return false }
            }
            if let batch, (fields["batchID"] ?? "") != batch { return false }
            if !kinds.isEmpty && !kinds.contains(row.collectionKind.rawValue) { return false }
            if !formats.isEmpty && formats.isDisjoint(with: row.filterFormats) { return false }
            if !sources.isEmpty && !sources.contains(row.filterSource) { return false }
            if let xAuthors, !xAuthors.isEmpty, !xAuthors.contains(row.xAuthorHandle?.lowercased() ?? "") { return false }
            if let rating {
                let stars = Int(fields["rating"] ?? "") ?? 0
                if rating == 0 ? stars != 0 : stars < rating { return false }
            }
            if let dates {
                guard let date = row.filterDate, date >= dates.start, date < dates.end else { return false }
            }
            if !size.isEmpty && !size.matches(fields["assetSize"].flatMap(Double.init)) { return false }
            if !duration.isEmpty && !duration.matches(fields["assetDuration"].flatMap(Double.init)) { return false }
            if shape != nil || !width.isEmpty || !height.isEmpty {
                guard matchesDimensions(fields) else { return false }
            }
            for (key, choices) in attributes {
                guard let value = fields[key], choices.contains(value) else { return false }
            }
            if untagged || !included.isEmpty || !excluded.isEmpty {
                let names = Set(row.collectionTags.map { $0.lowercased() })
                guard !untagged || names.isEmpty, included.isSubset(of: names),
                      excluded.isDisjoint(with: names) else { return false }
            }
            return true
        }
    }

    static func path(_ input: String) -> String {
        input.split(separator: "/").joined(separator: "/")
    }

    private func matchesDimensions(_ fields: Values) -> Bool {
        let w = fields["assetWidth"].flatMap(Double.init)
        let h = fields["assetHeight"].flatMap(Double.init)
        guard width.matches(w), height.matches(h) else { return false }
        guard let shape else { return true }
        let aspect: Double
        if let w, let h, w > 0, h > 0 { aspect = w / h }
        else { aspect = Double(fields["previewAspect"] ?? "") ?? 0 }
        guard aspect.isFinite, aspect > 0 else { return false }
        switch shape {
        case .landscape: return aspect > 1
        case .portrait: return aspect < 1
        case .square: return aspect == 1
        case .long: return aspect >= 3 || aspect <= 1 / 3
        case .custom: return abs(aspect - ratio) <= ratio * 0.01
        }
    }

    private func dateRange(now: Date, calendar: Calendar) -> DateInterval? {
        guard let period else { return nil }
        let today = calendar.startOfDay(for: now)
        let start: Date?
        let end: Date?
        switch period {
        case .today, .week, .month:
            let offset = period == .today ? 0 : (period == .week ? -6 : -29)
            start = calendar.date(byAdding: .day, value: offset, to: today)
            end = calendar.date(byAdding: .day, value: 1, to: today)
        case .previousMonth:
            end = calendar.dateInterval(of: .month, for: now)?.start
            start = end.flatMap { calendar.date(byAdding: .month, value: -1, to: $0) }
        case .custom:
            start = calendar.startOfDay(for: firstDay ?? now)
            end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: lastDay ?? now))
        }
        guard let start, let end, end > start else { return DateInterval(start: today, duration: 0) }
        return DateInterval(start: start, end: end)
    }
}

extension WorkspaceRecord {
    // Saved filters predate localization. Display names are resolved in CollectionFilterStore.
    private enum LegacyFilter: String {
        case post = "X 推文", text = "本地文字", file = "本地文件"
    }

    var filterFormats: [String] {
        if let name = values["assetName"], collectionKind != .folder {
            let suffix = (name as NSString).pathExtension.uppercased()
            if !suffix.isEmpty { return [suffix] }
        }
        guard values["url"] != nil else { return [collectionKind.labelKey] }
        // Keep the broad URL filter alongside the formats actually present.
        guard let resource = webResource else { return ["URL"] }
        var result = ["URL", resource == .post ? LegacyFilter.post.rawValue : resource.rawValue]
        if ["github.com", "www.github.com"].contains(filterSource) { result.append("GitHub") }
        return result
    }

    var filterSource: String {
        if let host = values["url"].flatMap(URL.init(string:))?.host { return host.lowercased() }
        return values["assetName"] == nil ? LegacyFilter.text.rawValue : LegacyFilter.file.rawValue
    }

    var filterDate: Date? {
        if let seconds = values["batchDate"].flatMap(Double.init), seconds.isFinite,
           seconds >= Date.distantPast.timeIntervalSince1970, seconds <= Date.distantFuture.timeIntervalSince1970 {
            return Date(timeIntervalSince1970: seconds)
        }
        return updated
    }

    fileprivate var duplicateKey: String? {
        if let hash = values["assetHash"], !hash.isEmpty { return "hash:" + hash.lowercased() }
        if let link = values["url"], !link.isEmpty {
            return "url:" + (hasXCard ? CapturedLink.identity(link) : link)
        }
        return nil
    }
}
