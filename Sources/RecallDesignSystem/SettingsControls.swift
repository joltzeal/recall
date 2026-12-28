import SwiftUI
import RecallContracts

extension EnvironmentValues {
    @Entry package var loginItem: LoginItemSettings? = nil
    @Entry package var workspaceShortcutAvailable = true
    @Entry package var temporaryNoteShortcutAvailable = true
}

@MainActor @Observable
package final class LoginItemSettings {
    package enum Status { case disabled, enabled, requiresApproval, unavailable }

    private let read: () -> Status
    private let update: (Bool) throws -> Void
    let openSettings: () -> Void
    private(set) var status = Status.disabled
    private(set) var issue: String?

    package init(read: @escaping () -> Status, update: @escaping (Bool) throws -> Void,
                 openSettings: @escaping () -> Void) {
        self.read = read
        self.update = update
        self.openSettings = openSettings
    }

    func refresh() {
        status = read()
        issue = nil
    }

    func setEnabled(_ enabled: Bool) {
        refresh()
        if status == .requiresApproval && enabled {
            openSettings()
            return
        }
        guard status != .unavailable, enabled != (status == .enabled) else { return }
        let result = Result { try update(enabled) }
        refresh()
        guard status != .requiresApproval, enabled != (status == .enabled) else { return }
        switch result {
        case .success: issue = L10n.text("系统尚未应用更改，请检查 Recall 的登录项。")
        case .failure: issue = L10n.text("未能更改登录项，请在系统设置中检查 Recall。")
        }
    }
}

struct GeneralSettings: View {
    let model: Workbench
    @Environment(\.loginItem) private var loginItem
    @AppStorage(WorkspacePreferences.startupKey) private var startup = ""
    @AppStorage(WorkspacePreferences.sidebarTitleKey) private var sidebarTitle = ""
    @AppStorage(WorkspacePreferences.countsKey) private var counts = true
    @AppStorage(WorkspacePreferences.soundsKey) private var sounds = false

    @AppStorage(AppLanguage.preferenceKey) private var language = AppLanguage.system

    var body: some View {
        SettingsGroup(L10n.text("语言与更新")) {
            SettingRow(L10n.text("语言"), L10n.text("重新打开 Recall 后生效。")) {
                RecallSelect(title: L10n.text("语言"), selection: $language,
                             options: [(.system, L10n.text("跟随系统")), (.english, "English"), (.chinese, "简体中文")])
            }
            if let service = model.workspace.updates {
                UpdateSettings(service: service)
            } else {
                SettingRow(L10n.text("软件更新"), L10n.text("请使用配置了 GitHub 仓库的发行版。")) { EmptyView() }
            }
        }
        SettingsGroup(L10n.text("启动")) {
            if let loginItem {
                SettingToggle(L10n.text("开机自启"), L10n.text("登录 Mac 时自动启动 Recall。"), isOn: Binding(
                    get: { loginItem.status == .enabled }, set: loginItem.setEnabled
                ))
                .disabled(loginItem.status == .unavailable)
                .onAppear { loginItem.refresh() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    loginItem.refresh()
                }
                if loginItem.status == .unavailable {
                    SettingRow(L10n.text("登录项不可用"), L10n.text("请从已签名的 Recall.app 打开此设置。")) { EmptyView() }
                } else if loginItem.status == .requiresApproval || loginItem.issue != nil {
                    SettingRow(loginItem.issue ?? L10n.text("请在系统设置的登录项中允许 Recall。")) {
                        RecallButton(L10n.text("打开登录项…"), action: loginItem.openSettings).buttonStyle(Pill())
                    }
                }
            }
            let automatic = !model.workspace.features.contains { $0.id.value == startup }
            SettingRow(L10n.text("打开 Recall 时"), automatic ? L10n.text("打开第一个置顶项目，没有置顶时进入看板。") : L10n.text("下次启动时直接进入所选页面。")) {
                RecallSelect(title: L10n.text("启动页面"), selection: Binding(
                    get: { automatic ? "" : startup }, set: { startup = $0 }
                ), options: [("", L10n.text("优先置顶项目"))] + model.workspace.features.map { ($0.id.value, $0.label) })
            }
        }
        SettingsGroup(L10n.text("侧栏")) {
            SettingRow(L10n.text("工作台名称"), L10n.text("最多 5 个字符，留空显示「工作台」。")) {
                RecallTextField(L10n.text("工作台"), text: Binding(
                    get: { sidebarTitle }, set: { sidebarTitle = String($0.prefix(5)) }
                )).frame(width: ControlMetrics.sidebarNameWidth)
            }
            SettingToggle(L10n.text("显示待处理数量"), L10n.text("在今天和收集箱旁显示记录数。"), isOn: $counts)
        }
        SettingsGroup(L10n.text("交互反馈")) {
            SettingToggle(L10n.text("操作音效"), L10n.text("完成待办、番茄钟结束或恢复记录时播放轻提示音。倒计时使用系统通知音。"), isOn: $sounds)
            SettingRow(L10n.text("试听")) { RecallSoundSamples(play: model.previewSound) }
        }.id(SettingsPage.Anchor.feedback)
        let chat = model.workspace.ai?.modelSetting
        let decision = model.workspace.decision?.decisionModelSetting
        if chat != nil || decision != nil {
            SettingsGroup(L10n.text("AI 模型 · Magpie")) {
                if let chat { ModelField(setting: chat) }
                if let decision { ModelField(setting: decision) }
            }.id(SettingsPage.Anchor.models)
            Text(L10n.text("在 Magpie 管理服务商和密钥。可从列表选择或填写模型 ID，留空使用默认值。"))
                .font(ContentFont.caption).foregroundStyle(Palette.muted)
        }
        if model.workspace.knowledge != nil {
            SettingsGroup(L10n.text("知识库")) {
                SettingRow(L10n.text("本地资料"), L10n.text("检索资料、查看关联或管理记忆和文件。")) {
                    RecallButton(L10n.text("管理资料…")) { model.sheet = .knowledge }.buttonStyle(Pill())
                }
            }.id(SettingsPage.Anchor.knowledge)
        }
    }
}

