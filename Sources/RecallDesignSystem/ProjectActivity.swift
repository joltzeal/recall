import SwiftUI
import RecallContracts

struct ProjectActivity: View {
    let model: Workbench
    let project: WorkspaceRecord
    let resources: [WorkspaceRecord]
    let metrics: Metrics
    @State private var entries = [Entry]()
    @State private var loading = true
    @State private var failure = false
    @State private var more = false

    private struct Query: Hashable {
        let key: Workbench.Request
        let limit: Int
    }

    private struct Entry {
        let date: Date
        let symbol: String
        let text: String
        var record: RecordID?
    }

    var body: some View {
        let limit = model.route.activityLimit
        ScrollViewReader { proxy in
            ScrollView {
                timeline
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, metrics.inset)
                    .padding(.top, ControlMetrics.contentTop).padding(.bottom, ControlMetrics.readingBottom)
            }
            .task(id: entries.isEmpty) {
                guard !entries.isEmpty, let target = model.route.scroll else { return }
                await Task.yield()
                if !Task.isCancelled { proxy.scrollTo(target, anchor: .center) }
            }
        }
        .task(id: Query(key: model.request, limit: limit)) { await load(limit: limit) }
    }

    private var timeline: some View {
        let calendar = Calendar.current
        let days = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.date) }
        return VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
            HStack {
                Text(L10n.text("项目动态")).font(ContentFont.panelTitle).accessibilityAddTraits(.isHeader)
                if loading { RecallLoading(L10n.text("正在读取项目动态"), delayed: true).controlSize(.mini) }
                Spacer()
                RecallButton { model.sheet = .progress(project) } label: {
                    RecallLabel(L10n.text("记录进度"), symbol: "SquarePen")
                }.buttonStyle(Pill())
            }
            if failure {
                RecallButton(L10n.text("读取失败，重试")) { model.refresh() }.buttonStyle(Pill()).disabled(loading)
            } else if entries.isEmpty && !loading {
                EmptyState("History", L10n.text("还没有项目动态"))
            }
            ForEach(days.keys.sorted(by: >), id: \.self) { day in
                let rows = days[day] ?? []
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: ControlMetrics.inset) {
                        if calendar.isDateInToday(day) { Text(L10n.text("今天")) }
                        else if calendar.isDateInYesterday(day) { Text(L10n.text("昨天")) }
                        Text(day, format: .dateTime.year().month().day().weekday())
                            .font(ContentFont.caption).foregroundStyle(Palette.muted)
                        Palette.divider.frame(height: ControlMetrics.hairline)
                    }.font(ContentFont.heading).frame(height: ControlMetrics.height).accessibilityAddTraits(.isHeader)
                    ForEach(rows.indices, id: \.self) { index in
                        event(rows[index])
                    }
                }
            }
            if more {
                RecallButton(L10n.text("查看更多")) { model.route.activityLimit += 40 }.buttonStyle(Pill()).disabled(loading)
            }
        }
    }

    private func event(_ entry: Entry) -> some View {
        HStack(alignment: .top, spacing: ControlMetrics.fieldInset) {
            Text(entry.date, format: .dateTime.hour().minute()).font(ContentFont.caption)
                .monospacedDigit().foregroundStyle(Palette.muted)
                .frame(width: ControlMetrics.activityTimeWidth, height: ControlMetrics.height, alignment: .leading)
            Glyph.mark(entry.symbol, 15)
                .frame(width: ControlMetrics.height, height: ControlMetrics.height)
            if let id = entry.record {
                RecallButton {
                    model.route.scroll = id
                    model.open(id: id)
                } label: {
                    HStack(spacing: ControlMetrics.inset) {
                        Text(verbatim: entry.text).multilineTextAlignment(.leading).lineLimit(2)
                        Glyph("ChevronRight", 12).foregroundStyle(Palette.muted)
                    }
                }.buttonStyle(FlatButton()).recallHelp(entry.text).id(id)
            } else {
                Text(verbatim: entry.text).lineSpacing(3).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, ControlMetrics.inset)
                    .frame(minHeight: ControlMetrics.height, alignment: .leading)
            }
        }
        .padding(.vertical, ControlMetrics.fieldVertical)
    }

    private func load(limit: Int) async {
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let count = limit + 1
            var result = resources.prefix(count).compactMap { row -> Entry? in
                guard let date = row.updated else { return nil }
                let note = model.workspace[row.id.feature]?.layout == .notes
                return Entry(date: date, symbol: note ? "FileText" : row.collectionKind.symbol,
                             text: (note ? L10n.text("笔记更新　") : L10n.text("收藏更新　")) + row.title, record: row.id)
            }
            for layout in [FeatureLayout.projects, .tasks] {
                let reader = model.workspace.feature(layout)?.reader
                if let source = reader as? any BoardEventReading {
                    let changes = try await source.events(for: project.id.key, limit: count)
                    result += changes.map {
                        Entry(date: $0.date, symbol: layout == .projects ? "Box" : "CircleCheck",
                              text: $0.text)
                    }
                }
                if let progress = reader as? any ProgressReading {
                    let history = try await progress.history(for: project.id, limit: count)
                    result += history.map { change in
                        var lines = [String]()
                        if !change.last.isEmpty { lines.append(L10n.text("进度　") + change.last) }
                        if !change.next.isEmpty { lines.append(L10n.text("下一步　") + change.next) }
                        return Entry(date: change.recorded, symbol: "SquarePen",
                                     text: lines.isEmpty ? L10n.text("已清空进度和下一步") : lines.joined(separator: "\n"))
                    }
                }
            }
            try Task.checkCancellation()
            entries = Array(result.sorted { $0.date > $1.date }.prefix(limit))
            more = result.count > limit
            failure = false
        } catch { if !Task.isCancelled { failure = true } }
    }
}
