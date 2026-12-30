import SwiftUI
import RecallContracts

extension AgentConversation.Phase {
    var signal: RecallActivitySignal.State {
        switch self {
        case .approval: .approval
        case .running: .running
        case .completed: .done
        case .interrupted: .stopped
        }
    }

    var title: String {
        switch self {
        case .approval: L10n.text("待审批")
        case .running: L10n.text("运行中")
        case .completed: L10n.text("已完成")
        case .interrupted: L10n.text("已中断")
        }
    }
}

struct ConversationPage: View {
    let center: ConversationCenter
    @State private var filter: AgentConversation.Phase?

    var body: some View {
        let list = center.sessions.filter { filter == nil || $0.phase == filter }
        let unread = list.filter { $0.phase.ended && !center.isSeen($0) }
        VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            HStack {
                RecallSelect(title: L10n.text("会话状态"), selection: $filter,
                             options: [(nil, L10n.text("全部会话"))] + AgentConversation.Phase.allCases.map { ($0, $0.title) })
                Text(L10n.text("近 7 天 · %@ 个会话", String(list.count))).foregroundStyle(Palette.muted).lineLimit(1)
                Spacer()
                if !unread.isEmpty {
                    RecallButton(L10n.text("标记已读 (%@)", String(unread.count))) { center.read(unread) }
                        .buttonStyle(Pill(compact: true))
                }
                IconButton("arrow.clockwise", L10n.text("重新检测")) {
                    Task { await center.refresh(force: true) }
                }.disabled(center.loading)
            }
            if let message = center.feedback ?? center.issue {
                Text(message).foregroundStyle(Palette.secondary)
            }
            if list.isEmpty {
                Text(center.loading ? L10n.text("正在检测本机会话…") : L10n.text("暂无符合条件的会话"))
                    .foregroundStyle(Palette.muted).frame(maxWidth: .infinity).padding(.vertical, ControlMetrics.sectionGap)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(list) { item in ConversationLine(center: center, item: item) }
                }
            }
        }
        .onAppear { center.page(true) }
        .onDisappear { center.page(false) }
    }
}

struct ConversationLine: View {
    let center: ConversationCenter
    let item: AgentConversation
    var inIsland = false

    var body: some View {
        let unread = item.phase.ended && !center.isSeen(item)
        let muted = center.isMuted(item)
        let color = item.phase.signal.color
        let iconSize = inIsland ? IslandTheme.appIcon : ControlMetrics.height
        HStack(spacing: ControlMetrics.inset) {
            RecallButton {
                Task { await center.open(item) }
            } label: {
                HStack(spacing: ControlMetrics.inset) {
                    Group {
                        if let icon = center.iconImage(for: item.app) {
                            Image(nsImage: icon).resizable().scaledToFit()
                        } else {
                            Glyph("Terminal", inIsland ? IslandTheme.buttonIcon : 15).foregroundStyle(Palette.secondary)
                        }
                    }
                    .frame(width: iconSize, height: iconSize)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.title).foregroundStyle(Palette.ink)
                            .fontWeight(unread ? .semibold : .regular).truncationMode(.tail)
                        HStack(spacing: 5) {
                            Text(verbatim: [item.app.label, item.projectName].compactMap { $0 }.joined(separator: " · "))
                            if center.hasTask(item) { Glyph("checklist", 11).accessibilityLabel(L10n.text("已添加到待办")) }
                            if unread { Text(L10n.text("未读")).foregroundStyle(color) }
                            if muted { Glyph("bell.slash", 11).accessibilityLabel(L10n.text("已静音")) }
                        }.font(ContentFont.caption).foregroundStyle(Palette.muted)
                    }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 3) {
                        HStack(spacing: 5) {
                            if !item.phase.ended || unread { Circle().fill(color).frame(width: 6, height: 6) }
                            Text(item.phase.title).foregroundStyle(color)
                        }
                        if let start = item.started, item.phase == .running, start <= Date() {
                            Text(start, style: .timer).monospacedDigit().fixedSize()
                        } else {
                            Text(item.updated, style: .relative).fixedSize()
                        }
                    }.font(ContentFont.caption).foregroundStyle(Palette.muted).layoutPriority(1)
                }.lineLimit(1).padding(.horizontal, IslandTheme.rowInset).frame(height: IslandTheme.row)
            }.buttonStyle(FlatButton(.row, hoverFill: Palette.conversationHover))
                .recallHelp(L10n.text("在 %@ 中打开原对话", item.app.label))
                .accessibilityValue(unread ? L10n.text("未读") : "")
            if !inIsland {
                RecallIconMenu(title: L10n.text("会话操作")) {
                    ConversationActions(center: center, item: item)
                }
            }
        }.disabled(center.isBusy(item))
    }

}

struct ConversationActions: View {
    let center: ConversationCenter
    let item: AgentConversation

    var body: some View {
        RecallButton(center.hasTask(item) ? L10n.text("查看待办") : L10n.text("添加待办")) {
            Task { await center.addTask(item) }
        }
        RecallButton(center.isMuted(item) ? L10n.text("恢复提醒") : L10n.text("不再提醒")) {
            center.mute(item)
        }
        if item.phase.ended && !center.isSeen(item) {
            RecallButton(L10n.text("标记已读")) {
                center.read([item])
            }
        }
    }
}

struct IslandSettings: View {
    @Bindable var center: ConversationCenter

    var body: some View {
        SettingsGroup(L10n.text("灵动岛")) {
            SettingToggle(L10n.text("显示灵动岛"), L10n.text("会话运行时向两侧展开，空闲时移入刘海也能查看会话。"),
                          isOn: $center.preferences.enabled)
            SettingToggle(L10n.text("悬停展开"), L10n.text("关闭后点击灵动岛查看会话。"), isOn: $center.preferences.hover)
            ForEach(center.buttonSlots.indices, id: \.self) { index in
                let title = L10n.text("快捷操作 %@", String(index + 1))
                let otherSlots = Set(center.buttonSlots).subtracting([nil, center.buttonSlots[index]])
                SettingRow(title) {
                    RecallSelect(title: title, selection: $center.buttonSlots[index],
                                 options: [(nil, L10n.text("无"))] + center.quickActions.map { ($0.action, $0.item.title) },
                                 disabledValues: otherSlots)
                }
            }
            SettingRow(L10n.text("运行样式"), L10n.text("跟随系统的减少动态效果设置。")) {
                RecallActivitySignal(style: center.style, state: .running)
                RecallSelect(title: L10n.text("运行样式"), selection: $center.preferences.style,
                             options: ConversationCenter.Style.allCases.map { ($0.rawValue, $0.title) })
            }
            SettingToggle(L10n.text("审批提醒"), L10n.text("点击会话回到原应用审批。Codex 项目可在项目详情里更新回写配置。"),
                          isOn: $center.preferences.approvals)
            SettingToggle(L10n.text("完成提醒"), L10n.text("还有其他会话运行时，展开已完成或中断的会话提醒。"),
                          isOn: $center.preferences.completions)
            SettingRow(L10n.text("跟进提醒"), L10n.text("灵动岛显示期间，待审批和未读结果会再提醒一次。")) {
                RecallSelect(title: L10n.text("跟进提醒"), selection: $center.preferences.followMinutes,
                             options: [(0, L10n.text("关闭"))] + [1, 5, 10, 15, 30].map { ($0, L10n.text("%@ 分钟", String($0))) })
            }
        }
    }
}
