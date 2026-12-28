import SwiftUI
import RecallContracts

struct SiteEditor: View {
    let desk: SiteDesk
    let original: SiteRecord
    @State private var draft: SiteRecord
    @State private var addingEnvironment = false
    @State private var confirming = false
    @State private var busy = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    init(desk: SiteDesk, original: SiteRecord) {
        self.desk = desk
        self.original = original
        _draft = State(initialValue: original)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
            Text(original.revision == 0 ? L10n.text("添加站点") : L10n.text("编辑站点")).font(ContentFont.panelTitle)
            VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                Text(L10n.text("站点名称"))
                RecallTextField(L10n.text("站点名称"), text: $draft.name, prompt: Text(L10n.text("例如，家庭相册")))
            }
            HStack {
                RecallSelect(title: L10n.text("部署环境"), selection: $draft.environment, options: desk.choices,
                             showsLabel: true, placeholder: L10n.text("重新选择"))
                Spacer(minLength: 0)
                RecallButton(L10n.text("新建环境")) { addingEnvironment = true }.buttonStyle(Pill())
            }
            VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                Text(L10n.text("访问地址 · 至少填写一条线路"))
                RecallTextField(L10n.text("内网地址"), text: $draft.local, prompt: Text(L10n.text("内网地址   http://server.local:8080")))
                RecallTextField(L10n.text("公网地址"), text: $draft.remote, prompt: Text(L10n.text("公网地址   https://example.com")))
                if changedAddress {
                    Text(L10n.text("保存后，地址有变动的线路将重新累计监控记录。"))
                        .font(ContentFont.caption).foregroundStyle(Palette.gold)
                }
            }
            HStack {
                RecallToggle(L10n.text("可用性监控"), isOn: $draft.monitored)
                Spacer()
                Text(L10n.text("本机 HTTP(S) · 每 60 秒")).font(ContentFont.caption).foregroundStyle(Palette.muted)
            }
            if let failure { Text(failure).foregroundStyle(Palette.warning).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if original.revision != 0 {
                    RecallButton(L10n.text("删除站点")) { confirming = true }.foregroundStyle(Palette.warning)
                }
                Spacer()
                RecallButton(L10n.text("取消")) { dismiss() }.buttonStyle(Pill()).recallShortcut(.cancel)
                RecallSubmitButton(title: L10n.text("保存")) { commit(deleting: false) }
            }
        }
        .padding(ControlMetrics.fieldGroupInset)
        .frame(width: SiteTheme.editorWidth)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .recallSheet(isPresented: $addingEnvironment) {
            EnvironmentEditor(desk: desk, draft: SiteEnvironment()) { draft.environment = $0.id }
        }
        .recallConfirmation(L10n.text("删除「%@」？", "\(original.name)"), isPresented: $confirming) {
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("删除站点"), role: .destructive) { commit(deleting: true) }
        } message: { Text(L10n.text("站点的访问地址和监控历史会一并删除。")) }
    }

    private var changedAddress: Bool {
        SiteLine.allCases.contains { line in
            !original.address(line).isEmpty &&
                original.address(line) != draft.address(line).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private func commit(deleting: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if deleting {
                    try await desk.service.remove(original)
                    desk.selection = nil
                } else {
                    let saved = try await desk.service.save(draft)
                    if original.revision == 0 {
                        desk.show(.all)
                        desk.selection = saved.id
                    }
                }
                dismiss()
            } catch { failure = SiteDesk.message(error) }
        }
    }
}

