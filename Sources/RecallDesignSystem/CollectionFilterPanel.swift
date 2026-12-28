import SwiftUI
import RecallContracts

private extension CollectionFilters.Shape {
    var title: String {
        switch self {
        case .landscape: L10n.text("横向")
        case .portrait: L10n.text("纵向")
        case .square: L10n.text("正方形")
        case .long: L10n.text("超长图（长边至少 3 倍）")
        case .custom: L10n.text("自定义宽高比")
        }
    }
}

private extension CollectionFilters.Period {
    var title: String {
        switch self {
        case .today: L10n.text("今天")
        case .week: L10n.text("最近 7 天")
        case .month: L10n.text("最近 30 天")
        case .previousMonth: L10n.text("上个月")
        case .custom: L10n.text("指定日期")
        }
    }
}

private extension CollectionBounds {
    func label(_ factor: Double = 1) -> String {
        let lower = minimum.map { ($0 / factor).formatted() } ?? ""
        let upper = maximum.map { ($0 / factor).formatted() } ?? ""
        if lower.isEmpty { return "≤ \(upper)" }
        return upper.isEmpty ? "≥ \(lower)" : "\(lower)–\(upper)"
    }
}

extension CollectionFilters {
    func summary(_ facet: CollectionFacet, projects: [WorkspaceRecord]) -> String {
        switch facet {
        case .tag:
            if untagged { return L10n.text("无标签") }
            return (tags.sorted().map { "#\($0)" } + excludedTags.sorted().map { L10n.text("排除 #%@", "\($0)") }).joined(separator: " ")
        case .folder: return folder == "" ? L10n.text("未归类") : folder ?? ""
        case .shape: return shape == .custom ? L10n.text("宽高比 %@", "\(ratio.formatted())") : shape?.title ?? ""
        case .rating: return rating == 0 ? L10n.text("未评分") : L10n.text("%@ 星及以上", "\(rating ?? 0)")
        case .format: return formats.sorted().map { L10n.text($0) }.joined(separator: ", ")
        case .kind: return kinds.sorted().compactMap { CollectionKind(rawValue: $0)?.label }.joined(separator: "、")
        case .size: return size.label(1_048_576) + " MiB"
        case .dimensions:
            return [width.isEmpty ? nil : L10n.text("宽 %@", "\(width.label())"), height.isEmpty ? nil : L10n.text("高 %@", "\(height.label())")]
                .compactMap { $0 }.joined(separator: " · ")
        case .source: return sources.sorted().map { L10n.text($0) }.joined(separator: ", ")
        case .xAuthor: return (xAuthors ?? []).sorted().joined(separator: "、")
        case .duration: return duration.label() + L10n.text(" 秒")
        case .project:
            if project == "" { return L10n.text("未关联项目") }
            return projects.first { $0.id.key.uuidString == project }?.title ?? L10n.text("项目已失效")
        case .time:
            if period == .custom, let firstDay, let lastDay {
                return DateInput.label(firstDay, components: .date) + " – " + DateInput.label(lastDay, components: .date)
            }
            return period?.title ?? ""
        case .batch: return batch == "" ? L10n.text("无批次") : L10n.text("批次 %@", "\((batch ?? "").prefix(6))")
        case .stack: return stacked == true ? L10n.text("已堆叠") : L10n.text("独立素材")
        case .duplicate: return duplicates == true ? L10n.text("重复素材") : L10n.text("无重复")
        case .provider:
            return attributes.keys.sorted().map { key in
                let name = key.hasPrefix("provider.") ? String(key.dropFirst(9)) : (key == "providerName" ? L10n.text("规则") : L10n.text("分类"))
                return name + " · " + (attributes[key] ?? []).sorted().joined(separator: "、")
            }.joined(separator: " ")
        }
    }
}

struct CollectionFilterPanel: View {
    let model: Workbench
    let facet: CollectionFacet
    @Binding var filters: CollectionFilters

    var body: some View {
        switch facet {
        case .shape:
            ShapePicker(filters: $filters)
        case .rating:
            VStack(spacing: 2) {
                ForEach((1...5).reversed(), id: \.self) { rating in
                    let title = rating == 5 ? L10n.text("5 星") : L10n.text("%@ 星及以上", "\(rating)")
                    PopoverChoice(title: title, selected: filters.rating == rating, stars: rating) {
                        filters.rating = rating
                    }
                }
                PopoverChoice(title: L10n.text("未评分"), selected: filters.rating == 0) { filters.rating = 0 }
            }
        case .time:
            TimePicker(filters: $filters)
        case .size:
            RangeInputs(title: L10n.text("文件大小 · MiB"), factor: 1_048_576, bounds: $filters.size)
        case .dimensions:
            RangeInputs(title: L10n.text("宽度 · 像素"), bounds: $filters.width)
            RangeInputs(title: L10n.text("高度 · 像素"), bounds: $filters.height)
        case .duration:
            RangeInputs(title: L10n.text("时长 · 秒"), bounds: $filters.duration)
        case .stack:
            VStack(spacing: 2) {
                PopoverChoice(title: L10n.text("已堆叠"), selected: filters.stacked == true) { filters.stacked = true }
                PopoverChoice(title: L10n.text("独立素材"), selected: filters.stacked == false) { filters.stacked = false }
            }
        case .duplicate:
            VStack(spacing: 2) {
                PopoverChoice(title: L10n.text("重复素材"), selected: filters.duplicates == true) { filters.duplicates = true }
                PopoverChoice(title: L10n.text("无重复"), selected: filters.duplicates == false) { filters.duplicates = false }
            }
        case .tag, .folder, .format, .kind, .source, .xAuthor, .project, .batch, .provider:
            CollectionFilterOptions(model: model, facet: facet, filters: $filters)
        }
    }
}