private struct ModelField: View {
    let setting: ModelSetting
    @AppStorage private var modelName: String
    @State private var choosing = false

    init(setting: ModelSetting) {
        self.setting = setting
        _modelName = AppStorage(wrappedValue: setting.defaultValue, setting.key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(setting.label)
                Spacer()
                RecallButton(L10n.text("恢复默认")) { modelName = setting.defaultValue }
                    .buttonStyle(FlatButton(.compact)).disabled(modelName == setting.defaultValue)
            }
            HStack {
                RecallTextField(setting.defaultValue, text: $modelName).accessibilityLabel(setting.label)
                if let models = setting.models {
                    DropdownButton(title: L10n.text("选择"), presented: $choosing)
                        .accessibilityLabel(L10n.text("选择%@模型", setting.label))
                        .recallDropdown(isPresented: $choosing) {
                            ModelList(load: models, current: modelName.isEmpty ? setting.defaultValue : modelName) { id in
                                modelName = id
                                choosing = false
                            }
                        }
                }
            }
        }.padding(14).background(Palette.surface)
    }
}

private struct ModelList: View {
    let load: @Sendable () async throws -> [String]
    let current: String
    let select: (String) -> Void
    @State private var options: [String]?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if failed {
                PopoverEmpty(symbol: "exclamationmark.triangle", message: L10n.text("无法读取模型列表，请检查本机 Magpie 是否正在运行。"))
            } else if let options {
                if options.isEmpty {
                    PopoverEmpty(symbol: "cpu", message: L10n.text("Magpie 暂无这类模型。可在 Magpie 中配置，或直接填写模型 ID。"))
                } else {
                    RecallSearchOptions(title: L10n.text("模型"), current: current,
                                        options: options.map { ($0, $0) }, select: select)
                }
            } else {
                RecallLoading(L10n.text("正在读取 Magpie 模型"))
            }
        }
        .padding(ControlMetrics.menuInset).frame(width: ControlMetrics.popoverWidth)
        .task {
            do { options = try await load() }
            catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct ColorSettings: View {
    private var preference = ColorPreference()
    @State private var query = ""

    var body: some View {
        let presets = ColorPreset.matching(query)
        VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
            RecallSearchField(L10n.text("搜索主题"), text: $query)
            VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
                HStack {
                    RecallLabel(L10n.text("内置深色主题"), symbol: "moon", size: ControlMetrics.navIcon)
                        .font(ContentFont.title).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(L10n.text("应用于所有窗口和快捷弹窗")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                }
                if presets.isEmpty {
                    EmptyState("Search", L10n.text("没有匹配的主题")) {
                        RecallButton(L10n.text("清空搜索")) { query = "" }
                    }
                } else {
                    RecallPalettePicker(options: presets, selection: preference.selection)
                }
            }
            .padding(ControlMetrics.panelInset)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: ControlMetrics.boardRadius))
            .overlay(RoundedRectangle(cornerRadius: ControlMetrics.boardRadius).strokeBorder(Palette.outline))
        }
    }
}

