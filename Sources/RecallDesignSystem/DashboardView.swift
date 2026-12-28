import SwiftUI
import RecallContracts

extension DashboardLayout {
    static let preference = "recall.dashboard.layout.v1"
}

extension Workbench {
    var dashboardWidgets: [DashboardWidget] {
        DashboardWidget.builtins + installedPlugins.compactMap { plugin in
            plugin.manifest.hostPlugin == .credentials ? nil : .plugin(plugin.id)
        }
    }

    func changeDashboard(_ saved: Binding<Data>, _ update: (inout DashboardLayout) -> Void) {
        var layout = DashboardLayout.restore(saved.wrappedValue)
        update(&layout)
        do { saved.wrappedValue = try JSONEncoder().encode(layout) }
        catch { self.error = L10n.text("无法保存工作台布局。") }
    }
}

struct DashboardWidgetOptions: View {
    let model: Workbench
    let inMenu: Bool
    @AppStorage(DashboardLayout.preference) private var saved = Data()

    var body: some View {
        ForEach(model.dashboardWidgets, id: \.self) { widget in
            let title = widget.title(plugins: model.installedPlugins)
            let visible = Binding(
                get: { !DashboardLayout.restore(saved).hidden.contains(widget) },
                set: { visible in
                    model.changeDashboard($saved) {
                        if visible { $0.hidden.remove(widget) }
                        else { $0.hidden.insert(widget) }
                    }
                }
            )
            if inMenu { RecallMenuToggle(title, isOn: visible) }
            else { SettingToggle(title, isOn: visible) }
        }
    }
}

struct DashboardMenu: View {
    let model: Workbench
    @AppStorage(DashboardLayout.preference) private var saved = Data()

    var body: some View {
        RecallIconMenu(title: L10n.text("工作台更多操作")) {
            RecallSubmenu(L10n.text("显示组件")) {
                DashboardWidgetOptions(model: model, inMenu: true)
            }
            RecallButton(L10n.text("恢复默认布局")) { saved = Data() }
                .disabled(DashboardLayout.restore(saved) == DashboardLayout())
        }
    }
}

struct DashboardView<QuickEntry: View>: View {
    let model: Workbench
    let metrics: Metrics
    let quickEntry: QuickEntry

    @AppStorage(DashboardLayout.preference) private var saved = Data()
    var widgets: [DashboardWidget] { model.dashboardWidgets }

    var body: some View {
        let layout = DashboardLayout.restore(saved)
        GeometryReader { proxy in
            let width = max(0, proxy.size.width - 2 * metrics.inset)
            ScrollView {
                VStack(spacing: DashboardGrid.gap) {
                    quickEntry
                    if let failure = model.dashboardTools.failure {
                        Text(failure).foregroundStyle(Palette.warning)
                    }
                    if layout.visible(in: widgets).isEmpty {
                        EmptyState("LayoutDashboard", L10n.text("工作台暂无组件")) {
                            RecallButton(L10n.text("显示全部组件")) {
                                model.changeDashboard($saved) { $0.hidden.removeAll() }
                            }
                        }.frame(minHeight: 200)
                    } else {
                        DashboardCards(model: model, data: DashboardData(model: model), saved: $saved,
                                       layout: layout, widgets: widgets, width: width)
                    }
                }
                .padding(.top, ControlMetrics.contentTop).padding(.bottom, 28)
                .recallAnimation(value: layout)
            }
        }
    }
}

private struct DashboardCards: View {
    let model: Workbench
    let data: DashboardData
    @Binding var saved: Data
    let layout: DashboardLayout
    let widgets: [DashboardWidget]
    let width: CGFloat
    @State private var moving: DashboardWidget?
    @State private var pointer = CGPoint.zero
    @State private var resizing: DashboardWidget?
    @State private var preview: DashboardLayout?

    var body: some View {
        let rows = DashboardGrid.rows(widgets, layout: preview ?? layout, width: width)
        let grid = DashboardPlacement(rows, width: width)
        ZStack(alignment: .topLeading) {
            // Stable identities keep editors, timers and the drag surface alive across row breaks.
            ForEach(grid.tiles) { tile in
                card(tile, grid: grid)
                    .opacity(moving == tile.id ? 0.35 : 1)
                    .offset(x: tile.frame.minX, y: tile.frame.minY)
            }
        }
        .frame(width: grid.width, height: grid.height, alignment: .topLeading)
        .overlay(alignment: .topLeading) {
            if let moving {
                dragFeedback(moving, grid: grid).allowsHitTesting(false)
            }
        }
        .recallAnimation(Motion.hover, value: preview)
    }

    private func card(_ tile: DashboardPlacement.Tile, grid: DashboardPlacement) -> some View {
        let active = resizing == tile.id
        let allowed = DashboardGrid.allowed(tile.id, width: width)
        return HoverActions(alignment: .top, highlightsRow: false) { hovered in
            // Keep the drag surfaces attached while the content changes layout mid-drag.
            ZStack(alignment: .top) {
                DashboardCard(model: model, data: data, widget: tile.id, size: tile.frame.size)
            }
            .frame(width: tile.frame.width, height: tile.frame.height, alignment: .top)
            .dashboardSurface(targeted: active, joinedLeft: tile.joinedLeft, joinedRight: tile.joinedRight)
            .overlay(alignment: .topLeading) { moveArea(tile, grid: grid) }
            .overlay(alignment: .trailing) {
                if allowed.count > 1 {
                    RecallWidthHandle(active: active, highlighted: hovered, hitWidth: DashboardTheme.resizeEdge) {
                        resize($0, cell: tile.cell)
                    }
                }
            }
            .overlay {
                if active {
                    Text(L10n.text("%@ / 12 格", "\(tile.cell.span)"))
                        .font(ContentFont.codeCaption).padding(ControlMetrics.inset)
                        .background(Palette.input, in: Capsule())
                        .allowsHitTesting(false)
                }
            }
        } actions: {
            Capsule().fill(Palette.muted)
                .frame(width: ControlMetrics.resizeGrip.height, height: ControlMetrics.resizeGrip.width)
                .frame(height: DashboardTheme.dragEdge)
                .allowsHitTesting(false)
        }
    }

