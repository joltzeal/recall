import SwiftUI
import RecallContracts

enum SidebarTarget: Hashable {
    case plugin(String)
    case feature(FeatureID)
    case project(RecordID)
    case section(RecordID, PageTab)

    static func numbers(_ frames: [Self: CGRect], height: CGFloat) -> [Self: Int] {
        let visible = frames.filter { (0..<height).contains($0.value.midY) }
            .sorted { $0.value.midY < $1.value.midY }
        return Dictionary(uniqueKeysWithValues: visible.prefix(9).enumerated().map { ($1.key, $0 + 1) })
    }
}

struct SidebarFrames: PreferenceKey {
    struct Value: Equatable {
        var rows = [SidebarTarget: CGRect]()
        var height: CGFloat = 0
    }
    static let defaultValue = Value()

    static func reduce(value: inout Value, nextValue: () -> Value) {
        let next = nextValue()
        value.rows.merge(next.rows, uniquingKeysWith: { _, new in new })
        value.height = max(value.height, next.height)
    }
}

struct NavigationPanel: View {
    @Environment(\.recallShortcuts) private var shortcuts
    let model: Workbench
    let metrics: Metrics
    @Binding var grouped: Bool
    let commandHeld: Bool
    var showCapture: (() -> Void)?
    var desk: AssistantDesk?
    @AppStorage(WorkspacePreferences.sidebarTitleKey) private var sidebarTitle = ""
    @AppStorage(WorkspacePreferences.countsKey) private var showCounts = true
    @State private var projectsOpen = false
    @State private var workspaceOpen = true
    @State private var moreOpen = false
    @State private var showingWorkspace = false
    @State private var collecting = false
    @State private var expanded = Set<RecordID>()
    @State private var numbers = [SidebarTarget: Int]()
    @State private var pendingSection: SidebarTarget?
    @Namespace private var selection

