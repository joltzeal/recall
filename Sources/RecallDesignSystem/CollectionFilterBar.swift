import SwiftUI
import RecallContracts

extension CollectionFacet {
    var label: String {
        switch self {
        case .tag: L10n.text("标签")
        case .folder: L10n.text("文件夹")
        case .shape: L10n.text("形状")
        case .rating: L10n.text("评分")
        case .format: L10n.text("格式")
        case .kind: L10n.text("类型")
        case .size: L10n.text("大小")
        case .dimensions: L10n.text("尺寸")
        case .source: L10n.text("来源")
        case .xAuthor: L10n.text("X 作者")
        case .duration: L10n.text("时长")
        case .project: L10n.text("项目")
        case .time: L10n.text("添加时间")
        case .batch: L10n.text("导入批次")
        case .stack: L10n.text("分组")
        case .duplicate: L10n.text("重复")
        case .provider: L10n.text("扩展属性")
        }
    }

    var symbol: String {
        switch self {
        case .tag: "tag"
        case .folder: "folder"
        case .shape: "aspectratio"
        case .rating: "star"
        case .format: "doc"
        case .kind: "square.grid.2x2"
        case .size: "externaldrive"
        case .dimensions: "ruler"
        case .source: "globe"
        case .xAuthor: "person.circle"
        case .duration: "timer"
        case .project: "cube"
        case .time: "calendar"
        case .batch: "tray.and.arrow.down"
        case .stack: "square.stack"
        case .duplicate: "doc.on.doc"
        case .provider: "puzzlepiece.extension"
        }
    }
}

struct CollectionFilterBar: View {
    @Bindable private var model: Workbench
    @StateObject private var store: CollectionFilterStore
    let searching: Bool
    @FocusState private var focused: Bool
    @State private var selected: CollectionFacet?
    @State private var configuring = false
    @State private var showingFolders = false
    @State private var extra: CollectionFacet?

    init(model: Workbench, searching: Bool, defaults: UserDefaults = .standard) {
        self.model = model
        self.searching = searching
        _store = StateObject(wrappedValue: CollectionFilterStore(defaults: defaults))
    }

    var body: some View {
        let filters = model.route.collectionFilters
        let active = CollectionFacet.allCases.filter(filters.active)
        HStack(spacing: 4) {
            GeometryReader { bounds in
                let pinned = Self.visibleFacets(store.pinned, width: bounds.size.width)
                HStack(spacing: 2) {
                    search
                    ForEach(pinned, id: \.self) { facet in
                        facetButton(facet, active: filters.active(facet))
                    }
                }
            }
            .frame(minWidth: 120).frame(height: ControlMetrics.fieldHeight)
            DropdownTrigger(presented: $configuring, compact: true, active: !active.isEmpty) {
                RecallLabel(active.isEmpty ? L10n.text("筛选") : "\(active.count)", symbol: "line.3.horizontal.decrease")
                    .monospacedDigit()
            }
            .fixedSize()
            .onChange(of: configuring) { _, open in
                if open {
                    store.refresh()
                    extra = nil
                }
            }
            .accessibilityLabel(L10n.text("全部筛选条件，已启用 %@ 项", "\(active.count)"))
            .recallHelp(active.isEmpty ? L10n.text("全部筛选与自定义") : active.map {
                filters.summary($0, projects: model.projects)
            }.joined(separator: " · "))
            .recallDropdown(isPresented: $configuring) {
                if let extra {
                    panel(extra, back: true)
                } else {
                    FilterConfiguration(model: model, store: store) { extra = $0 }
                }
            }
            Divider().frame(height: 14)
            IconButton("folder.badge.gearshape", model.activeSmartFolder.map { L10n.text("智能文件夹 · ") + $0.name } ?? L10n.text("智能文件夹"),
                       selected: model.activeSmartFolder != nil) {
                showingFolders = true
            }
            .recallDropdown(isPresented: $showingFolders) {
                SmartFolders(model: model) { showingFolders = false }
            }
        }
        .font(ContentFont.caption)
        .foregroundStyle(Palette.secondary)
    }

