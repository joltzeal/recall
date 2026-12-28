import AppKit
import SwiftUI
import RecallContracts

struct CredentialsView: View {
    @Bindable var desk: VaultDesk
    let metrics: Metrics

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                IconButton("ArrowLeft", L10n.text("返回")) {
                    if metrics.narrow && desk.showingDetail { desk.showingDetail = false }
                    else { desk.back() }
                }.disabled(!desk.browsing)
                    .padding(.leading, -(ControlMetrics.height - 16) / 2)
                RecallLabel(L10n.text("凭据库"), symbol: "key", size: 16).font(ContentFont.title)
                if desk.unlocked {
                    Text(String(desk.items.count)).font(ContentFont.caption).monospacedDigit().foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 4).frame(height: ControlMetrics.titleBar).background(WindowDragArea())
                if desk.unlocked {
                    IconButton("lock", L10n.text("立即锁定"), action: desk.lock)
                    if desk.browsing {
                        RecallIconMenu(title: L10n.text("更多操作")) {
                            RecallButton(L10n.text("导入 ENV…")) { desk.importing = true }
                            RecallButton(L10n.text("导出加密备份…")) { desk.exportBackup() }
                            RecallButton(L10n.text("从备份添加凭据…")) { desk.restoring = true }
                        }
                        RecallButton(action: desk.newCredential) {
                            RecallLabel(L10n.text("新建凭据"), symbol: "Plus")
                        }.buttonStyle(PrimaryButton()).disabled(desk.busy)
                    }
                } else {
                    RecallButton(L10n.text("快速新建")) { desk.quickCreate(desk.project) }.buttonStyle(Pill()).disabled(desk.busy)
                }
            }.workspaceHeader(metrics)
            if let error = desk.message {
                Text(error).foregroundStyle(Palette.warning).padding(8).fixedSize(horizontal: false, vertical: true)
            }
            Group {
                if !desk.unlocked { VaultUnlock(desk: desk) }
                else if desk.importing { EnvironmentImport(desk: desk) }
                else if desk.restoring { BackupImport(desk: desk) }
                else { CredentialBrowser(desk: desk, metrics: metrics) }
            }
            .id(desk.reset)
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .disabled(desk.busy)
            .overlay { if desk.busy { RecallLoading(L10n.text("处理中")).padding(12).background(Palette.input, in: RoundedRectangle(cornerRadius: 9)) } }
        }
        .font(ContentFont.record).foregroundStyle(Palette.ink).background(Palette.surface)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct VaultUnlock: View {
    let desk: VaultDesk
    @State private var pin = ""
    @State private var confirm = ""
    @State private var backup: Data?
    @State private var enroll = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 14) {
            Glyph.mark("lock.shield", 34)
            if let exists = desk.exists {
                let creating = !exists && backup == nil
                Text(creating ? L10n.text("设置本地 PIN") : (exists ? L10n.text("解锁凭据库") : L10n.text("从加密备份恢复"))).font(ContentFont.section)
                if exists && desk.touchIDEnabled && desk.touchIDAvailable {
                    RecallButton {
                        desk.enter(pin: "", backup: nil, touchID: true)
                    } label: { HStack { Glyph("touchid", 18); Text(L10n.text("重试 Touch ID")) } }
                        .buttonStyle(Pill())
                }
                RecallSecureField(backup == nil ? L10n.text("4–8 位数字 PIN") : L10n.text("备份时的 PIN"), text: $pin)
                    .focused($focused)
                if creating {
                    RecallSecureField(L10n.text("再次输入 PIN"), text: $confirm)
                    if desk.touchIDAvailable {
                        RecallCheckbox(L10n.text("同时启用 Touch ID"), isOn: $enroll)
                    }
                    Text(L10n.text("PIN 用于本地解锁和恢复备份。")).foregroundStyle(Palette.muted)
                }
                RecallButton(creating ? L10n.text("创建凭据库") : (exists ? L10n.text("使用 PIN 解锁") : L10n.text("恢复"))) {
                    if creating && pin != confirm { desk.message = L10n.text("两次输入的 PIN 不一致。"); return }
                    desk.enter(pin: pin, backup: backup, enroll: creating && enroll)
                }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction).disabled(!VaultPIN.valid(pin))
                if !exists {
                    RecallButton(creating ? L10n.text("选择已有备份…") : L10n.text("返回创建")) {
                        do {
                            backup = creating ? try desk.pickFile(backup: true) : nil
                            pin = ""
                            confirm = ""
                            desk.message = nil
                        } catch { desk.message = error.localizedDescription }
                    }
                }
            } else if !desk.busy {
                RecallButton(L10n.text("重新读取")) { desk.present(project: desk.project) }
            }
        }.frame(width: 300)
            .onChange(of: desk.busy, initial: true) { if !desk.busy { focused = true } }
    }
}