    private var workspace: Workspace { model.workspace }
    private var projectID: RecordID? {
        guard let id = model.route.detail, workspace[id.feature]?.layout == .projects else { return nil }
        return id
    }
    private var selected: SidebarTarget? {
        guard !model.searching else { return nil }
        if let id = model.activePluginID { return .plugin(id) }
        if let id = projectID {
            if !projectsOpen || !model.projects.contains(where: { $0.id == id }) {
                return .feature(id.feature)
            }
            return expanded.contains(id) ? .section(id, model.route.tab) : .project(id)
        }
        return .feature(model.route.feature)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                capture.frame(width: metrics.rail).zIndex(1)
                search.padding(.horizontal, metrics.navInset + ControlMetrics.inset / 2)
            }
            .padding(.top, ControlMetrics.windowButtonHeight)
            .padding(.bottom, ControlMetrics.sidebarHeaderBottom)
            .background(WindowDragArea())
            .overlay(alignment: .bottom) { Palette.outline.frame(height: ControlMetrics.hairline) }
            HStack(alignment: .top, spacing: 0) {
                rail.zIndex(1)
                if let desk, desk.visible { AssistantMenu(desk: desk, metrics: metrics) }
                else if let sites = model.sitePage { SiteMenu(desk: sites, metrics: metrics, back: model.closeSites) }
                else if model.inNoteLibrary, !showingWorkspace, let feature = model.active {
                    NoteDirectory(model: model, feature: feature, metrics: metrics, notes: model.libraryNotes) {
                        showingWorkspace = true
                    }
                    .frame(width: metrics.menu)
                } else { menu.transition(.opacity) }
            }
        }
        .frame(width: metrics.sidebarWidth)
        .foregroundStyle(Palette.glassInk)
        .background(TracklessScrollMarker())
        .background(WindowBackdrop(rail: metrics.rail))
        .clipped()
        .background {
            RecallButton(L10n.text("插件设置")) { model.sheet = .preferences(.plugins) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .onChange(of: model.activePluginID, initial: true) { _, id in
            if id != nil {
                workspaceOpen = true
                moreOpen = true
            }
        }
        .onChange(of: projectID, initial: true) { _, id in
            if let id, model.route.tab != .all {
                expanded.insert(id)
                projectsOpen = true
            }
        }
        .onChange(of: model.route.feature, initial: true) { _, id in
            showingWorkspace = false
            if let layout = workspace[id]?.layout, [.projects, .plan, .notes, .bookmarks, .list].contains(layout) {
                workspaceOpen = true
            }
        }
    }

    private var capture: some View {
        let available = model.credentialPage == nil && desk?.visible != true && !model.searching && model.noteSession == nil
        return RecallButton {
            if let showCapture, model.noteSession != nil { showCapture() }
            else { model.capture() }
        } label: {
            Glyph.recallLogo.resizable().interpolation(.high)
                .frame(width: ControlMetrics.railButton, height: ControlMetrics.railButton)
        }
        .buttonStyle(FlatButton(.fitted, radius: ControlMetrics.navRadius))
        .accessibilityLabel(L10n.text("快速记录")).recallRailHelp(L10n.text("快速记录"))
        .recallShortcut(.submit, enabled: available)
    }

    private var search: some View {
        RecallButton { model.searching.toggle() } label: {
            HStack(spacing: ControlMetrics.labelSpacing) {
                Glyph("Search", 13)
                Text(L10n.text("搜索")).font(ContentFont.record)
                Spacer(minLength: 0)
                KeyHint(text: shortcuts[.search].hint)
            }
            .foregroundStyle(Palette.glassLabel)
            .padding(.horizontal, ControlMetrics.navPadding).frame(height: ControlMetrics.fieldHeight)
            .background(Palette.railSurface, in: RoundedRectangle(cornerRadius: ControlMetrics.navRadius))
        }
        .buttonStyle(FlatButton(.fitted, selected: model.searching, radius: ControlMetrics.navRadius))
        .recallShortcut(.search)
        .accessibilityLabel(L10n.text("搜索记录和资料")).recallHelp(L10n.text("搜索记录和资料"), shortcut: shortcuts[.search].hint)
    }

    private var rail: some View {
        VStack(spacing: metrics.short ? 5 : 12) {
            if let board = workspace.feature(.board) {
                railButton(L10n.text("看板"), "House", active: activeRail == .board) {
                    desk?.visible = false
                    model.select(board, grouped: grouped)
                }
            }
            if let projects = workspace.feature(.projects) {
                railButton(L10n.text("项目"), "Folder", active: activeRail == .projects) {
                    workspaceOpen = true
                    desk?.visible = false
                    model.select(projects, grouped: grouped)
                }
            }
            if let notes = workspace.feature(.notes) {
                railButton(L10n.text("笔记"), "FileText", active: activeRail == .notes) {
                    workspaceOpen = true
                    showingWorkspace = false
                    if let desk, desk.visible {
                        desk.visible = false
                        if model.inNoteLibrary { return }
                    }
                    if !model.inNoteLibrary || model.searching { model.select(notes, grouped: grouped) }
                }
            }
            if let desk {
                railButton(L10n.text("常驻助手"), "bubble.left.and.bubble.right", active: desk.visible) {
                    if desk.visible { desk.visible = false }
                    else { model.showDesk(desk) }
                }
                .overlay(alignment: .topTrailing) {
                    if !desk.notifications.isEmpty {
                        Circle().fill(Palette.gold).frame(width: 6, height: 6).allowsHitTesting(false)
                    }
                }
            }
            if model.workspace.knowledge != nil {
                railButton(L10n.text("管理资料"), "books.vertical") { model.sheet = .knowledge }
            }
            Spacer(minLength: 0).frame(maxWidth: .infinity).background(WindowDragArea())
            if workspace.features.contains(where: { $0.writer?.trash != nil }) {
                railButton(L10n.text("废纸篓"), "trash") { model.sheet = .trash }
            }
            railButton(L10n.text("设置"), "gearshape", hint: shortcuts[.settings].hint) { model.sheet = .settings }
                .recallShortcut(.settings)
        }
        .padding(.top, (metrics.navHeading - ControlMetrics.railButton) / 2)
        .padding(.bottom, 12)
        .frame(width: metrics.rail)
    }

    private var activeRail: FeatureLayout? {
        guard desk?.visible != true, model.activePluginID == nil else { return nil }
        return model.active?.layout
    }

    private func railButton(_ title: String, _ symbol: String, active: Bool = false, hint: String? = nil,
                            action: @escaping () -> Void) -> some View {
        RecallButton(action: action) {
            Glyph(symbol, 16)
                .frame(width: ControlMetrics.railButton, height: ControlMetrics.railButton)
                .foregroundStyle(active ? Palette.glassInk : Palette.railLabel)
        }
        .buttonStyle(FlatButton(.fitted, selected: active, radius: ControlMetrics.navRadius))
        .accessibilityLabel(title).recallRailHelp(title + (hint.map { "  " + $0 } ?? ""))
        .recallAnimation(value: active)
    }

    private var menu: some View {
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Text(verbatim: WorkspacePreferences.sidebarTitle(sidebarTitle)).font(ContentFont.title)
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.leading, ControlMetrics.navPadding)
                Spacer(minLength: 0).frame(height: 38).background(WindowDragArea())
                if let board = workspace.feature(.board) {
                    IconButton("square.grid.2x2", L10n.text("按项目查看看板"), size: 15, tint: Palette.glassInk) {
                        grouped = true
                        model.select(board, grouped: true)
                    }
                }
                RecallIconMenu(title: L10n.text("更多操作"), tint: Palette.glassInk) {
                    ForEach(workspace.features.filter { $0.writer != nil && $0.layout != .list }) { feature in
                        RecallButton(feature.createTitle) { model.create(feature.layout) }
                    }
                    Divider()
                    RecallButton(L10n.text("收起所有项目")) { expanded.removeAll() }.disabled(expanded.isEmpty)
                }
            }
            .frame(height: metrics.navHeading)
            .overlay(alignment: .bottom) {
                Palette.outline.frame(height: ControlMetrics.hairline).padding(.horizontal, -metrics.navInset)
            }
            destinations
            Palette.outline.frame(height: 0.5).padding(.vertical, 5)
            if let agents = workspace.feature(.tools) {
                nav(agents)
            }
        }
        .padding(.horizontal, metrics.navInset).padding(.bottom, 9)
        .frame(width: metrics.menu)
    }

    @ViewBuilder private var moreDestinations: some View {
        RecallButton { moreOpen.toggle() } label: {
            menuLabel(L10n.text("更多"), "Ellipsis")
                .overlay(alignment: .trailing) {
                    DisclosureGlyph(open: moreOpen).frame(width: ControlMetrics.disclosureWidth)
                }
        }
        .buttonStyle(FlatButton(.fitted, radius: ControlMetrics.navRadius))
        .accessibilityValue(moreOpen ? L10n.text("已展开") : L10n.text("已收起"))
        if moreOpen {
            VStack(spacing: metrics.navSpacing) {
                ForEach(model.installedPlugins) { plugin in
                    let symbol = switch plugin.manifest.hostPlugin {
                    case .credentials: "key"
                    case .sites: "square.grid.2x2"
                    case nil: "square.stack.3d.up"
                    }
                    link(.plugin(plugin.id), plugin.manifest.displayName, symbol: symbol) {
                        desk?.visible = false
                        model.openPlugin(plugin)
                    }
                }
            }
            .padding(.leading, 7)
            .overlay(alignment: .leading) { Palette.outline.frame(width: 1) }
            .padding(.leading, ControlMetrics.navPadding + ControlMetrics.navIcon / 2)
        }
    }

    private func menuLabel(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: ControlMetrics.navGap) {
            Glyph(symbol, ControlMetrics.navIcon)
            Text(title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, ControlMetrics.navPadding).frame(height: metrics.navRow)
    }

    private var destinations: some View {
        GeometryReader { viewport in
            ScrollViewReader { scroll in
                ScrollView {
                    destinationRows
                }
                .task(id: selected) {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    pendingSection = nil
                    guard let selected else { return }
                    // Materialize an offscreen project before targeting its nested section.
                    if case .section(let project, _) = selected, numbers[selected] == nil {
                        pendingSection = selected
                        scroll.scrollTo(project, anchor: .center)
                    } else {
                        scroll.scrollTo(selected)
                    }
                }
                .onChange(of: moreOpen) {
                    if moreOpen, let id = model.activePluginID { scroll.scrollTo(SidebarTarget.plugin(id)) }
                }
                .coordinateSpace(name: "destinations")
                .background(Color.clear.preference(key: SidebarFrames.self, value: .init(height: viewport.size.height)))
                .onPreferenceChange(SidebarFrames.self) { frames in
                    let visible = SidebarTarget.numbers(frames.rows, height: frames.height)
                    if visible != numbers { numbers = visible }
                    guard let target = pendingSection, target == selected,
                          let row = frames.rows[target], row.height > 0, frames.height > 0 else { return }
                    pendingSection = nil
                    if row.minY < 0 || row.maxY > frames.height {
                        scroll.scrollTo(target, anchor: .center)
                    }
                }
            }
        }
    }

    private var destinationRows: some View {
        VStack(spacing: metrics.navSpacing) {
            links([.board, .today, .inbox, .tasks])
            group(L10n.text("工作区"), open: $workspaceOpen)
            if workspaceOpen {
                links([.projects, .plan, .notes, .bookmarks])
                ForEach(workspace.features.filter { $0.layout == .list }) { feature in
                    nav(feature)
                }
                if !model.installedPlugins.isEmpty { moreDestinations }
            }
            if let projects = workspace.feature(.projects) {
                group(projects.label, open: $projectsOpen, add: projects.writer != nil)
                if projectsOpen { tree }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 3)
        .recallAnimation(Motion.selection, value: selected)
        .recallAnimation(value: projectsOpen)
        .recallAnimation(value: workspaceOpen)
        .recallAnimation(value: moreOpen)
        .recallAnimation(value: expanded)
    }

    private func group(_ title: String, open: Binding<Bool>, add: Bool = false) -> some View {
        HStack(spacing: 0) {
            RecallButton { open.wrappedValue.toggle() } label: {
                HStack(spacing: 5) {
                    Text(title).font(ContentFont.small.weight(.medium)).tracking(0.5)
                    Spacer(minLength: 0)
                    DisclosureGlyph(open: open.wrappedValue).frame(width: ControlMetrics.disclosureWidth)
                }.padding(.leading, ControlMetrics.navPadding).frame(height: 24)
            }
            .buttonStyle(FlatButton(.quiet)).foregroundStyle(Palette.glassLabel)
            .accessibilityValue(open.wrappedValue ? L10n.text("已展开") : L10n.text("已收起"))
            if add {
                IconButton("Plus", L10n.text("添加项目"), size: 14, box: .compact, tint: Palette.glassLabel) { model.create(.projects) }
            }
        }
        .padding(.top, metrics.short ? 5 : 10)
        .overlay(alignment: .top) {
            Palette.outline.frame(height: 0.5).padding(.horizontal, ControlMetrics.navPadding)
        }
        .padding(.top, metrics.short ? 5 : 10)
    }

    private func links(_ layouts: [FeatureLayout]) -> some View {
        ForEach(layouts, id: \.self) { layout in
            if let feature = workspace.feature(layout) { nav(feature) }
        }
    }

    @ViewBuilder private func nav(_ feature: Feature) -> some View {
        let count = feature.layout == .today ? model.todayCount : feature.layout == .inbox ? model.inboxCount : 0
        let item = link(.feature(feature.id), feature.label, symbol: feature.glyph, count: showCounts ? count : 0) {
            desk?.visible = false
            if feature.layout == .notes && model.inNoteLibrary && !model.searching {
                showingWorkspace = false
                return
            }
            model.select(feature, grouped: grouped)
        }
        if feature.layout == .bookmarks {
            item.overlay {
                if collecting {
                    RoundedRectangle(cornerRadius: ControlMetrics.navRadius)
                        .strokeBorder(Palette.focus, lineWidth: 2).allowsHitTesting(false)
                }
            }
            .collectionDrop($collecting) { providers in
                guard !providers.isEmpty, model.sheet == nil else { return false }
                model.collectionImporter.drop(providers, model: model)
                model.select(feature, grouped: false)
                return true
            }
        } else { item }
    }

    private var tree: some View {
        let projects = model.projects.filter(\.pinned) + model.projects.filter { !$0.pinned }
        return LazyVStack(spacing: metrics.navSpacing) {
            ForEach(projects) { row in
                VStack(spacing: metrics.navSpacing) {
                    RecordLine(model: model, row: row, inset: ControlMetrics.disclosureWidth, height: metrics.navRow,
                               sidebarTint: selected == .project(row.id) ? Palette.glassSelectedInk : Palette.glassInk,
                               hideActions: commandHeld) { width in
                        link(.project(row.id), row.title, symbol: row.pinned ? "pin.fill" : "Folder", actionWidth: width) {
                            model.showProject(row, tab: .all)
                        }
                    }
                    .modifier(NoteDrop(model: model, target: .project(row.id.key)))
                    if expanded.contains(row.id) {
                        projectSections(row)
                    }
                }
                .id(row.id)
            }
            if projects.isEmpty, workspace.feature(.projects)?.writer != nil {
                RecallButton { model.create(.projects) } label: { menuLabel(L10n.text("添加项目"), "FolderClosed") }
                    .buttonStyle(FlatButton(.fitted)).foregroundStyle(Palette.glassLabel)
            }
        }
    }

    private func projectSections(_ row: WorkspaceRecord) -> some View {
        VStack(spacing: metrics.navSpacing) {
            section(row, L10n.text("概览"), "chart.line.uptrend.xyaxis", .all)
            section(row, L10n.text("任务看板"), "rectangle.split.3x1", .kanban)
            section(row, L10n.text("待办"), "CircleCheck", .tasks)
            section(row, L10n.text("资料"), "Folder", .resources)
            section(row, L10n.text("文档"), "FileText", .document)
            section(row, L10n.text("动态"), "History", .activity)
        }
        .padding(.leading, 7)
        .overlay(alignment: .leading) { Palette.outline.frame(width: 1) }
        .padding(.leading, ControlMetrics.navPadding + ControlMetrics.navIcon / 2)
    }

    private func section(_ row: WorkspaceRecord, _ title: String, _ symbol: String, _ tab: PageTab) -> some View {
        link(.section(row.id, tab), title, symbol: symbol) { model.showProject(row, tab: tab) }
    }

    private func link(_ target: SidebarTarget, _ title: String, symbol: String,
                      count: Int = 0, actionWidth: CGFloat = 0, action: @escaping () -> Void) -> some View {
        let active = selected == target
        let number = numbers[target]
        return HStack(spacing: 0) {
            RecallButton(action: action) {
                HStack(spacing: ControlMetrics.navGap) {
                    Glyph(symbol, ControlMetrics.navIcon)
                    Text(title).lineLimit(1).fontWeight(active ? .medium : .regular)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .mask { Rectangle().padding(.trailing, actionWidth) }
                    if commandHeld, let number {
                        KeyHint(text: shortcuts[.sidebar].symbols + String(number), onLight: active)
                    } else if count > 0 {
                        Text("\(count)").font(ContentFont.small.weight(.medium)).monospacedDigit()
                            .padding(.horizontal, 6).frame(minWidth: 19, minHeight: 19)
                            .background(active ? Palette.railIndicator : Palette.outline, in: Capsule())
                    }
                }
                .padding(.horizontal, ControlMetrics.navPadding)
                .frame(height: metrics.navRow)
            }
            .buttonStyle(FlatButton(.quiet, radius: ControlMetrics.navRadius))
            .keyboardShortcut(number.flatMap { shortcuts[.sidebar].shortcut(number: $0) })
            .accessibilityLabel(title)
            .accessibilityAddTraits(active ? .isSelected : [])
            .recallHelp(title, shortcut: number.map { shortcuts[.sidebar].symbols + String($0) })
            if case .project(let id) = target {
                let open = expanded.contains(id)
                RecallButton {
                    if open { expanded.remove(id) } else { expanded.insert(id) }
                } label: {
                    DisclosureGlyph(open: open)
                        .frame(width: ControlMetrics.disclosureWidth, height: metrics.navRow)
                }
                .buttonStyle(FlatButton(.quiet))
                .accessibilityLabel((open ? L10n.text("收起") : L10n.text("展开")) + title)
            }
        }
        .modifier(SidebarSurface(active: active, selection: selection))
        .id(target)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: SidebarFrames.self, value: .init(
                    rows: [target: geometry.frame(in: .named("destinations"))]))
            }
        }
    }
}

