import SwiftUI
import RecallContracts

struct RecordLinks: View {
    let model: Workbench
    let item: WorkspaceRecord
    let archive: any NoteArchive
    @State private var filter = ""
    @FocusState private var searching: Bool
    @State private var candidates = [WorkspaceRecord]()
    @State private var links = Set<RecordID>()
    @State private var busy = false
    @State private var loading = true
    @State private var failure: String?

    private var visible: [WorkspaceRecord] {
        let filtered = candidates.filter { filter.isEmpty || $0.title.localizedStandardContains(filter) }
        return filtered.filter { links.contains($0.id) } + filtered.filter { !links.contains($0.id) }
    }

    var body: some View {
        let rows = visible
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Glyph("Link2")
                Text(L10n.text("关联记录")).font(ContentFont.title).fixedSize()
                Text(item.title).foregroundStyle(Palette.muted).lineLimit(1).recallHelp(item.title)
                Spacer()
                IconButton("X", L10n.text("完成")) { model.sheet = nil }.recallShortcut(.cancel)
            }.panelHeader()
            RecallSearchField(L10n.text("搜索笔记、项目、待办和收藏"), text: $filter, focus: $searching)
                .padding(.horizontal, ControlMetrics.panelInset).padding(.top, ControlMetrics.contentTop)
            if let failure { Text(failure).foregroundStyle(Palette.gold).padding(6) }
            Group {
                if loading {
                    RecallLoading(L10n.text("正在读取关联记录"), delayed: true).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if failure == nil && rows.isEmpty {
                    if filter.isEmpty {
                        EmptyState("Link2", L10n.text("还没有可关联的记录"), hint: L10n.text("创建其他记录后，可以在这里建立关联。"))
                    } else {
                        EmptyState("Search", L10n.text("没有匹配的记录")) {
                            RecallButton(L10n.text("清空搜索")) { filter = ""; searching = true }
                        }
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { row in
                                let linked = links.contains(row.id)
                                HStack(spacing: 12) {
                                    RecallButton { model.open(row) } label: {
                                        HStack(spacing: 10) {
                                            if let feature = model.workspace[row.id.feature] {
                                                Glyph(feature.glyph).foregroundStyle(Palette.nav)
                                                Text(feature.label).foregroundStyle(Palette.muted).font(ContentFont.caption).fixedSize()
                                            }
                                            Text(row.title).lineLimit(1)
                                            Spacer(minLength: 0)
                                        }.frame(height: ControlMetrics.quickHeight).contentShape(Rectangle())
                                    }.buttonStyle(FlatButton()).recallHelp(L10n.text("打开记录 · ") + row.title)
                                    RecallButton(linked ? L10n.text("解除关联") : L10n.text("关联")) { change(row, enabled: !linked) }
                                        .buttonStyle(FlatButton()).fixedSize()
                                        .foregroundStyle(linked ? Palette.secondary : Palette.focus)
                                }.padding(.horizontal, 4)
                            }
                        }.padding(7)
                    }
                }
            }.frame(height: 290)
        }.disabled(busy).frame(width: 550).padding(.bottom, 8)
        .task {
            defer { loading = false }
            do {
                guard let board = model.workspace.feature(.board) else { throw WorkspaceError.unavailable }
                candidates = try await board.reader.list(query: "").filter { $0.id != item.id }
                links = try await archive.related(to: item.id)
            } catch { failure = L10n.text("读取关联失败，请重新打开。") }
        }
    }

    private func change(_ row: WorkspaceRecord, enabled: Bool) {
        guard !busy else { return }
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await archive.setLink(item.id, row.id, enabled: enabled)
                if enabled { links.insert(row.id) } else { links.remove(row.id) }
                model.refresh()
            } catch { failure = L10n.text("保存关联失败，请重试。") }
        }
    }
}