struct VaultAccess: View {
    let desk: VaultDesk
    @State private var pin = ""
    @State private var confirm = ""
    @State private var touchID = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L10n.text("解锁方式")).font(ContentFont.section)
            RecallCheckbox(L10n.text("使用这台 Mac 的 Touch ID"), isOn: $touchID)
                .disabled(!desk.touchIDAvailable && !desk.touchIDEnabled)
            if !desk.touchIDAvailable {
                Text(L10n.text("Touch ID 当前不可用，可用 PIN 解锁。")).foregroundStyle(Palette.muted)
            }
            RecallSecureField(L10n.text("新 PIN，留空沿用当前 PIN"), text: $pin)
            if !pin.isEmpty {
                RecallSecureField(L10n.text("再次输入 4–8 位数字 PIN"), text: $confirm)
                Text(L10n.text("以前的备份仍使用当时的 PIN。")).foregroundStyle(Palette.muted)
            }
            HStack {
                Spacer()
                RecallButton(L10n.text("保存解锁方式")) {
                    if !pin.isEmpty && pin != confirm { desk.message = L10n.text("两次输入的 PIN 不一致。"); return }
                    desk.configure(pin: pin.isEmpty ? nil : pin, touchID: touchID)
                }.buttonStyle(PrimaryButton()).keyboardShortcut(.defaultAction)
                    .disabled(pin.isEmpty ? touchID == desk.touchIDEnabled : !VaultPIN.valid(pin))
            }
            if let message = desk.message { Text(message).foregroundStyle(Palette.warning) }
        }
        .disabled(desk.busy)
        .onAppear { touchID = desk.touchIDEnabled }
        .onChange(of: desk.busy) {
            if !desk.busy && desk.message == nil {
                pin = ""
                confirm = ""
            }
        }
    }
}

struct CredentialIcon: View {
    let kind: CredentialKind
    let size: CGFloat

    private var symbol: String {
        switch kind {
        case .api: "key"
        case .login: "person"
        case .token: "hexagon"
        case .database: "cylinder"
        case .environment: "Terminal"
        case .server: "server.rack"
        case .oauth: "Route"
        case .cloud: "Box"
        case .custom: "SquarePen"
        }
    }

    var body: some View {
        Glyph.mark(symbol, size / 2)
            .frame(width: size, height: size)
    }
}

private struct CredentialFilters: View {
    @Bindable var desk: VaultDesk
    let dismiss: () -> Void
    private enum Field: String {
        case project = "项目", environment = "环境", kind = "类型", status = "状态"
    }
    @State private var field: Field?

    var body: some View {
        RecallPopover(symbol: "Settings2", title: field?.localizedLabel ?? L10n.text("筛选凭据"),
                      back: field == nil ? nil : { field = nil }) {
            if field == nil { RecallButton(L10n.text("清除")) { desk.clearFilters() } }
            RecallButton(L10n.text("完成"), action: dismiss)
        } content: {
            switch field {
            case .project:
                options($desk.project, [(nil, L10n.text("全部项目"))] + desk.orderedProjects.map { (Optional($0), desk.projects[$0] ?? "") })
            case .environment:
                options($desk.environment, [("", L10n.text("全部环境"))] + desk.environments.map { ($0, $0) })
            case .kind:
                options($desk.kind, [(nil, L10n.text("全部类型"))] + CredentialKind.allCases.map { (Optional($0), $0.localizedLabel) })
            case .status:
                options($desk.filter, desk.filters.map { ($0, $0.localizedLabel) })
            case nil:
                row(.project, desk.project.flatMap { desk.projects[$0] } ?? L10n.text("全部项目"))
                row(.environment, desk.environment.isEmpty ? L10n.text("全部环境") : desk.environment)
                row(.kind, desk.kind?.localizedLabel ?? L10n.text("全部类型"))
                row(.status, desk.filter.localizedLabel)
            }
        }
    }