private struct ShapePicker: View {
    @Binding var filters: CollectionFilters
    @State private var width = "16"
    @State private var height = "9"

    var body: some View {
        VStack(spacing: 2) {
            ForEach(CollectionFilters.Shape.allCases.filter { $0 != .custom }, id: \.self) { shape in
                PopoverChoice(title: shape.title, selected: filters.shape == shape) { filters.shape = shape }
            }
        }
        Divider()
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.text("自定义宽高比")).font(ContentFont.caption).foregroundStyle(Palette.muted)
            HStack(spacing: 8) {
                PopoverField(placeholder: L10n.text("宽"), text: $width)
                Text("∶").foregroundStyle(Palette.muted)
                PopoverField(placeholder: L10n.text("高"), text: $height)
                RecallButton(L10n.text("应用")) { apply() }
                    .buttonStyle(Pill(selected: filters.shape == .custom && aspect == filters.ratio))
                    .disabled(aspect == nil)
            }.onSubmit { apply() }
        }
        .onAppear {
            if filters.shape == .custom {
                width = String(filters.ratio)
                height = "1"
            }
        }
    }

    private var aspect: Double? {
        guard let w = Double(width), let h = Double(height), w > 0, h > 0,
              (w / h).isFinite, w / h > 0 else { return nil }
        return w / h
    }

    private func apply() {
        guard let aspect else { return }
        var next = filters
        next.ratio = aspect
        next.shape = .custom
        filters = next
    }
}

private struct TimePicker: View {
    private enum Endpoint { case start, end }

    @Binding var filters: CollectionFilters
    @State private var editing: Endpoint?

    var body: some View {
        if editing == nil || filters.period != .custom {
            VStack(spacing: 2) {
                ForEach(CollectionFilters.Period.allCases, id: \.self) { period in
                    PopoverChoice(title: period.title, selected: filters.period == period) {
                        select(period)
                    }
                }
            }
        }
        if filters.period == .custom, let from = filters.firstDay, let to = filters.lastDay {
            HStack(spacing: 6) {
                dateButton(.start, date: from)
                Text(L10n.text("至")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                dateButton(.end, date: to)
            }
            if let editing {
                VStack(spacing: 6) {
                    if editing == .start {
                        RecallCalendar(title: L10n.text("开始日期"), selection: Binding(get: { from }, set: { filters.firstDay = $0 }),
                                       bounds: .through(to))
                    } else {
                        RecallCalendar(title: L10n.text("结束日期"), selection: Binding(get: { to }, set: { filters.lastDay = $0 }),
                                       bounds: .from(from))
                    }
                    RecallButton(L10n.text("完成")) { self.editing = nil }.buttonStyle(Pill())
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func dateButton(_ endpoint: Endpoint, date: Date) -> some View {
        RecallDateButton(title: endpoint == .start ? L10n.text("开始日期") : L10n.text("结束日期"),
                         value: DateInput.label(date, components: .date),
                         presented: Binding(get: { editing == endpoint },
                                            set: { editing = $0 ? endpoint : nil }),
                         compact: true)
    }

    private func select(_ period: CollectionFilters.Period) {
        editing = nil
        guard filters.period != period else { return }
        var next = filters
        next.clear(.time)
        next.period = period
        if period == .custom {
            let today = Calendar.current.startOfDay(for: Date())
            next.firstDay = today
            next.lastDay = today
        }
        filters = next
    }
}

private struct RangeInputs: View {
    let title: String
    var factor = 1.0
    @Binding var bounds: CollectionBounds
    @State private var lower = ""
    @State private var upper = ""

    var body: some View {
        let valid = parsed != nil
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(ContentFont.caption).foregroundStyle(Palette.muted)
            HStack(spacing: 8) {
                PopoverField(placeholder: L10n.text("最小"), text: $lower)
                Text("–").foregroundStyle(Palette.muted)
                PopoverField(placeholder: L10n.text("最大"), text: $upper)
                RecallButton(L10n.text("应用")) { apply() }.buttonStyle(Pill()).disabled(!valid)
            }.onSubmit { apply() }
            if !valid {
                Text(L10n.text("请输入有效的非负范围")).font(ContentFont.caption).foregroundStyle(Palette.warning)
            }
        }.onChange(of: bounds, initial: true) { _, value in
            lower = value.minimum.map { String($0 / factor) } ?? ""
            upper = value.maximum.map { String($0 / factor) } ?? ""
        }
    }

    private var parsed: CollectionBounds? {
        let minimum = Double(lower).map { $0 * factor }
        let maximum = Double(upper).map { $0 * factor }
        guard lower.isEmpty || minimum?.isFinite == true, upper.isEmpty || maximum?.isFinite == true,
              (minimum ?? 0) >= 0, (minimum ?? 0) <= (maximum ?? .infinity) else { return nil }
        return CollectionBounds(minimum: minimum, maximum: maximum)
    }

    private func apply() {
        if let parsed { bounds = parsed }
    }
}
