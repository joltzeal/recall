import SwiftUI
import RecallContracts

struct EnvironmentImport: View {
    let desk: VaultDesk
    @State private var projects = Set<UUID>()
    @State private var environment = ""
    @State private var group = ""
    @State private var text = ""
    @State private var plan: VaultImport?
    @State private var showing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                RecallButton(L10n.text("取消")) { desk.importing = false; desk.message = nil }.recallShortcut(.cancel)
                Spacer()
                Text(L10n.text("导入环境变量")).font(ContentFont.heading)
                Spacer()
                if plan != nil {
                    RecallButton(L10n.text("返回修改")) { plan = nil }
                    RecallButton(L10n.text("确认导入"), action: commit).buttonStyle(PrimaryButton())
                } else {
                    RecallButton(L10n.text("预览"), action: preview).buttonStyle(PrimaryButton()).disabled(text.isEmpty)
                }
            }
            VaultGrouping(desk: desk, projects: $projects, environment: $environment).disabled(plan != nil)
            RecallTextField(L10n.text("变量组名称，留空则每个新增变量单独保存"), text: $group)
            if let plan {
                Text(L10n.text("共 %@ 个变量。替换会更新同一凭据关联的全部项目。", "\(plan.rows.count)"))
                    .foregroundStyle(Palette.secondary)
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(plan.rows.indices, id: \.self) { index in
                            let row = plan.rows[index]
                            HStack {
                                Text(row.field.variable).lineLimit(1)
                                Spacer()
                                if row.matches.count > 1 {
                                    Text(L10n.text("多条同名")).foregroundStyle(Palette.gold)
                                } else if let item = desk.items.first(where: { row.matches.contains($0.id) }) {
                                    Text(L10n.text("已存在 · ") + item.name).lineLimit(1).foregroundStyle(Palette.gold)
                                }
                                Text(row.field.value.isEmpty ? L10n.text("空值") : "••••••••").foregroundStyle(Palette.muted)
                                RecallSelect(title: L10n.text("处理方式"), selection: Binding(get: { row.choice }, set: { choice in
                                    self.plan?.rows[index].choice = choice
                                }), options: row.choices.map { ($0, $0.localizedLabel) }).frame(width: 120)
                            }.padding(8).background(Palette.input, in: RoundedRectangle(cornerRadius: 6))
                        }
                    }
                }
            } else {
                HStack {
                    RecallButton(L10n.text("从剪贴板粘贴")) {
                        if let value = NSPasteboard.general.string(forType: .string) { text = value }
                    }.buttonStyle(Pill())
                    RecallButton(L10n.text("选择 .env 文件…")) {
                        do {
                            guard let data = try desk.pickFile(backup: false) else { return }
                            guard let value = String(data: data, encoding: .utf8) else {
                                throw WorkspaceError.invalid(L10n.text("请使用 UTF-8 文本。"))
                            }
                            text = value
                        } catch { desk.message = error.localizedDescription }
                    }.buttonStyle(Pill())
                    Spacer()
                    RecallButton(showing ? L10n.text("隐藏原文") : L10n.text("编辑原文")) { showing.toggle() }
                }
                if showing {
                    RecallTextArea(title: L10n.text("导入内容"), text: $text, code: true)
                } else {
                    Text(text.isEmpty ? L10n.text("支持 KEY=value、多行引号和注释") : L10n.text("已载入文本，预览时仅显示变量名"))
                        .foregroundStyle(Palette.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Palette.input, in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .padding(18)
        .onAppear {
            if let project = desk.project { projects.insert(project) }
            environment = desk.environment
        }
    }

    private func preview() {
        do {
            plan = VaultImport(fields: try VaultEnvironment.parse(text), items: desk.items,
                               projects: projects, environment: environment)
            showing = false
            desk.message = nil
        } catch { desk.message = error.localizedDescription }
    }

    private func commit() {
        do {
            guard let plan else { return }
            let entries = try plan.changes(in: desk.items, group: group)
            desk.save(entries) {
                desk.importing = false
                if let first = entries.first { desk.clearFiltersForSave(first) }
                desk.notice = L10n.text("已更新 %@ 条凭据", "\(entries.count)")
            }
        } catch { desk.message = error.localizedDescription }
    }
}

struct BackupImport: View {
    let desk: VaultDesk
    @State private var pin = ""
    @State private var backup: Data?
    @State private var additions: [Credential]?
    @State private var skipped = 0

    var body: some View {
        VStack(spacing: 15) {
            Text(L10n.text("从加密备份添加凭据")).font(ContentFont.panelTitle)
            if let additions {
                Text(L10n.text("可添加 %@ 条，跳过 %@ 条已存在的记录。", "\(additions.count)", "\(skipped)"))
                RecallButton(L10n.text("确认添加")) {
                    desk.save(additions) {
                        desk.restoring = false
                        desk.clearFilters()
                        desk.notice = L10n.text("已添加 %@ 条凭据", "\(additions.count)")
                    }
                }.buttonStyle(PrimaryButton()).disabled(additions.isEmpty)
            } else {
                RecallButton(backup == nil ? L10n.text("选择加密备份…") : L10n.text("重新选择备份…")) {
                    do { backup = try desk.pickFile(backup: true) }
                    catch { desk.message = error.localizedDescription }
                }.buttonStyle(Pill())
                RecallSecureField(L10n.text("备份时的 PIN"), text: $pin)
                RecallButton(L10n.text("验证备份")) {
                    guard let backup else { return }
                    desk.run {
                        let items = try await desk.vault.readBackup(backup, pin: pin)
                        try Task.checkCancellation()
                        pin = ""
                        let ids = Set(desk.items.map(\.id))
                        let fresh = items.filter { !ids.contains($0.id) }
                        additions = fresh
                        skipped = items.count - fresh.count
                    }
                }.buttonStyle(PrimaryButton()).disabled(backup == nil || pin.isEmpty)
            }
            RecallButton(L10n.text("取消")) { desk.restoring = false; desk.message = nil }.recallShortcut(.cancel)
        }.frame(width: 340)
    }
}
