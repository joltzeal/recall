import SwiftUI
import RecallContracts

struct PluginManagement: View {
    let model: Workbench
    let host: any PluginHosting
    let plugin: InstalledPlugin
    let back: () -> Void
    @Environment(\.credentialDesk) private var vault
    @AppStorage("recall.sites.preferred") private var preference = SiteLine.local
    @State private var draft: InstalledPlugin
    @State private var removing = false
    @State private var saving = false
    @State private var failure: String?

    init(model: Workbench, host: any PluginHosting, plugin: InstalledPlugin, back: @escaping () -> Void) {
        self.model = model
        self.host = host
        self.plugin = plugin
        self.back = back
        _draft = State(initialValue: plugin)
    }

    private var dirty: Bool {
        draft.server != plugin.server || draft.mediaServer != plugin.mediaServer || draft.grants != plugin.grants
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.readingGap) {
            HStack {
                IconButton("ArrowLeft", L10n.text("返回插件列表"), action: back)
                Text(plugin.manifest.displayName).font(ContentFont.heading)
                Text("v" + plugin.manifest.version).foregroundStyle(Palette.muted)
                Spacer()
                if plugin.enabled {
                    RecallButton(L10n.text("打开")) { model.openPlugin(plugin) }.buttonStyle(Pill()).disabled(dirty)
                }
            }
            SettingsGroup(L10n.text("使用状态")) {
                SettingToggle(L10n.text("启用插件"), statusHint, isOn: Binding(get: { plugin.enabled }, set: { enabled in
                    var copy = plugin
                    copy.enabled = enabled
                    save(copy)
                })).disabled(dirty)
                if plugin.manifest.hostPlugin == .sites {
                    SettingRow(L10n.text("打开方式"), L10n.text("首选地址为空时，使用另一条线路。")) {
                        RecallSelect(title: L10n.text("打开方式"), selection: $preference,
                                     options: [(.local, L10n.text("内网优先")), (.remote, L10n.text("公网优先"))], compact: true)
                    }
                }
            }
            if plugin.manifest.hostPlugin == .credentials {
                if plugin.enabled {
                    SettingsGroup(L10n.text("全局快捷键")) {
                        ShortcutSetting(L10n.text("打开凭据库"), .credentials)
                        ShortcutSetting(L10n.text("快速新建凭据"), .newCredential)
                    }
                    if let vault, vault.unlocked {
                        VaultAccess(desk: vault)
                    } else {
                        SettingRow(L10n.text("解锁方式"), L10n.text("解锁凭据库后，可在此修改 PIN 和 Touch ID。")) {
                            RecallButton(L10n.text("前往解锁")) { model.openPlugin(plugin) }.buttonStyle(Pill())
                        }
                    }
                }
            } else if plugin.manifest.hostPlugin == nil {
                serviceSettings
            }
            if let failure { Text(failure).foregroundStyle(Palette.warning) }
            if saving { RecallLoading(L10n.text("正在更新插件")).controlSize(.mini) }
            SettingRow(L10n.text("卸载插件"), plugin.id) {
                RecallButton(L10n.text("卸载…"), role: .destructive) { removing = true }.buttonStyle(Pill())
            }
        }
        .disabled(saving)
        .recallConfirmation(L10n.text("卸载 %@？", "\(plugin.manifest.displayName)"), isPresented: $removing) {
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("卸载"), role: .destructive) { save(nil) }
        } message: {
            Text(plugin.manifest.hostPlugin == nil
                 ? L10n.text("将移除本地插件包、配置、登录会话和缓存。")
                 : L10n.text("将停用并移除插件。工作台中的数据会保留，重新安装后可以继续使用。"))
        }
    }

    private var statusHint: String {
        switch plugin.manifest.hostPlugin {
        case .sites: L10n.text("停用后暂停所有站点检测。")
        case .credentials: L10n.text("停用后锁定凭据库并关闭快捷键和到期提醒。")
        case nil: L10n.text("更换服务或停用插件会清除登录会话和缓存。")
        }
    }

    @ViewBuilder private var serviceSettings: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            Text(L10n.text("服务地址")).font(ContentFont.heading)
            RecallTextField("https://vault.example.org", text: $draft.server)
            Text(L10n.text("自定义图片源（可选）")).foregroundStyle(Palette.secondary)
            RecallTextField("https://cdn.example.org", text: $draft.mediaServer)
        }
        if !plugin.manifest.optionalPermissions.isEmpty {
            VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                Text(L10n.text("可选权限")).font(ContentFont.heading)
                ForEach(plugin.manifest.optionalPermissions, id: \.self) { key in
                    RecallCheckbox(PluginManifest.permissionLabels[key] ?? key, isOn: Binding(
                        get: { draft.grants.contains(key) },
                        set: { enabled in
                            if enabled { draft.grants.insert(key) }
                            else { draft.grants.remove(key) }
                        }
                    ))
                }
            }
        }
        Text(L10n.text("必需权限 · ") + plugin.manifest.permissions.compactMap { PluginManifest.permissionLabels[$0] }.joined(separator: "、"))
            .font(ContentFont.caption).foregroundStyle(Palette.muted)
        HStack {
            Spacer()
            RecallButton(L10n.text("撤销更改")) { draft = plugin; failure = nil }.buttonStyle(Pill())
            RecallButton(L10n.text("保存设置")) { save(draft) }.buttonStyle(PrimaryButton()).recallShortcut(.submit)
        }.disabled(!dirty)
    }

    private func save(_ settings: InstalledPlugin?) {
        guard !saving else { return }
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                if let settings {
                    model.replacePlugin(plugin.id, with: try await host.update(settings))
                    model.notice = L10n.text("已保存插件设置")
                } else {
                    try await host.remove(plugin)
                    model.replacePlugin(plugin.id, with: nil)
                    back()
                    model.notice = L10n.text("已卸载 %@", "\(plugin.manifest.displayName)")
                }
            } catch {
                failure = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("更新失败，请重试。")
            }
        }
    }
}