struct PageHeader: View {
    let model: Workbench
    let feature: Feature
    let metrics: Metrics
    @Binding var grouped: Bool
    @FocusedValue(TitleEdit.self) private var activeEdit
    @State private var showingCollectionList = false
    private var preferences = ListPreferences()

    init(model: Workbench, feature: Feature, metrics: Metrics, grouped: Binding<Bool>) {
        self.model = model
        self.feature = feature
        self.metrics = metrics
        self._grouped = grouped
    }

    private var hasTabs: Bool {
        if model.route.detail != nil { return feature.layout == .projects }
        return [.board, .projects, .tasks].contains(feature.layout)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if model.route.detail != nil {
                    IconButton("ArrowLeft", L10n.text("返回")) { model.back() }
                        .recallShortcut(.cancel, enabled: activeEdit == nil)
                        .padding(.leading, -(ControlMetrics.height - 16) / 2)
                    if feature.layout == .bookmarks, let row = model.current {
                        if metrics.fitsCollectionList {
                            IconButton("sidebar.left", model.collectionListHidden ? L10n.text("显示收藏列表") : L10n.text("收起收藏列表")) {
                                model.collectionListHidden.toggle()
                            }
                        } else {
                            IconButton("list.bullet", L10n.text("浏览收藏列表")) { showingCollectionList.toggle() }
                                .recallPopover(isPresented: $showingCollectionList) {
                                    CollectionDetailList(model: model, selected: { showingCollectionList = false })
                                        .frame(width: ControlMetrics.popoverWidth, height: ControlMetrics.collectionListHeight)
                                }
                        }
                        if let date = row.filterDate {
                            Text(L10n.text("%@ 收藏", date.formatted(.dateTime.month().day())))
                                .font(ContentFont.caption).foregroundStyle(Palette.muted)
                        }
                    } else {
                        breadcrumb
                    }
                } else {
                    RecallButton { model.select(feature, grouped: grouped) } label: { moduleLabel }
                        .buttonStyle(FlatButton())
                        .padding(.leading, -ControlMetrics.inset)
                    if feature.layout == .board && model.route.tab == .all {
                        Text(Date.now, format: .dateTime.month().day().weekday())
                            .font(ContentFont.caption).foregroundStyle(Palette.muted)
                    } else if feature.layout == .inbox && !model.rows.isEmpty {
                        Text(L10n.text("%@ 条待归类", "\(model.rows.count)")).font(ContentFont.caption)
                            .monospacedDigit().foregroundStyle(Palette.muted)
                    }
                }
                Spacer(minLength: ControlMetrics.inset).frame(height: ControlMetrics.titleBar).background(WindowDragArea())
                HStack(spacing: 6) { actions }.font(ContentFont.caption).fixedSize()
            }
            .font(ContentFont.title).lineLimit(1)
            .workspaceHeader(metrics)
            if hasTabs {
                HStack(spacing: 4) {
                    tabs
                    Spacer(minLength: 0)
                    if feature.layout == .board, model.route.tab == .all {
                        DashboardMenu(model: model)
                    }
                }
                .padding(.leading, metrics.inset - ControlMetrics.tabInset)
                .padding(.trailing, metrics.inset)
                .frame(height: ControlMetrics.tabBar)
            }
        }
    }

    private var moduleLabel: some View {
        RecallLabel(feature.label, symbol: feature.glyph, size: 16).fixedSize()
    }

    @ViewBuilder private var breadcrumb: some View {
        if let parent = model.projects.first(where: { $0.id.key == model.current?.projectID }) {
            RecallButton { model.open(parent) } label: {
                HStack(spacing: 6) {
                    Glyph.mark(parent.glyph)
                    Text(parent.title).lineLimit(1)
                }.frame(maxWidth: metrics.narrow ? ControlMetrics.choiceWidth / 2 : metrics.titleWidth, alignment: .leading)
            }.buttonStyle(FlatButton()).foregroundStyle(Palette.secondary).recallHelp(parent.title)
        } else {
            RecallButton { model.select(feature, grouped: grouped) } label: { moduleLabel }
                .buttonStyle(FlatButton()).foregroundStyle(Palette.secondary)
        }
        if let row = model.current {
            Glyph("ChevronRight", 13).foregroundStyle(Palette.muted)
            if model.project != nil { Glyph.mark(row.glyph, 16) }
            Text(row.title).lineLimit(1).recallHelp(row.title)
                .layoutPriority(1)
            if model.project != nil {
                IconButton(row.pinned ? "star.fill" : "Star", row.pinned ? L10n.text("取消置顶") : L10n.text("置顶项目"),
                           size: 15, tint: row.pinned ? Palette.gold : Palette.secondary) {
                    model.toggle(row, key: "pinned")
                }
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if model.route.detail == nil {
            switch feature.layout {
            case .today:
                RecallIconMenu(title: L10n.text("今天显示的内容"), symbol: "slider.horizontal.3") {
                    RecallMenuToggle(L10n.text("显示已完成的待办"), isOn: preferences.$showCompleted)
                    RecallMenuToggle(L10n.text("显示进行中项目"), isOn: preferences.$showProjects)
                }
            case .plan:
                RecallIconMenu(title: L10n.text("日期顺序"), symbol: "arrow.up.arrow.down") {
                    RecallMenuToggle(L10n.text("按日期倒序排列"), isOn: preferences.$reverseDays)
                    RecallMenuToggle(L10n.text("未安排的待办置顶"), isOn: preferences.$unscheduledFirst)
                }
            case .inbox:
                inboxActions
            default: EmptyView()
            }
        }
        if feature.layout != .bookmarks && !model.inNoteLibrary {
            NoteActions(model: model, feature: feature, metrics: metrics)
        }
        if let row = model.current, feature.writer != nil {
            if feature.writer?.trash != nil {
                let enabled = activeEdit == nil && !model.searching && model.sheet == nil
                IconButton("trash", L10n.text("移到废纸篓"), size: 15, shortcut: enabled ? "⌘ ⌫" : nil) {
                    model.moveToTrash([row])
                }
                // The Mac backward-delete key sends DEL (0x7f).
                .keyboardShortcut(enabled ? KeyboardShortcut("\u{7f}", modifiers: .command) : nil)
            }
            let iconOnly = model.project != nil || metrics.narrow || feature.layout == .bookmarks
            RecallButton { model.edit(row) } label: {
                HStack(spacing: 6) {
                    Glyph("Pencil", 15)
                    if !iconOnly { Text(L10n.text("编辑")) }
                }
            }.buttonStyle(Pill(iconOnly: iconOnly))
                .accessibilityLabel(L10n.text("编辑")).recallHelp(L10n.text("编辑"), shortcut: "⌘ E").keyboardShortcut("e", modifiers: .command)
        }
        if feature.agents != nil, model.route.detail == nil {
            IconButton("arrow.clockwise", L10n.text("重新检测工具"), size: 14) {
                model.loading = true
                model.refresh()
            }
        }
        if feature.layout == .bookmarks, let row = model.current {
            CollectionDetailToolbar(model: model, row: row).id(row.id)
        } else if feature.layout == .bookmarks, model.route.detail == nil {
            CollectionActions(model: model)
        } else if let target, target.writer != nil, !model.emptyPage || model.error != nil || model.inNoteLibrary {
            RecallButton {
                let day = feature.layout == .plan ? model.route.planFilter.draftDay : nil
                model.create(target.layout, day: day)
            } label: {
                RecallLabel(target.createTitle, symbol: "Plus")
            }.buttonStyle(Pill())
        }
    }

    @ViewBuilder private var inboxActions: some View {
        if !model.rows.isEmpty {
            if model.projects.isEmpty {
                RecallButton { model.create(.projects) } label: {
                    RecallLabel(L10n.text("新建项目"), symbol: "Plus")
                }.buttonStyle(Pill())
            } else {
                RecallButton { model.sheet = .organize } label: {
                    RecallLabel(L10n.text("批量归类"), symbol: "checklist")
                }.buttonStyle(Pill()).disabled(model.busy || !model.rows.contains {
                    model.route.inboxType == nil || $0.id.feature == model.route.inboxType
                })
            }
        }
        RecallMenu {
            ForEach([FeatureLayout.tasks, .notes, .bookmarks], id: \.self) { layout in
                if let owner = model.workspace.feature(layout), owner.writer != nil {
                    RecallButton(owner.createTitle) { model.create(layout) }
                }
            }
        } label: {
            RecallLabel(L10n.text("新建"), symbol: "Plus")
        }
    }

    private var target: Feature? {
        if model.project != nil {
            if model.route.tab == .document { return nil }
            return model.workspace.feature(model.route.tab == .resources ? .notes : .tasks)
        }
        if model.route.detail != nil { return nil }
        switch feature.layout {
        case .board: return model.workspace.feature(.projects)
        case .plan, .today: return model.workspace.feature(.tasks)
        default: return feature.writer == nil ? nil : feature
        }
    }

    @ViewBuilder private var tabs: some View {
        if model.project != nil {
            tab(L10n.text("概览"), .all)
            tab(L10n.text("任务看板"), .kanban)
            tab(L10n.text("待办"), .tasks)
            tab(L10n.text("资料"), .resources)
            tab(L10n.text("文档"), .document)
            tab(L10n.text("动态"), .activity)
        } else {
            tab(feature.layout == .board ? L10n.text("工作台") : L10n.text("全部"), .all)
            switch feature.layout {
            case .board:
                tab(L10n.text("项目看板"), .kanban)
                tab(L10n.text("按项目"), .grouped)
            case .projects:
                tab(L10n.text("进行中"), .active)
                tab(L10n.text("暂停中"), .paused)
                tab(L10n.text("准备中"), .planned)
                tab(L10n.text("已完成"), .finished)
            case .tasks:
                tab(L10n.text("未完成"), .pending)
                tab(L10n.text("已完成"), .completed)
            default: EmptyView()
            }
        }
    }

    private func tab(_ title: String, _ value: PageTab) -> some View {
        RecallTab(title: title, selected: model.route.tab == value) {
            if feature.layout == .board { grouped = value == .grouped }
            model.route.scroll = nil
            model.route.tab = value
        }.fixedSize()
    }
}