    private func row(_ key: Field, _ value: String) -> some View {
        HStack {
            Text(key.localizedLabel).foregroundStyle(Palette.muted)
            Spacer()
            DropdownButton(title: value, presented: Binding(
                get: { field == key }, set: { field = $0 ? key : nil }
            ))
            .accessibilityLabel(key.localizedLabel).accessibilityValue(value)
        }
    }

    private func options<Value: Hashable>(_ selection: Binding<Value>, _ items: [(Value, String)]) -> some View {
        RecallSearchOptions(title: field?.localizedLabel ?? "", current: selection.wrappedValue, options: items) { value in
            selection.wrappedValue = value
            field = nil
        }
    }
}

private struct CredentialBrowser: View {
    @Bindable var desk: VaultDesk
    let metrics: Metrics
    @FocusState private var focused: Bool
    @State private var batch = Set<UUID>()
    @State private var choosing = false
    @State private var filtering = false

    var body: some View {
        let rows = desk.visible
        let selected = rows.first { $0.id == desk.selected } ?? rows.first
        let detailOnly = metrics.narrow && (desk.editing != nil || (desk.showingDetail && selected != nil))
        HStack(spacing: 0) {
            if !detailOnly {
                index(rows, selected)
                    .frame(width: metrics.narrow ? nil : min(344, max(252, metrics.mainWidth * 0.34)))
                    .disabled(desk.editing != nil)
                if !metrics.narrow { Palette.divider.frame(width: 1) }
            }
            if !metrics.narrow || detailOnly {
                Group {
                    if let item = desk.editing {
                        CredentialEditor(desk: desk, item: item).id(item.id)
                    } else if let selected {
                        CredentialDetail(desk: desk, item: selected).id(selected.id)
                    } else {
                        EmptyState("key", desk.items.isEmpty ? L10n.text("创建第一条凭据") : L10n.text("没有匹配的凭据")) {
                            if desk.items.isEmpty { AddAction(title: L10n.text("新建凭据"), action: desk.newCredential) }
                            else { RecallButton(L10n.text("清除筛选")) { desk.clearFilters() } }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: rows.map(\.id)) { _, ids in
            batch.formIntersection(ids)
            if let id = desk.selected, !ids.contains(id) { desk.selected = nil }
        }
        .onChange(of: desk.busy || !desk.browsing || detailOnly, initial: true) { _, inactive in
            focused = !inactive
        }
        .onExitCommand {
            guard desk.browsing else { return }
            if detailOnly { desk.showingDetail = false }
            else { desk.back() }
        }
    }

    private func index(_ rows: [Credential], _ selected: Credential?) -> some View {
        VStack(spacing: 0) {
            RecallSearchField(L10n.text("搜索凭据、项目或变量"), text: $desk.search, focus: $focused)
                .recallSearchKeys { step in
                    move(step, rows)
                    return .handled
                } submit: {
                    if let selected { copy(selected) }
                }
                .padding(.horizontal, ControlMetrics.popoverInset).padding(.top, ControlMetrics.contentTop)
            HStack(spacing: 2) {
                ForEach(desk.filters.prefix(3), id: \.self) { option in
                    RecallTab(title: option.localizedLabel, selected: desk.filter == option) { desk.filter = option }
                }
                Spacer(minLength: 0)
                IconButton("Settings2", L10n.text("筛选凭据"), size: 15, tint: filtered ? Palette.focus : Palette.nav) {
                    filtering = true
                }.recallDropdown(isPresented: $filtering) {
                    CredentialFilters(desk: desk) { filtering = false }
                }
            }.padding(.horizontal, ControlMetrics.fieldInset).frame(height: ControlMetrics.tabBar)
            if filtered {
                RecallButton {
                    desk.clearFilters()
                } label: {
                    let labels = [desk.project.flatMap { desk.projects[$0] }, desk.kind?.localizedLabel, desk.environment,
                                  desk.filters.prefix(3).contains(desk.filter) ? nil : desk.filter.localizedLabel]
                    HStack {
                        Text(labels.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).lineLimit(1)
                        Glyph("X", 12)
                    }.foregroundStyle(Palette.focus)
                }.buttonStyle(FlatButton(.compact)).recallHelp(L10n.text("清除筛选"))
            }
            if let selected { list(rows, selected) }
            else if metrics.narrow {
                EmptyState("key", desk.items.isEmpty ? L10n.text("还没有凭据") : L10n.text("没有匹配的凭据"), size: .page) {
                    if desk.items.isEmpty { AddAction(title: L10n.text("新建凭据"), action: desk.newCredential) }
                    else { RecallButton(L10n.text("清除筛选")) { desk.clearFilters() } }
                }.frame(maxHeight: .infinity)
            } else { Spacer() }
            Palette.divider.frame(height: 1)
            footer(rows)
        }
    }

    private var filtered: Bool {
        desk.project != nil || desk.kind != nil || !desk.environment.isEmpty || !desk.filters.prefix(3).contains(desk.filter)
    }

    private func footer(_ rows: [Credential]) -> some View {
        HStack(spacing: 3) {
            if choosing {
                RecallButton(L10n.text("全选")) { batch = Set(rows.map(\.id)) }
                RecallButton(L10n.text("复制 ENV (%@)", "\(batch.count)")) {
                    let entries = rows.filter { batch.contains($0.id) }
                    let fields = entries.flatMap(\.fields).filter { !$0.variable.isEmpty }
                    do {
                        guard entries.allSatisfy({ $0.fields.contains { !$0.variable.isEmpty } }) else {
                            throw WorkspaceError.invalid(L10n.text("选中记录中有凭据尚未设置变量名。"))
                        }
                        desk.copy(try VaultEnvironment.block(fields), from: entries)
                    } catch { desk.message = error.localizedDescription }
                }.disabled(batch.isEmpty)
            } else {
                Text(L10n.text("%@ 条凭据", "\(rows.count)")).foregroundStyle(Palette.muted)
                Spacer(minLength: 0)
                if let project = desk.project {
                    RecallMenu(.compact) {
                        ForEach(desk.items.filter { !$0.projects.contains(project) }) { item in
                            RecallButton([item.name, item.environment].filter { !$0.isEmpty }.joined(separator: " · ")) {
                                desk.link(item, to: project)
                            }
                        }
                    } label: { Text(L10n.text("关联已有")) }
                } else {
                    RecallButton(L10n.text("导入 ENV")) { desk.importing = true }
                }
            }
            RecallButton(choosing ? L10n.text("完成") : L10n.text("多选")) { choosing.toggle(); batch = [] }
        }.font(ContentFont.caption).buttonStyle(FlatButton(.compact))
            .padding(.horizontal, 12).frame(height: 42)
    }

    private func list(_ rows: [Credential], _ selected: Credential) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(rows) { item in
                        HStack(spacing: 5) {
                            if choosing {
                                RecallCheckbox(L10n.text("选择"), isOn: Binding(get: { batch.contains(item.id) }, set: { enabled in
                                    if enabled { batch.insert(item.id) } else { batch.remove(item.id) }
                                }), showsLabel: false)
                            }
                            RecallButton {
                                desk.selected = item.id
                                desk.showingDetail = !choosing
                                focused = true
                            } label: {
                                HStack(spacing: 10) {
                                    CredentialIcon(kind: item.kind, size: 34)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.name).font(ContentFont.heading).lineLimit(1)
                                        let names = item.projects.compactMap { desk.projects[$0] }.sorted().joined(separator: "、")
                                        Text([names.isEmpty ? L10n.text("未关联项目") : names,
                                              item.environment.isEmpty ? item.kind.localizedLabel : item.environment].joined(separator: " · "))
                                            .font(ContentFont.caption).foregroundStyle(Palette.muted).lineLimit(1)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    if item.favorite { Glyph("star.fill", 13).foregroundStyle(Palette.gold) }
                                    if item.due(within: 7) { Glyph("clock", 12).foregroundStyle(Palette.gold) }
                                }.padding(.horizontal, 9).frame(height: metrics.noteRow)
                            }.buttonStyle(FlatButton(.row, selected: selected.id == item.id))
                        }.id(item.id)
                    }
                }.padding(.horizontal, 8)
            }
            .onChange(of: selected.id, initial: true) { scroll.scrollTo(selected.id) }
        }
    }

    private func copy(_ item: Credential) {
        guard let field = item.primary else { desk.message = L10n.text("这条凭据没有可复制的值。"); return }
        desk.copy(field.value, from: [item])
    }

    private func move(_ amount: Int, _ rows: [Credential]) {
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == desk.selected } ?? 0
        desk.selected = rows[max(0, min(rows.count - 1, index + amount))].id
    }
}
