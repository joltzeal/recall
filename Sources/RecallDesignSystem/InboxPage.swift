import SwiftUI
import RecallContracts

extension Workbench {
    func fileInboxRecord(_ row: WorkspaceRecord, in project: UUID) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let failures = try await workspace.assignInbox([row], to: project)
            if let failure = failures[row.id] { throw failure }
            if let destination = projects.first(where: { $0.id.key == project }) {
                notice = L10n.text("已归类到「%@」", "\(destination.title)")
            } else {
                notice = L10n.text("已归类")
            }
            refresh()
        } catch {
            self.error = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("归类失败，请重试。")
        }
    }
}

extension WorkspaceRecord {
    func inboxSummary(_ layout: FeatureLayout) -> String {
        switch layout {
        case .tasks:
            let date = dayGroup(on: LocalDay.key()) == .overdue ? L10n.text("已逾期 · ") + day : dayLabel(day)
            return stage.localizedLabel + " · " + date
        case .notes:
            let preview = [value("summary"), value("insight"), subtitle].first { !$0.isEmpty && $0 != title }
            let text = preview ?? noteTags.prefix(3).map { "#" + $0 }.joined(separator: " ")
            return [noteKind.label, text].filter { !$0.isEmpty }.joined(separator: " · ")
        case .bookmarks:
            let url = values["url"].flatMap(URL.init(string:))
            let site = values["meta.site"] ?? url?.host
            var source = site ?? value("assetName")
            if source == title {
                source = url.flatMap { $0.path.count > 1 ? title + $0.path : nil } ?? ""
            }
            return [collectionKind.label, source].filter { !$0.isEmpty }.joined(separator: " · ")
        default:
            return subtitle
        }
    }
}

extension PageContent {
    var inboxPage: some View {
        let type = model.route.inboxType
        let ordered = preferences.inbox(rows, type: type)
        let counts = rows.reduce(into: [FeatureID: Int]()) { $0[$1.id.feature, default: 0] += 1 }
        let owners = [FeatureLayout.tasks, .notes, .bookmarks].compactMap(model.workspace.feature)
        let options = model.projects.map { (Optional($0.id.key), $0.title) }
        return VStack(spacing: 0) {
            quickEntry.padding(.top, ControlMetrics.contentTop)
            if rows.isEmpty {
                if model.error == nil { empty } else { Spacer() }
            } else {
                HStack(spacing: 4) {
                    inboxTab(L10n.text("全部"), rows.count, type: nil)
                    ForEach(owners) { owner in
                        inboxTab(owner.label, counts[owner.id] ?? 0, type: owner.id)
                    }
                    Spacer(minLength: 0)
                    RecallMenu(.compact) {
                        RecallMenuOptions(L10n.text("时间顺序"), selection: preferences.$oldestFirst) {
                            Text(L10n.text("最近更新优先")).tag(false)
                            Text(L10n.text("最早更新优先")).tag(true)
                        }
                        Divider()
                        RecallMenuToggle(L10n.text("按类型分组"), isOn: preferences.$groupByType)
                    } label: {
                        MenuTitle(title: preferences.oldestFirst ? L10n.text("最早更新") : L10n.text("最近更新"), symbol: "arrow.up.arrow.down")
                    }.fixedSize()
                }
                .padding(.leading, metrics.inset - ControlMetrics.tabInset)
                .padding(.trailing, metrics.inset)
                .frame(height: ControlMetrics.tabBar)
                .padding(.top, ControlMetrics.inset)
                if ordered.isEmpty {
                    EmptyState(feature.glyph, L10n.text("没有待归类的") + (type.flatMap { model.workspace[$0]?.label } ?? L10n.text("记录")),
                               size: .page) {
                        RecallButton(L10n.text("查看全部")) { selectInbox(nil) }
                    }
                } else {
                    recordScroll {
                        LazyVStack(spacing: 0) {
                            if preferences.groupByType && type == nil {
                                let sorted = Dictionary(grouping: ordered, by: \.id.feature)
                                ForEach(owners) { owner in
                                    if let items = sorted[owner.id] {
                                        heading(owner.label, count: "\(items.count)") { EmptyView() }
                                        ForEach(items) { row in inboxRow(row, options: options) }
                                    }
                                }
                            } else {
                                ForEach(ordered) { row in inboxRow(row, options: options) }
                            }
                        }
                        .padding(.bottom, ControlMetrics.sectionGap)
                    }.id(type)
                }
            }
        }
    }