struct ShortcutSettings: View {
    @Environment(\.workspaceShortcutAvailable) private var workspaceShortcutAvailable
    @Environment(\.temporaryNoteShortcutAvailable) private var temporaryNoteShortcutAvailable
    @ShortcutPreference private var shortcuts
    let shortcutAvailable: Bool
    let clipAvailable: Bool
    let hasAssistant: Bool

    var body: some View {
        SettingsGroup(L10n.text("全局快捷键")) {
            ShortcutSetting(L10n.text("打开 Recall 主窗口"), .workspace, available: workspaceShortcutAvailable)
            ShortcutSetting(L10n.text("快速记录"), .capture, available: shortcutAvailable)
            ShortcutSetting(L10n.text("临时笔记"), .temporaryNote, available: temporaryNoteShortcutAvailable)
            ShortcutSetting(L10n.text("收集选文或剪贴板"), .clip, available: clipAvailable)
            ShortcutSetting(L10n.text("截取屏幕区域…"), .screenshot)
            ShortcutSetting(L10n.text("随手记"), .quick)
            ShortcutSetting(L10n.text("收藏当前网页"), .browser)
            if hasAssistant { ShortcutSetting(L10n.text("快捷交办"), .delegate) }
        }
        SettingsGroup(L10n.text("工作台")) {
            ShortcutSetting(L10n.text("搜索与跳转"), .search)
            ShortcutSetting(L10n.text("侧栏序号"), .sidebar)
            ShortcutSetting(L10n.text("快速记录或保存"), .submit)
            ShortcutSetting(L10n.text("打开设置"), .settings)
            ShortcutSetting(L10n.text("关闭浮窗或返回"), .cancel)
        }
        HStack {
            Spacer()
            RecallButton(L10n.text("恢复默认快捷键")) { shortcuts = ShortcutMap() }
                .buttonStyle(Pill()).disabled(shortcuts == ShortcutMap())
        }
    }
}

struct ShortcutSetting: View {
    let title: String
    let action: ShortcutAction
    let available: Bool
    @ShortcutPreference private var shortcuts
    @Environment(\.unavailableShortcuts) private var unavailable

    init(_ title: String, _ action: ShortcutAction, available: Bool = true) {
        self.title = title
        self.action = action
        self.available = available
    }

    private var detail: String? {
        let combo = shortcuts[action]
        if combo.enabled && (!available || unavailable.contains(action)) {
            return L10n.text("注册失败，请更换组合或从菜单栏重试。")
        }
        if action == .sidebar { return L10n.text("按住 %@ 显示序号。", "\(combo.symbols)") }
        return nil
    }

    var body: some View {
        let combo = shortcuts[action]
        SettingRow(title, detail) {
            if action == .cancel {
                let choices = ShortcutAction.cancelOptions
                RecallSelect(title: title, selection: Binding(get: { combo }, set: { shortcuts.set($0, for: action) }),
                             options: choices.map { ($0, $0.hint) },
                             disabledValues: Set(choices.filter { !shortcuts.available($0, for: action) }))
            } else {
                HStack(spacing: ControlMetrics.inset) {
                    RecallSelect(title: L10n.text("%@修饰键", title), selection: Binding(
                        get: { combo.symbols },
                        set: { shortcuts.set(ShortcutCombo($0, combo.key), for: action) }
                    ), options: action.modifierOptions.map { ($0, $0) },
                    disabledValues: Set(action.modifierOptions.filter {
                        !shortcuts.available(ShortcutCombo($0, combo.key), for: action)
                    }))
                    if action == .sidebar {
                        KeyHint(text: combo.key)
                    } else {
                        RecallSelect(title: L10n.text("%@按键", title), selection: Binding(
                            get: { combo.key },
                            set: { shortcuts.set(ShortcutCombo(combo.symbols, $0), for: action) }
                        ), options: action.keys.map { ($0, $0.isEmpty ? L10n.text("关闭") : $0) },
                        disabledValues: Set(action.keys.filter {
                            !shortcuts.available(ShortcutCombo(combo.symbols, $0), for: action)
                        }))
                    }
                }
            }
        }
    }
}
