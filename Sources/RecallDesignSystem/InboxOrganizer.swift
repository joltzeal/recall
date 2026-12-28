import SwiftUI
import RecallContracts

struct InboxOrganizer: View {
    let model: Workbench
    private var preferences = ListPreferences()
    @State private var selected = Set<RecordID>()
    @State private var project: UUID?
    @State private var failures = [RecordID: WorkspaceError]()
    @State private var saved = 0
    @State private var busy = false
    @State private var message: String?

    init(model: Workbench) {
        self.model = model
    }

    var body: some View {
        let candidates = preferences.inbox(model.rows, type: model.route.inboxType)
        let rows = candidates.filter { failures.isEmpty || failures[$0.id] != nil }
        let selection = rows.filter { selected.contains($0.id) }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Glyph("Inbox")
                Text(L10n.text("批量归类") + (model.route.inboxType.flatMap { model.workspace[$0]?.label } ?? ""))
                    .fontWeight(.medium)
                Text(L10n.text("已选 %@ / %@", "\(selection.count)", "\(rows.count)")).foregroundStyle(Palette.muted)
                Spacer()
                IconButton("X", L10n.text("关闭")) { model.sheet = nil }.recallShortcut(.cancel)
            }.padding(.horizontal, 16).frame(height: 54)
            Palette.divider.frame(height: 1)
            HStack(spacing: 10) {
                let all = !rows.isEmpty && selection.count == rows.count
                RecallButton(all ? L10n.text("取消全选") : L10n.text("全选")) {
                    selected = all ? [] : Set(rows.map(\.id))
                }.buttonStyle(FlatButton()).disabled(rows.isEmpty)
                Spacer()
                RecallSearchSelect(title: L10n.text("移入项目"), selection: $project,
                                   options: [(nil, L10n.text("选择项目"))] + model.projects.map { (Optional($0.id.key), $0.title) })
                    .frame(width: 260).lineLimit(1)
                if busy { RecallLoading(L10n.text("正在归类")).controlSize(.mini) }
                RecallButton(failures.isEmpty ? L10n.text("确认归类") : L10n.text("重试所选")) {
                    submit(selection)
                }.buttonStyle(PrimaryButton())
                    .disabled(selection.isEmpty || project == nil)
            }.padding(.horizontal, 16).frame(height: ControlMetrics.tabBar)
            if let message {
                Text(message).foregroundStyle(Palette.gold).padding(8)
            } else if !failures.isEmpty {
                Text(L10n.text("已归类 %@ 条，%@ 条失败。请核对仍在收集箱的记录。", "\(saved)", "\(failures.count)"))
                    .foregroundStyle(Palette.gold).padding(8)
            }
            if rows.isEmpty {
                EmptyState("Inbox", L10n.text("没有待归类的记录"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            choice(row)
                        }
                    }.padding(8)
                }
            }
        }.frame(width: 580, height: 410)
            .disabled(busy)
    }

    private func choice(_ row: WorkspaceRecord) -> some View {
        let checked = selected.contains(row.id)
        let owner = model.workspace[row.id.feature]
        return RecallButton {
            if !selected.insert(row.id).inserted { selected.remove(row.id) }
        } label: {
            HStack(spacing: 12) {
                RecallCheckmark(isOn: checked)
                Glyph(owner?.glyph ?? "FileText").foregroundStyle(Palette.nav)
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title).lineLimit(1)
                    if let error = failures[row.id] {
                        Text(error == .conflict ? L10n.text("记录已更新，重试时使用最新内容") : error.localizedDescription)
                            .font(ContentFont.caption).foregroundStyle(Palette.gold)
                    }
                }
                Spacer(minLength: 0)
                Text(owner?.label ?? "").foregroundStyle(Palette.muted).font(ContentFont.caption)
            }.padding(.horizontal, 10).frame(minHeight: 40).padding(.vertical, 3)
        }.buttonStyle(FlatButton(.fitted, selected: checked))
            .accessibilityValue(checked ? L10n.text("已选") : L10n.text("未选")).recallHelp(row.title)
    }

    private func submit(_ selection: [WorkspaceRecord]) {
        guard !busy, let project, !selection.isEmpty else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                failures = try await model.workspace.assignInbox(selection, to: project)
                saved += selection.count - failures.count
                selected = Set(failures.keys)
                model.refresh()
                if failures.isEmpty {
                    model.sheet = nil
                    model.notice = L10n.text("已归类 %@ 条", "\(saved)")
                }
            } catch {
                message = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("读取项目失败，请重试。")
            }
        }
    }
}