    private func moveArea(_ tile: DashboardPlacement.Tile, grid: DashboardPlacement) -> some View {
        let widget = tile.id
        let title = widget.title(plugins: model.installedPlugins)
        let drag = RecallDragArea(mode: .move, click: widget.isMetric ? { _ in model.openDashboardMetric(widget) } : nil) {
            reorder($0, tile: tile, grid: grid)
        }
        return ZStack(alignment: .topLeading) {
            drag.frame(height: widget.isMetric ? DashboardTheme.dragTitleHeight : DashboardTheme.dragEdge)
            if !widget.isMetric && widget != .schedule {
                drag.frame(width: DashboardTheme.dragTitleWidth, height: DashboardTheme.dragTitleHeight)
            }
        }
        .recallHelp(L10n.text("拖动排序 · ") + title)
        .recallContextMenu {
            let visible = grid.tiles.map(\.id)
            if let index = visible.firstIndex(of: widget) {
                RecallButton(L10n.text("前移")) { move(widget, to: visible[index - 1]) }.disabled(index == 0)
                RecallButton(L10n.text("后移")) { move(widget, to: visible[index + 1]) }.disabled(index + 1 == visible.count)
            }
            RecallSubmenu(L10n.text("宽度")) {
                RecallMenuOptions(L10n.text("宽度"), selection: Binding(
                    get: { tile.cell.span },
                    set: { span in change { $0.resize(widget, to: span) } }
                )) {
                    ForEach(DashboardGrid.allowed(widget, width: width), id: \.self) { span in
                        Text(L10n.text("%@ 格", "\(span)")).tag(span)
                    }
                }
            }
            Divider()
            RecallButton(L10n.text("隐藏%@", title)) { change { $0.hidden.insert(widget) } }
        }
    }

    private func dragFeedback(_ widget: DashboardWidget, grid: DashboardPlacement) -> some View {
        let insertion = grid.insertion(at: pointer, moving: widget)
        let thickness = DashboardTheme.insertionWidth
        let labelWidth = min(DashboardTheme.dragLabelWidth, width)
        return GeometryReader { proxy in
            let bottom = proxy.bounds(of: .scrollView)?.maxY ?? grid.height
            let below = pointer.y + DashboardGrid.gap
            let above = pointer.y - DashboardGrid.gap - ControlMetrics.tabBar
            if let marker = insertion?.marker {
                Capsule().fill(Palette.focus)
                    .frame(width: max(thickness, marker.width), height: max(thickness, marker.height))
                    .position(x: marker.midX, y: marker.midY)
            }
            RecallLabel(widget.title(plugins: model.installedPlugins), symbol: "arrow.up.and.down.and.arrow.left.and.right")
                .font(ContentFont.heading)
                .frame(width: labelWidth, height: ControlMetrics.tabBar)
                .dashboardSurface(targeted: true)
                .offset(x: min(width - labelWidth, max(0, pointer.x - labelWidth / 2)),
                        y: below + ControlMetrics.tabBar <= bottom ? below : above)
        }
    }

    private func reorder(_ event: RecallDragArea.Event, tile: DashboardPlacement.Tile, grid: DashboardPlacement) {
        switch event {
        case .changed(let anchor, let delta), .ended(let anchor, let delta):
            pointer = CGPoint(x: tile.frame.minX + anchor.x + delta.width,
                              y: tile.frame.minY + anchor.y + delta.height)
            if case .ended = event {
                moving = nil
                if let insertion = grid.insertion(at: pointer, moving: tile.id) {
                    move(tile.id, to: grid.tiles[insertion.index].id)
                }
            } else {
                moving = tile.id
            }
        case .cancelled:
            moving = nil
        }
    }

    private func resize(_ event: RecallDragArea.Event, cell: DashboardGrid.Cell) {
        switch event {
        case .changed(_, let delta):
            let span = DashboardGrid.resizedSpan(cell, translation: delta.width, width: width)
            resizing = cell.id
            var draft = layout
            draft.resize(cell.id, to: span)
            preview = draft
        case .ended(_, let delta):
            let span = DashboardGrid.resizedSpan(cell, translation: delta.width, width: width)
            if span != cell.span { change { $0.resize(cell.id, to: span) } }
            resizing = nil
            preview = nil
        case .cancelled:
            resizing = nil
            preview = nil
        }
    }

    private func change(_ update: (inout DashboardLayout) -> Void) {
        model.changeDashboard($saved, update)
    }

    private func move(_ widget: DashboardWidget, to destination: DashboardWidget) {
        change { $0.move(widget, to: destination, in: widgets) }
    }
}

private extension View {
    func dashboardSurface(targeted: Bool = false, joinedLeft: Bool = false, joinedRight: Bool = false) -> some View {
        let left = joinedLeft ? 0 : DashboardTheme.radius
        let right = joinedRight ? 0 : DashboardTheme.radius
        let shape = UnevenRoundedRectangle(topLeadingRadius: left, bottomLeadingRadius: left,
                                           bottomTrailingRadius: right, topTrailingRadius: right)
        return background(DashboardTheme.panel)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(targeted ? Palette.focus : Palette.divider, lineWidth: targeted ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}
