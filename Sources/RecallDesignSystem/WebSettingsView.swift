import SwiftUI
import RecallContracts

struct WebSettingsView: View {
    let model: Workbench
    @AppStorage("recall.browser.instant") private var instant = false
    @AppStorage("recall.browser.excerpt") private var excerpt = false
    @Binding var policy: WebPolicy
    @State private var changed = false

    var body: some View {
        SettingsGroup(L10n.text("浏览器收藏")) {
            ShortcutSetting(L10n.text("浏览器收藏快捷键"), .browser)
            SettingToggle(L10n.text("直接收藏当前网页"), L10n.text("跳过编辑浮窗。"), isOn: $instant)
            SettingToggle(L10n.text("同时保存选中文字"), L10n.text("需要辅助功能权限。"), isOn: $excerpt)
        }
        if let service = model.workspace.xPostService {
            XPostSettings(settings: model.workspace.webSettings, service: service)
        }
        SettingsGroup(L10n.text("标签归一化")) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("每行一组，例如 数据库=数据库系统,Database"))
                    .font(ContentFont.caption).foregroundStyle(Palette.muted)
                RecallTextArea(title: L10n.text("标签归一化"), text: $policy.aliases).frame(height: 72)
            }.padding(14).background(Palette.surface)
        }
        .id(SettingsPage.Anchor.aliases)
        .onChange(of: policy) { _, next in
            model.workspace.webSettings.policy = next
            changed = true
        }
        .onDisappear { if changed { model.refresh() } }
        if model.workspace.decision != nil {
            decisionSettings
        }
    }

    @ViewBuilder private var decisionSettings: some View {
        SettingsGroup(L10n.text("项目匹配")) {
            SettingToggle(L10n.text("GitHub 调研建议"), L10n.text("分析仓库时由 AI 提出调研问题。开启项目匹配后，决策模型会复核研究价值和已有项目。"),
                          isOn: $policy.research)
            SettingToggle(L10n.text("分析后匹配项目"), L10n.text("通过 Magpie 将摘要、主题、AI 建议及已授权的项目画像发送给「通用」中选择的决策模型。"),
                          isOn: $policy.matchProjects)
            if policy.matchProjects {
                SettingToggle(L10n.text("包含项目目标"), isOn: $policy.includeGoal)
                SettingToggle(L10n.text("包含下一步"), isOn: $policy.includeNext)
                SettingToggle(L10n.text("自动关联用途明确的资料"), isOn: $policy.autoLink)
                if policy.autoLink { SettingToggle(L10n.text("使用更严格的关联阈值"), isOn: $policy.strict) }
            }
        }.id(SettingsPage.Anchor.decision)
        if policy.matchProjects {
            SettingsGroup(L10n.text("匹配项目 · 每次最多 8 个，名称与状态随画像发送")) {
                ForEach(model.projects.filter { $0.projectStage != .completed }) { project in
                    SettingToggle(project.title, isOn: Binding(get: { policy.projects.contains(project.id.key) }, set: { enabled in
                        if enabled { policy.projects.insert(project.id.key) }
                        else { policy.projects.remove(project.id.key) }
                    }))
                }
            }
        }
    }
}

struct WebCardFacts: View {
    let row: WorkspaceRecord
    let kind: WebResource
    let compact: Bool

    private var symbol: String {
        switch kind {
        case .repository: "chevron.left.forwardslash.chevron.right"
        case .release: "shippingbox"
        case .issue, .pull: "circle.dashed"
        case .youtube, .bilibili: "play.circle.fill"
        case .account, .profile: "person.circle"
        case .post, .reddit: "bubble.left"
        case .article, .wechat, .documentation: "book"
        case .website: "globe"
        }
    }

    var body: some View {
        let facts = row.webFacts
        if !facts.isEmpty {
            Group {
                switch kind {
                case .repository:
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            if let language = row.values["meta.language"] { Text(verbatim: language).bold() }
                            if let stars = row.values["meta.stars"] {
                                RecallLabel(stars, symbol: "star.fill").foregroundStyle(Palette.gold)
                            }
                            if let forks = row.values["meta.forks"] {
                                RecallLabel(forks, symbol: "arrow.triangle.branch")
                            }
                        }.lineLimit(1)
                        if !compact {
                            let details = ["license", "updated", "archived"].compactMap { key in
                                row.values["meta." + key].map { key == "updated" ? String($0.prefix(10)) : $0 }
                            }
                            if !details.isEmpty { Text(verbatim: details.joined(separator: " · ")).lineLimit(1) }
                        }
                    }
                case .release, .issue, .pull:
                    HStack(spacing: 6) {
                        Glyph(symbol, 13)
                        if let status = row.values["meta.status"] ?? row.values["meta.version"] {
                            Text(verbatim: status).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Palette.focus.opacity(0.12), in: Capsule())
                        }
                        Text(verbatim: row.value("meta.author")).lineLimit(1)
                    }
                case .youtube, .bilibili:
                    HStack(spacing: 5) {
                        Glyph(symbol, 13)
                        Text(verbatim: row.value("meta.author")).lineLimit(1)
                        Spacer(minLength: 0)
                        Text(verbatim: row.value("meta.duration")).monospacedDigit().fixedSize()
                    }
                default:
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Glyph.mark(symbol, 13)
                        Text(verbatim: facts.joined(separator: " · ")).lineLimit(compact ? 1 : 2)
                    }
                }
            }.foregroundStyle(Palette.nav).font(ContentFont.caption).recallHelp(facts.joined(separator: " · "))
        }
    }
}