    private var search: some View {
        RecallSearchField(L10n.text("搜索收藏"), text: $model.route.collectionQuery, loading: searching, focus: $focused)
            .onExitCommand { focused = false }
            .padding(.trailing, 4)
    }

    // Reserve a usable search field before admitting each complete pinned button.
    static func visibleFacets(_ pinned: [CollectionFacet], width: CGFloat) -> ArraySlice<CollectionFacet> {
        var remaining = width - 174
        return pinned.prefix { facet in
            remaining -= ControlMetrics.arrowSpacing + ControlMetrics.arrowSize
            remaining -= CollectionStrip.labelWidth(facet.label) + 14 + ControlMetrics.labelSpacing
            remaining -= 2 * ControlMetrics.compactPillInset + 2
            return remaining >= 0
        }
    }

    private func facetButton(_ facet: CollectionFacet, active: Bool) -> some View {
        let presented = Binding(get: { selected == facet }, set: { open in
            if open { selected = facet }
            else if selected == facet { selected = nil }
        })
        return DropdownTrigger(presented: presented, compact: true, active: active) {
            RecallLabel(facet.label, symbol: facet.symbol)
        }
        .fixedSize()
        .recallDropdown(isPresented: presented) { panel(facet, back: false) }
    }

    private func panel(_ facet: CollectionFacet, back: Bool) -> some View {
        RecallPopover(symbol: facet.symbol, title: facet.label, back: back ? { extra = nil } : nil) {
            RecallButton(L10n.text("清除")) { model.route.collectionFilters.clear(facet) }
                .buttonStyle(FlatButton(.compact))
                .disabled(!model.route.collectionFilters.active(facet))
        } content: {
            CollectionFilterPanel(model: model, facet: facet, filters: $model.route.collectionFilters)
                .id(facet)
        }
    }
}

private struct FilterConfiguration: View {
    let model: Workbench
    @ObservedObject var store: CollectionFilterStore
    let open: (CollectionFacet) -> Void

    var body: some View {
        let pinned = store.pinned
        let filters = model.route.collectionFilters
        let ordered = pinned + CollectionFacet.allCases.filter { !pinned.contains($0) }
        let facets = ordered.filter(filters.active) + ordered.filter { !filters.active($0) }
        RecallPopover(symbol: "slider.horizontal.3", title: L10n.text("筛选条件")) {
            if filters.isEmpty {
                RecallButton(L10n.text("恢复默认")) { store.reset() }
                    .buttonStyle(FlatButton(.compact)).disabled(pinned == CollectionFacet.defaults)
            } else {
                RecallButton(L10n.text("清除筛选")) { model.route.collectionFilters = CollectionFilters() }
                    .buttonStyle(FlatButton(.compact))
            }
        } content: {
            PopoverList(count: facets.count, visibleRows: 9) {
                ForEach(facets, id: \.self) { facet in
                    let index = pinned.firstIndex(of: facet)
                    let active = filters.active(facet)
                    HStack(spacing: 2) {
                        RecallButton { open(facet) } label: {
                            HStack(spacing: 9) {
                                Glyph(facet.symbol, 14).foregroundStyle(active ? Palette.focus : Palette.muted)
                                Text(facet.label).fixedSize()
                                if active {
                                    let summary = filters.summary(facet, projects: model.projects)
                                    Text(summary).font(ContentFont.caption).foregroundStyle(Palette.focus)
                                        .lineLimit(1).truncationMode(.middle).recallHelp(summary)
                                }
                                Spacer(minLength: 0)
                                Glyph("chevron.right", 10).foregroundStyle(Palette.dim)
                            }
                            .frame(height: ControlMetrics.toolbarHeight)
                        }.buttonStyle(FlatButton())
                        HStack(spacing: 2) {
                            if active {
                                IconButton("X", L10n.text("移除此筛选"), size: 12, box: .compact) {
                                    model.route.collectionFilters.clear(facet)
                                }
                            } else if let index {
                                IconButton("arrow.up", L10n.text("上移"), size: 12, box: .compact) { store.move(facet, by: -1) }
                                    .disabled(index == 0)
                                IconButton("arrow.down", L10n.text("下移"), size: 12, box: .compact) { store.move(facet, by: 1) }
                                    .disabled(index == pinned.count - 1)
                            }
                        }.frame(width: ControlMetrics.compactHeight * 2 + 2)
                        IconButton(index == nil ? "pin" : "pin.fill", index == nil ? L10n.text("固定到筛选栏") : L10n.text("取消固定"),
                                   size: 13, tint: index == nil ? Palette.muted : Palette.ink) {
                            store.toggle(facet)
                        }
                    }
                }
            }
        }
    }
}

