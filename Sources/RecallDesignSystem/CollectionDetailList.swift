import SwiftUI
import RecallContracts

struct CollectionDetailList: View {
    let model: Workbench
    var selected: (() -> Void)?
    @State private var query = ""
    @State private var groups = [Group]()
    @State private var loading = true
    @State private var failed = false
    @FocusState private var focused: Bool

    private struct Request: Hashable {
        let text: String
        let generation: Int
    }

    private struct Group: Identifiable {
        let id: Date
        let rows: [WorkspaceRecord]

        var label: String {
            if id == .distantPast { return L10n.text("更早") }
            if Calendar.current.isDateInToday(id) { return L10n.text("今天") }
            if Calendar.current.isDateInYesterday(id) { return L10n.text("昨天") }
            return id.formatted(date: .abbreviated, time: .omitted)
        }
    }

    var body: some View {
        let request = Request(text: query.trimmingCharacters(in: .whitespacesAndNewlines),
                              generation: model.request.generation)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.text("收藏")).font(ContentFont.title)
                Text("\(groups.reduce(0) { $0 + $1.rows.count })").monospacedDigit().foregroundStyle(Palette.muted)
            }.padding(.horizontal, 6)
            RecallSearchField(L10n.text("搜索收藏"), text: $query, size: .compact, loading: loading, focus: $focused)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        if failed {
                            RecallButton(L10n.text("读取失败，重试")) { model.refresh() }.buttonStyle(Pill())
                        } else if groups.isEmpty && !loading {
                            Text(L10n.text("没有匹配的收藏")).foregroundStyle(Palette.muted)
                            if !query.isEmpty {
                                RecallButton(L10n.text("清空搜索")) { query = ""; focused = true }
                            }
                        }
                        ForEach(groups) { group in
                            Text(group.label).font(ContentFont.caption).foregroundStyle(Palette.muted)
                                .padding(.top, 10).padding(.horizontal, 6)
                            ForEach(group.rows) { row in
                                item(row).id(row.id)
                            }
                        }
                    }
                }
                .task(id: request) {
                    loading = true
                    failed = false
                    defer { if !Task.isCancelled { loading = false } }
                    do {
                        if !request.text.isEmpty { try await Task.sleep(for: .milliseconds(160)) }
                        let rows = try await model.workspace.collectionReader?.list(query: request.text) ?? []
                        try Task.checkCancellation()
                        let byDay = Dictionary(grouping: rows) { row in
                            row.filterDate.map { Calendar.current.startOfDay(for: $0) } ?? .distantPast
                        }
                        groups = byDay.keys.sorted(by: >).map { day in
                            Group(id: day, rows: CollectionSort.added.ordered(byDay[day] ?? []))
                        }
                        if request.text.isEmpty, let selected = model.route.detail {
                            proxy.scrollTo(selected, anchor: .center)
                        }
                    } catch {
                        if !Task.isCancelled { failed = true; groups = [] }
                    }
                }
            }
        }.padding(.horizontal, ControlMetrics.fieldInset).padding(.top, ControlMetrics.panelInset)
    }

    private func item(_ row: WorkspaceRecord) -> some View {
        let info = CollectionPresentation(row)
        return RecallButton {
            focused = false
            selected?()
            model.switchCollectionDetail(row.id)
        } label: {
            HStack(spacing: 9) {
                if info.thumbnail != nil {
                    CollectionCover(model: model, row: row, detail: true)
                        .frame(width: 38, height: 38).clipShape(RoundedRectangle(cornerRadius: 7))
                } else {
                    Glyph.mark(row.collectionKind.symbol, 16)
                        .frame(width: 38, height: 38)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: info.title).font(ContentFont.record)
                    Text(verbatim: info.source).font(ContentFont.caption).foregroundStyle(Palette.secondary)
                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                if !row.resourceProjects.isEmpty {
                    Glyph("Link2", 12).foregroundStyle(Palette.secondary).accessibilityLabel(L10n.text("已关联项目"))
                }
            }.padding(8)
        }.buttonStyle(FlatButton(.row, selected: row.id == model.route.detail)).recallHelp(info.title)
    }
}