struct EnvironmentManager: View {
    let desk: SiteDesk
    @State private var editing: SiteEnvironment?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
            HStack {
                Text(L10n.text("管理部署环境")).font(ContentFont.panelTitle)
                Spacer()
                IconButton("xmark", L10n.text("关闭"), size: 13) { dismiss() }.recallShortcut(.cancel)
            }
            if desk.environments.isEmpty {
                EmptyState("server.rack", L10n.text("还没有部署环境"))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: ControlMetrics.inset) {
                        ForEach(desk.environments) { item in
                            RecallButton { editing = item } label: {
                                HStack(spacing: ControlMetrics.fieldInset) {
                                    Glyph(item.icon)
                                    VStack(alignment: .leading, spacing: ControlMetrics.noteItemGap) {
                                        Text(verbatim: item.name).font(ContentFont.heading)
                                        if !item.note.isEmpty {
                                            Text(verbatim: item.note).font(ContentFont.caption).foregroundStyle(Palette.muted)
                                        }
                                    }.lineLimit(1)
                                    Spacer()
                                    Text(L10n.text("%@ 个站点", "\(desk.reports.filter { $0.site.environment == item.id }.count)"))
                                        .font(ContentFont.caption).foregroundStyle(Palette.muted)
                                    Glyph("pencil", 13)
                                }.padding(ControlMetrics.inset)
                            }.buttonStyle(FlatButton(.fitted))
                        }
                    }
                }
            }
            HStack {
                Spacer()
                RecallButton(L10n.text("新建环境")) { editing = SiteEnvironment() }.buttonStyle(PrimaryButton())
            }
        }
        .padding(ControlMetrics.fieldGroupInset)
        .frame(width: SiteTheme.editorWidth, height: ControlMetrics.formHeight)
        .recallSheet(item: $editing) { item in EnvironmentEditor(desk: desk, draft: item) }
    }
}

struct EnvironmentEditor: View {
    let desk: SiteDesk
    @State var draft: SiteEnvironment
    var saved: ((SiteEnvironment) -> Void)?
    @State private var confirming = false
    @State private var busy = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    private let icons = [("server.rack", L10n.text("服务器")), ("externaldrive", L10n.text("存储")), ("cloud", L10n.text("云")),
                         ("desktopcomputer", L10n.text("电脑")), ("network", L10n.text("网络")), ("house", L10n.text("家")),
                         ("building.2", L10n.text("办公")), ("cube", L10n.text("容器")), ("globe", L10n.text("互联网"))]

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
            Text(draft.revision == 0 ? L10n.text("新建环境") : L10n.text("编辑环境")).font(ContentFont.panelTitle)
            VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                Text(L10n.text("环境名称"))
                RecallTextField(L10n.text("环境名称"), text: $draft.name, prompt: Text(L10n.text("例如，书房小主机")))
            }
            HStack(spacing: ControlMetrics.labelSpacing) {
                ForEach(icons, id: \.0) { icon, name in
                    IconButton(icon, name, tint: Palette.ink, selected: draft.icon == icon) { draft.icon = icon }
                }
            }
            VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                Text(L10n.text("备注（可选）"))
                RecallTextField(L10n.text("备注"), text: $draft.note, prompt: Text(L10n.text("位置、用途或运行平台")))
            }
            if let failure { Text(failure).foregroundStyle(Palette.warning).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if draft.revision != 0 {
                    RecallButton(L10n.text("移除环境")) { confirming = true }.foregroundStyle(Palette.warning)
                }
                Spacer()
                RecallButton(L10n.text("取消")) { dismiss() }.buttonStyle(Pill()).recallShortcut(.cancel)
                RecallSubmitButton(title: L10n.text("保存")) { commit(removing: false) }
            }
        }
        .padding(ControlMetrics.fieldGroupInset)
        .frame(width: SiteTheme.editorWidth)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .recallConfirmation(L10n.text("移除环境？"), isPresented: $confirming) {
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("移除环境"), role: .destructive) { commit(removing: true) }
        } message: {
            let count = desk.reports.filter { $0.site.environment == draft.id }.count
            Text(L10n.text("其中的 %@ 个站点会移至「未分组」，保留地址和监控记录。", "\(count)"))
        }
    }

    private func commit(removing: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if removing { try await desk.service.remove(draft) }
                else {
                    let value = try await desk.service.save(draft)
                    saved?(value)
                }
                dismiss()
            } catch { failure = SiteDesk.message(error) }
        }
    }
}