private struct SmartFolders: View {
    let model: Workbench
    let dismiss: () -> Void
    @State private var pending: String?

    var body: some View {
        let folders = model.smartFolders
        let policy = model.workspace.collectionAI.settings
        let status = model.folderStatus
        RecallPopover(symbol: "folder.badge.gearshape", title: L10n.text("智能文件夹")) {
            if status.running { RecallLoading(L10n.text("正在分析收藏")) }
            if model.activeSmartFolder != nil {
                RecallButton(L10n.text("查看全部收藏")) {
                    model.route.clearCollectionFilters()
                    dismiss()
                }.buttonStyle(FlatButton(.compact))
            }
        } content: {
            if folders.isEmpty {
                PopoverEmpty(symbol: "Folder", message: status.running ? L10n.text("正在整理摘要") : L10n.text("发现相关主题后自动建夹"))
            } else {
                PopoverList(count: folders.count) {
                    ForEach(folders) { folder in
                        HStack(spacing: 4) {
                            PopoverChoice(title: folder.name, selected: model.route.smartFolderID == folder.id,
                                          symbol: "folder.badge.gearshape", note: L10n.text("%@ 项", "\(folder.members.count)")) {
                                model.route.clearCollectionFilters()
                                model.route.smartFolderID = folder.id
                                dismiss()
                            }
                            if pending == folder.id {
                                RecallButton(L10n.text("确认移除")) {
                                    model.removeFromSmartFolder(folder.members, folder: folder)
                                    pending = nil
                                }.buttonStyle(FlatButton(.compact)).foregroundStyle(Palette.warning).fixedSize()
                                IconButton("X", L10n.text("取消"), size: 12, box: .compact) { pending = nil }
                            } else {
                                IconButton("trash", L10n.text("移除智能文件夹，保留收藏"), size: 13) { pending = folder.id }
                            }
                        }
                    }
                }
            }
            if status.failed {
                HStack {
                    Text(L10n.text("部分摘要或归类失败"))
                        .font(ContentFont.caption).foregroundStyle(Palette.warning)
                    Spacer()
                    RecallButton(L10n.text("重试")) { Task { await model.workspace.intelligence.retry() } }
                        .buttonStyle(FlatButton(.compact)).disabled(status.running)
                }
            }
            if policy.smartFolders && (policy.webEnabled || policy.analyzeFiles),
               model.workspace.decision is any FolderDecisionServing {
                let count = model.rows.count { $0.folderSummary(policy) != nil }
                if count > 1 {
                    RecallButton(L10n.text("整理已有摘要（%@）", "\(count)")) {
                        Task { await model.workspace.intelligence.organizeHistory() }
                    }
                    .buttonStyle(FlatButton(.compact)).disabled(status.running)
                    .recallHelp(L10n.text("将已授权的摘要分批交给决策模型判断相关性"))
                } else if !status.running {
                    Text(L10n.text("已有 %@ 条授权摘要，至少需要 2 条。", "\(count)"))
                        .font(ContentFont.caption).foregroundStyle(Palette.muted)
                }
            } else {
                RecallButton(L10n.text("设置收藏 AI…")) {
                    dismiss()
                    model.sheet = .preferences(.module(.bookmarks), anchor: .collectionAI)
                }.buttonStyle(FlatButton(.compact))
            }
        }
    }
}
