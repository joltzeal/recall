import SwiftUI
import RecallContracts

struct CollectionFilterOptions: View {
    let model: Workbench
    let facet: CollectionFacet
    @Binding var filters: CollectionFilters
    @State private var options: [CollectionFilterOption]?
    @State private var excluding = false

    var body: some View {
        // Track the source snapshot, including edits that don't change the record count.
        let source = switch facet {
        case .project: model.projects
        case .kind: [WorkspaceRecord]()
        default: model.rows
        }
        VStack(spacing: 8) {
            if facet == .tag { tagControls }
            if let options {
                FilterResults(facet: facet, options: options, excluding: excluding, filters: $filters)
            }
        }
        .background {
            if options == nil { Color.clear.preference(key: LoadingActivity.self, value: L10n.text("正在读取筛选项")) }
        }
        .task(id: source) {
            let items = await CollectionFilterOption.options(facet, rows: source,
                                                             projects: facet == .project ? source : [])
            if !Task.isCancelled { options = items }
        }
    }

    private var tagControls: some View {
        HStack(spacing: 8) {
            RecallSegmentedControl(title: L10n.text("标签条件"), selection: $excluding, options: [
                (false, mode(L10n.text("同时包含"), count: filters.tags.count)),
                (true, mode(L10n.text("排除"), count: filters.excludedTags.count))
            ])
            RecallCheckbox(L10n.text("无标签"), isOn: Binding(get: { filters.untagged }, set: { value in
                var next = filters
                next.clear(.tag)
                next.untagged = value
                filters = next
            }))
            .fixedSize()
        }
        .font(ContentFont.caption)
    }

    private func mode(_ title: String, count: Int) -> String {
        count > 0 ? title + " " + String(count) : title
    }
}

private struct FilterResults: View {
    private struct Search: Equatable {
        let term: String
        let options: [CollectionFilterOption]
    }

    let facet: CollectionFacet
    let options: [CollectionFilterOption]
    let excluding: Bool
    @Binding var filters: CollectionFilters
    @State private var search = ""
    @State private var matches = [CollectionFilterOption]()
    @State private var matchedTerm = ""

    var body: some View {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = term.isEmpty ? options : matches
        VStack(spacing: 6) {
            if options.count > 7 || !search.isEmpty || (facet == .tag && !options.isEmpty) {
                PopoverField(placeholder: L10n.text("搜索%@", "\(facet.label)"), text: $search, search: true)
            }
            if items.isEmpty {
                if term.isEmpty {
                    PopoverEmpty(symbol: facet.symbol, message: L10n.text("暂无%@", "\(facet.label)"))
                } else if term == matchedTerm {
                    PopoverEmpty(symbol: "Search", message: L10n.text("没有匹配的%@", "\(facet.label)"))
                }
            } else {
                choices(items)
                    .id(term.isEmpty ? "" : matchedTerm)
                    .disabled(!term.isEmpty && matchedTerm != term)
            }
        }
        .preference(key: LoadingActivity.self, value: !term.isEmpty && term != matchedTerm ? L10n.text("正在搜索筛选项") : nil)
        .task(id: Search(term: term, options: options)) {
            guard !term.isEmpty else {
                matches = []
                matchedTerm = ""
                return
            }
            if options.count > 500 { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled else { return }
            let result = await CollectionFilterOption.matching(term, in: options)
            guard !Task.isCancelled else { return }
            matches = result
            matchedTerm = term
        }
    }

    private func choices(_ items: [CollectionFilterOption]) -> some View {
        let included = facet == .tag ? Set(filters.tags.map { $0.lowercased() }) : []
        let excluded = facet == .tag ? Set(filters.excludedTags.map { $0.lowercased() }) : []
        return PopoverList(count: items.count) {
            ForEach(items, id: \.self) { item in
                if facet == .tag {
                    let key = item.value.lowercased()
                    let selected = (excluding ? excluded : included).contains(key)
                    let opposite = (excluding ? included : excluded).contains(key)
                    PopoverChoice(title: item.title, selected: selected, symbol: "number",
                                  note: opposite ? (excluding ? L10n.text("已包含") : L10n.text("已排除")) : nil, multiple: true) {
                        filters.toggleTag(item.value, excluding: excluding)
                    }
                } else {
                    PopoverChoice(title: item.title, selected: selected(item),
                                  multiple: [.format, .kind, .source, .xAuthor, .provider].contains(facet)) { toggle(item) }
                }
            }
        }
    }

    private func selected(_ option: CollectionFilterOption) -> Bool {
        let key = option.value
        switch facet {
        case .format: return filters.formats.contains(key)
        case .kind: return filters.kinds.contains(key)
        case .folder: return filters.folder == key
        case .project: return filters.project == key
        case .source: return filters.sources.contains(key)
        case .xAuthor: return filters.xAuthors?.contains(key) == true
        case .batch: return filters.batch == key
        case .provider: return filters.attributes[option.field]?.contains(key) == true
        default: return false
        }
    }

    private func toggle(_ option: CollectionFilterOption) {
        let key = option.value
        switch facet {
        case .format: filters.formats.formSymmetricDifference([key])
        case .kind: filters.kinds.formSymmetricDifference([key])
        case .folder: filters.folder = filters.folder == key ? nil : key
        case .project: filters.project = filters.project == key ? nil : key
        case .source: filters.sources.formSymmetricDifference([key])
        case .xAuthor:
            let authors = (filters.xAuthors ?? []).symmetricDifference([key])
            filters.xAuthors = authors.isEmpty ? nil : authors
        case .batch: filters.batch = filters.batch == key ? nil : key
        case .provider:
            var values = filters.attributes[option.field] ?? []
            values.formSymmetricDifference([key])
            filters.attributes[option.field] = values.isEmpty ? nil : values
        default: break
        }
    }
}