    private func inboxTab(_ name: String, _ count: Int, type: FeatureID?) -> some View {
        RecallTab(title: "\(name)  \(count)", selected: model.route.inboxType == type) { selectInbox(type) }
            .monospacedDigit()
    }

    private func selectInbox(_ type: FeatureID?) {
        model.route.scroll = nil
        model.route.inboxType = type
    }

    private func inboxRow(_ row: WorkspaceRecord, options: [(UUID?, String)]) -> some View {
        let layout = model.workspace[row.id.feature]?.layout ?? .list
        let title = layout == .bookmarks ? row.webTitle : row.title
        let inset = ControlMetrics.inset
        return HStack(spacing: inset) {
            RecordLine(model: model, row: row, inset: inset, height: metrics.noteRow) { actions in
                ZStack(alignment: .leading) {
                    RecallButton { openRecord(row) } label: {
                        HStack(spacing: ControlMetrics.fieldInset) {
                            if layout == .tasks {
                                Color.clear.frame(width: 16)
                            } else {
                                Glyph.mark(layout == .bookmarks ? row.collectionKind.symbol : "FileText")
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: ControlMetrics.labelSpacing) {
                                    Text(title).font(ContentFont.heading)
                                    if row.pinned { Glyph("pin.fill", 11).foregroundStyle(Palette.gold) }
                                }
                                Text(row.inboxSummary(layout)).font(ContentFont.caption)
                                    .foregroundStyle(layout == .tasks && row.dayGroup(on: LocalDay.key()) == .overdue
                                                     ? Palette.warning : Palette.muted)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.lineLimit(1).frame(height: metrics.noteRow)
                            .padding(.leading, inset)
                            .padding(.trailing, inset + actions)
                    }.buttonStyle(FlatButton(.row)).recallHelp(title)
                        .recallContextMenu {
                            if layout == .notes {
                                RecallButton(L10n.text("转为待办…")) { model.proposeTask(row.title, project: row.projectID) }
                            }
                        }
                    if layout == .tasks {
                        TaskStageButton(model: model, task: row).padding(.leading, inset - 6)
                    }
                }
            }
            if options.isEmpty {
                timestamp(row)
            } else {
                InboxSuggestion(model: model, row: row) { timestamp(row) }
                InboxFiling(model: model, row: row, projects: options)
            }
        }
        .padding(.leading, metrics.rowMargin)
        .padding(.trailing, metrics.inset)
        .id(row.id)
    }
}

private struct InboxFiling: View {
    let model: Workbench
    let row: WorkspaceRecord
    let projects: [(UUID?, String)]
    @State private var filing: WorkspaceRecord?

    var body: some View {
        RecallButton { filing = row } label: {
            RecallLabel(L10n.text("归类"), symbol: "folder.badge.plus")
        }
        .buttonStyle(FlatButton(.compact)).font(ContentFont.caption).foregroundStyle(Palette.secondary)
        .fixedSize().disabled(model.busy).recallHelp(L10n.text("归类到项目"))
        .recallDropdown(item: $filing) { snapshot in
            RecallSearchOptions(title: L10n.text("项目"), current: nil, options: projects) { key in
                filing = nil
                if let key { Task { await model.fileInboxRecord(snapshot, in: key) } }
            }
            .padding(ControlMetrics.popoverInset).frame(width: ControlMetrics.popoverWidth)
        }
    }
}
