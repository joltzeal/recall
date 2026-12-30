import SwiftUI
import RecallContracts

package struct ConversationIsland: View {
    private enum Phase { case idle, running, preview, expanded }

    let center: ConversationCenter
    let notch: CGSize
    let available: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var actionID: String?

    package init(center: ConversationCenter, notch: CGSize, available: CGSize) {
        self.center = center
        self.notch = notch
        self.available = available
    }

    package static var idleHoverWidth: CGFloat { IslandTheme.wing * 2 }
    private var compactWidth: CGFloat { notch.width + Self.idleHoverWidth }
    private var capHeight: CGFloat { notch.height > 0 ? notch.height : IslandTheme.height }
    private var expandedWidth: CGFloat { min(available.width, max(compactWidth, IslandTheme.width)) }
    private var listHeight: CGFloat {
        let maximum = IslandTheme.row * CGFloat(IslandTheme.maxRows) + IslandTheme.actions
        return min(maximum, available.height * 0.6, max(0, available.height - capHeight - IslandTheme.controlsHeight))
    }

    // Leave space for spring settling and the tallest list without moving the AppKit window.
    package var panelSize: CGSize {
        CGSize(width: min(available.width, expandedWidth + 2 * IslandTheme.inset),
               height: min(available.height, capHeight + listHeight + IslandTheme.controlsHeight))
    }

    package var body: some View {
        let active = center.active
        let running = active.filter { $0.phase == .running }.count
        let preview = active.filter { center.flash.contains($0.id) }
        let phase: Phase
        if center.expanded {
            phase = .expanded
        } else if !preview.isEmpty || center.islandFeedback != nil {
            phase = .preview
        } else {
            phase = running > 0 ? .running : .idle
        }
        let open = phase == .expanded || phase == .preview
        let width = switch phase {
        case .idle: notch.width
        case .running: min(available.width, compactWidth)
        case .preview, .expanded: expandedWidth
        }
        let shape = IslandOutline(attached: notch.height > 0, radius: open ? IslandTheme.radius : IslandTheme.height / 2)
        return VStack(spacing: 0) {
            cap(active, running: running, width: width)
            if open {
                content(center.expanded ? active : preview)
                    .padding(.horizontal, IslandTheme.inset).padding(.bottom, IslandTheme.inset)
                    .frame(width: expandedWidth)
                    .transition(reduceMotion ? .identity : IslandTheme.reveal)
            }
        }
        .frame(width: width, alignment: .top)
        .background(IslandTheme.background)
        .clipShape(shape)
        .contentShape(shape)
        .opacity(phase == .idle ? 0 : 1)
        .onChange(of: center.expanded) {
            if !center.expanded { clearHover() }
        }
        .recallAnimation(open ? IslandTheme.expand : (phase == .idle ? IslandTheme.collapse : IslandTheme.resize),
                         value: phase)
        .recallAnimation(IslandTheme.actionMotion, value: actionID)
        .recallAppearance()
    }

    private func cap(_ active: [AgentConversation], running: Int, width: CGFloat) -> some View {
        let alerts = active.filter { center.alertsEnabled(for: $0) }
        return RecallButton {
            if center.expanded { center.collapse() } else { center.expand(pin: !center.preferences.hover) }
        } label: {
            Color.clear.frame(width: width, height: capHeight)
                .overlay {
                    if running > 0 || center.expanded {
                        indicators(running: running, alerts: alerts)
                            .frame(width: max(compactWidth, width))
                            .transition(reduceMotion ? .identity : IslandTheme.reveal)
                    }
                }
        }
        .buttonStyle(FlatButton(.quiet))
        .accessibilityLabel(L10n.text("会话 · %@ 运行中 · %@ 待查看", String(running), String(alerts.count)))
    }

    private func indicators(running: Int, alerts: [AgentConversation]) -> some View {
        let approvals = alerts.filter { $0.phase == .approval }.count
        let results = alerts.count - approvals
        return HStack(spacing: 0) {
            HStack(spacing: 5) {
                if running > 0 {
                    RecallActivitySignal(style: center.style, state: .running)
                    Text(String(running)).foregroundStyle(IslandTheme.running).monospacedDigit()
                } else {
                    RecallActivitySignal(style: center.style == .dog ? .dog : .cat, state: .idle)
                }
            }.frame(maxWidth: .infinity)
            Color.clear.frame(width: notch.width)
            HStack(spacing: 4) {
                if approvals > 0 {
                    Glyph("hand.raised.fill", 12).foregroundStyle(IslandTheme.approval)
                    Text(String(approvals)).foregroundStyle(IslandTheme.approval)
                }
                if results > 0 {
                    Glyph("envelope.fill", 12).foregroundStyle(IslandTheme.done)
                    Text(String(results)).foregroundStyle(IslandTheme.done)
                }
                if alerts.isEmpty {
                    Glyph("chevron.down", 12).foregroundStyle(IslandTheme.indicator)
                        .rotationEffect(.degrees(center.expanded ? 180 : 0))
                }
            }.frame(maxWidth: .infinity)
        }
        .font(ContentFont.heading).lineLimit(1).minimumScaleFactor(0.75)
    }

    private func content(_ rows: [AgentConversation]) -> some View {
        let maxRows = center.expanded ? IslandTheme.maxRows : IslandTheme.previewRows
        let height = IslandTheme.row * CGFloat(min(rows.count, maxRows)) + (actionID == nil ? 0 : IslandTheme.actions)
        let unread = rows.filter { $0.phase.ended && !center.isSeen($0) }
        return VStack(spacing: ControlMetrics.inset) {
            if center.expanded {
                HStack {
                    Text(L10n.text("会话")).font(ContentFont.heading)
                    Text(String(rows.count)).foregroundStyle(Palette.muted)
                    Spacer()
                    if !unread.isEmpty {
                        RecallButton(L10n.text("标记已读")) { center.read(unread) }
                            .buttonStyle(Pill(compact: true))
                    }
                    IconButton(center.pinned ? "pin.fill" : "pin", center.pinned ? L10n.text("取消固定") : L10n.text("固定"),
                               size: IslandTheme.buttonIcon, box: .compact) {
                        center.expand(pin: !center.pinned)
                    }
                    IconButton("xmark", L10n.text("收起"), size: IslandTheme.buttonIcon, box: .compact) { center.collapse() }
                }
            } else if center.followingUp {
                Text(L10n.text("跟进提醒")).font(ContentFont.heading)
            }
            if let message = center.feedback ?? (center.expanded ? center.issue : nil) {
                Text(message).font(ContentFont.caption).foregroundStyle(Palette.secondary).lineLimit(3)
            } else if rows.isEmpty && center.expanded {
                Text(L10n.text("暂无进行中的会话")).foregroundStyle(Palette.muted).frame(height: IslandTheme.row)
            }
            if !rows.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(rows) { item in
                                sessionRow(item)
                            }
                        }
                    }
                    .onChange(of: actionID) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                    .onChange(of: rows.map(\.id)) { _, ids in
                        if let id = center.hoveredSessionID, !ids.contains(id) { center.hoveredSessionID = nil }
                        if let actionID, !ids.contains(actionID) { self.actionID = nil }
                    }
                }
                .frame(height: min(height, listHeight))
                .task(id: center.hoveredSessionID) { [id = center.hoveredSessionID] in
                    // Keep the last row open across the gap and footer so the buttons stay under the pointer.
                    guard let id, id != actionID else { return }
                    do { try await Task.sleep(for: IslandTheme.actionIn) }
                    catch { return }
                    if center.expanded && center.hoveredSessionID == id && !Task.isCancelled { actionID = id }
                }
                .onDisappear { clearHover() }
            }
            if center.expanded {
                HStack(spacing: IslandTheme.actionGap) {
                    RecallButton(L10n.text("打开 Recall")) { center.show() }
                    ForEach(center.islandButtons, id: \.action) { button in
                        RecallButton(button.action.islandTitle ?? button.item.title) {
                            center.perform(button)
                        }
                        .recallHelp(button.item.title)
                        .accessibilityLabel(button.item.title)
                    }
                    RecallButton(L10n.text("待办")) { center.show(.tasks) }
                }
                .buttonStyle(Pill(compact: true, fillsWidth: true))
                .minimumScaleFactor(0.8)
            }
        }
    }

    private func clearHover() {
        center.hoveredSessionID = nil
        actionID = nil
    }

    private func sessionRow(_ item: AgentConversation) -> some View {
        let showingActions = actionID == item.id
        return VStack(spacing: 0) {
            ConversationLine(center: center, item: item, inIsland: true)
                .environment(\.rowHovered, showingActions)
                .accessibilityActions { ConversationActions(center: center, item: item) }
            if showingActions {
                HStack(spacing: IslandTheme.actionGap) {
                    ConversationActions(center: center, item: item)
                }
                .buttonStyle(Pill(compact: true, fillsWidth: true))
                .frame(height: IslandTheme.actions)
                .disabled(center.isBusy(item))
                .transition(reduceMotion ? .identity : IslandTheme.actionReveal)
            }
        }
        .contentShape(Rectangle())
        .recallHover(sessionHover(item.id), enabled: center.expanded)
        .id(item.id)
    }

    func sessionHover(_ id: String) -> Binding<Bool> {
        Binding(get: { center.hoveredSessionID == id }, set: { inside in
            if inside { center.hoveredSessionID = id }
            else if center.hoveredSessionID == id { center.hoveredSessionID = nil }
        })
    }
}

private extension ShortcutAction {
    var islandTitle: String? {
        switch self {
        case .capture: L10n.text("快捷记录")
        case .screenshot: L10n.text("截图")
        case .browser: L10n.text("收藏网页")
        case .clip: L10n.text("剪藏")
        default: nil
        }
    }
}

private struct IslandOutline: Shape {
    let attached: Bool
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard !rect.isEmpty else { return Path() }
        guard attached else {
            return RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
        }
        // The top corners curve out into the bezel, the lower corners curve inward.
        let shoulder = min(IslandTheme.shoulder, rect.height / 3)
        let left = rect.minX + shoulder
        let right = rect.maxX - shoulder
        let bottom = min(radius, rect.height - shoulder)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: right, y: rect.minY + shoulder), control: CGPoint(x: right, y: rect.minY))
        path.addLine(to: CGPoint(x: right, y: rect.maxY - bottom))
        path.addQuadCurve(to: CGPoint(x: right - bottom, y: rect.maxY), control: CGPoint(x: right, y: rect.maxY))
        path.addLine(to: CGPoint(x: left + bottom, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.maxY - bottom), control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: left, y: rect.minY + shoulder))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY), control: CGPoint(x: left, y: rect.minY))
        path.closeSubpath()
        return path
    }
}
