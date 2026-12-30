import AppKit
import SwiftUI
import RecallContracts

struct CollectionDisplayPreferences: DynamicProperty {
    @AppStorage("recall.collection.layout") var layout = CollectionLayout.waterfall
    @AppStorage("recall.collection.cardSize") var cardSize = CollectionCardSize.standard
    @AppStorage("recall.collection.sort") var sort = CollectionSort.added
}

struct CollectionLibrary: View {
    @Bindable var model: Workbench
    let metrics: Metrics
    private var display = CollectionDisplayPreferences()
    @State private var targeted = false
    @State private var matches: [WorkspaceRecord]?
    @State private var searching = false
    @State private var problem: String?
    private var intake: CollectionImporter { model.collectionImporter }

    init(model: Workbench, metrics: Metrics) {
        self.model = model
        self.metrics = metrics
    }

    private struct Query: Hashable {
        let input: String
        let request: Workbench.Request
    }

    var body: some View {
        let query = Query(input: model.route.collectionQuery.trimmingCharacters(in: .whitespacesAndNewlines),
                          request: model.request)
        let rows = query.input.isEmpty ? model.rows : matches ?? model.rows
        let scoped = model.activeSmartFolder.map { folder in
            rows.filter { folder.members.contains($0.id.key) }
        } ?? rows
        let filtered = model.route.collectionFilters.apply(scoped, all: model.rows)
        let visible = query.input.isEmpty || display.sort != .added ? display.sort.ordered(filtered) : filtered
        let filters = model.route.collectionFilters
        let browsing = query.input.isEmpty && model.activeSmartFolder == nil &&
            filters == CollectionFilters(folder: filters.folder)
        let path = CollectionFilters.path(filters.folder ?? "")
        let groups = CollectionGroup.make(visible, all: model.rows, browsing: browsing ? path : nil)
        VStack(spacing: 0) {
            toolbar
            if !path.isEmpty {
                HStack(spacing: 6) {
                    IconButton("chevron.left", L10n.text("返回上一级文件夹"), size: 13) {
                        let parent = CollectionFolder.parent(of: path)
                        model.route.collectionFilters.folder = parent.isEmpty ? nil : parent
                    }
                    RecallLabel(path, symbol: "Folder").lineLimit(1).truncationMode(.middle).recallHelp(path)
                    Text(L10n.text("%@ 项", "\(visible.count)")).monospacedDigit().foregroundStyle(Palette.muted)
                    Spacer(minLength: 0)
                    IconButton("X", L10n.text("退出文件夹"), size: 12, box: .compact) {
                        model.route.collectionFilters.folder = nil
                    }
                }
                .font(ContentFont.caption)
                .padding(.horizontal, metrics.inset).padding(.bottom, 6)
            }
            if let folder = model.activeSmartFolder {
                HStack(spacing: 6) {
                    RecallLabel(folder.name, symbol: "folder.badge.gearshape")
                        .lineLimit(1).truncationMode(.middle)
                    Text(L10n.text("%@ 项", "\(visible.count)")).monospacedDigit().foregroundStyle(Palette.muted)
                    IconButton("X", L10n.text("退出智能文件夹"), size: 12, box: .compact) {
                        model.route.smartFolderID = nil
                    }
                    Spacer(minLength: 0)
                }
                .font(ContentFont.caption)
                .padding(.horizontal, metrics.inset).padding(.bottom, 6)
            }
            if let recent = intake.recentWeb, let row = model.rows.first(where: { $0.id == recent }),
               row.values["webCategory"] == nil {
                webActions(row)
            }
            if model.rows.isEmpty {
                empty
            } else if searching && visible.isEmpty {
                RecallLoading(L10n.text("正在搜索收藏"), delayed: true).frame(maxHeight: .infinity)
            } else if let problem {
                Text(problem).foregroundStyle(Palette.warning).frame(maxHeight: .infinity)
            } else if visible.isEmpty {
                EmptyState("Search", L10n.text("没有匹配的收藏"), size: .page) {
                    RecallButton(L10n.text("查看全部收藏")) { model.route.clearCollectionFilters() }
                }
            } else {
                CollectionGrid(model: model, groups: groups, layout: display.layout, inset: metrics.inset,
                               folderParent: browsing && filters.folder != "" ? path : nil,
                               cardSize: display.cardSize, sort: display.sort)
                    .disabled(searching)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .overlay {
            if targeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 14).fill(Palette.surface.opacity(0.93))
                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.focus, lineWidth: 2))
                    RecallLabel(L10n.text("松开即可收藏"), symbol: "tray.and.arrow.down").font(ContentFont.heading)
                }.padding(12).allowsHitTesting(false)
            }
        }
        .collectionDrop($targeted) { providers in
            guard !providers.isEmpty else { return false }
            intake.drop(providers, model: model)
            return true
        }
        .task(id: query) {
            problem = nil
            searching = !query.input.isEmpty
            guard searching else { matches = nil; return }
            defer { if !Task.isCancelled { searching = false } }
            do {
                try await Task.sleep(for: .milliseconds(160))
                var found = try await model.workspace.recall(query.input, type: query.request.page)
                if found.records.isEmpty, model.workspace.knowledge?.supportsEmbedding == true {
                    try Task.checkCancellation()
                    found = try await model.workspace.recall(query.input, type: query.request.page, semantic: true)
                }
                if !Task.isCancelled { matches = found.records }
            } catch {
                if !Task.isCancelled { problem = L10n.text("搜索失败，请重试。") }
            }
        }
    }

    private func webActions(_ row: WorkspaceRecord) -> some View {
        let supported = model.workspace.provider(for: row.value("url")) != nil
        let mode = model.workspace.webSettings.xPostMode
        let localX = (row.hasXCard && mode == .local) || (row.webResource == .profile && mode == .embed)
        return HStack(spacing: 8) {
            Text(verbatim: row.title).lineLimit(1).truncationMode(.middle)
            Text(supported || localX ? row.webStatus : L10n.text("仅支持读取公开 HTTPS 链接"))
                .lineLimit(1).foregroundStyle(Palette.secondary).recallHelp(row.webStatus)
            Spacer()
            if supported && !row.needsWebWork {
                if row.values["sourceURL"] == nil {
                    RecallButton(L10n.text("读取网页")) { model.queueWeb([row], analyze: false, refresh: true) }
                }
                if model.workspace.collectionAI.webEnabled && model.workspace.ai != nil {
                    RecallButton(row.analysisTitle + "…") {
                        model.collectionPanel = .webAnalysis([row])
                    }
                } else {
                    RecallButton(L10n.text("设置收藏 AI…")) { model.sheet = .preferences(.module(.bookmarks), anchor: .collectionAI) }
                }
            }
            IconButton("X", L10n.text("收起")) { intake.recentWeb = nil }
        }.buttonStyle(Pill()).padding(.horizontal, metrics.inset).padding(.bottom, 10)
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            CollectionFilterBar(model: model, searching: searching)
            if !model.collectionUndo.isEmpty {
                IconButton("arrow.uturn.backward", L10n.text("撤销上次整理")) { model.undoCollectionEdit() }
            }
            RecallIconMenu(title: L10n.text("显示与排序"), symbol: display.layout == .list ? "list.bullet" : "square.grid.2x2") {
                RecallMenuOptions(L10n.text("显示方式"), selection: display.$layout) {
                    ForEach(CollectionLayout.allCases, id: \.self) { Text($0.localizedLabel) }
                }
                if display.layout != .list {
                    Divider()
                    RecallMenuOptions(L10n.text("卡片尺寸"), selection: display.$cardSize) {
                        ForEach(CollectionCardSize.allCases, id: \.self) { size in
                            Text("\(size.localizedLabel) · \(Int(size.minimum)) pt")
                        }
                    }
                }
                Divider()
                RecallMenuOptions(L10n.text("排序"), selection: display.$sort) {
                    ForEach(CollectionSort.allCases, id: \.self) { Text($0.localizedLabel) }
                }
            }
            IconButton("tray", L10n.text("网页处理与项目建议")) { model.collectionPanel = .web }
            CollectionActivity(model: model)
        }.padding(.horizontal, metrics.inset).padding(.top, 12).padding(.bottom, 10)
    }

    private var empty: some View {
        EmptyState("square.and.arrow.down", L10n.text("拖到这里，或按 ⌘V 粘贴"),
                   hint: L10n.text("图片、文件、文件夹、链接和文字"), size: .page) {
            RecallButton(L10n.text("选择文件")) { chooseFiles() }
        }
        .background(Palette.section, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.outline, style: StrokeStyle(lineWidth: 1, dash: [6, 5])))
        .padding(.horizontal, metrics.inset).padding(.bottom, metrics.inset)
    }

    private func chooseFiles() {
        let inputs = CollectionIntake.files(multiple: true)
        if !inputs.isEmpty { intake.submit(inputs, model: model) }
    }

}

enum CollectionSort: String, CaseIterable {
    case added = "最近添加"
    case updated = "最近修改"
    case title = "名称"
    case rating = "评分"
    case importance = "参考价值"
    case size = "文件大小"

    func ordered(_ rows: [WorkspaceRecord]) -> [WorkspaceRecord] {
        rows.sorted { left, right in
            switch self {
            case .added: (left.filterDate ?? .distantPast) > (right.filterDate ?? .distantPast)
            case .updated: (left.updated ?? .distantPast) > (right.updated ?? .distantPast)
            case .title: left.displayCollectionTitle.localizedStandardCompare(right.displayCollectionTitle) == .orderedAscending
            case .importance: (Double(left.value("webImportance")) ?? -1) > (Double(right.value("webImportance")) ?? -1)
            case .rating: left.value("rating") > right.value("rating")
            case .size: (Int64(left.value("assetSize")) ?? 0) > (Int64(right.value("assetSize")) ?? 0)
            }
        }
    }
}

struct CollectionActions: View {
    let model: Workbench

    var body: some View {
        RecallButton {
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isEditable,
               NSApp.currentEvent?.type == .keyDown {
                editor.paste(nil)
                return
            }
            model.collectionImporter.submit(CollectionIntake.clipboard(), model: model)
        } label: {
            RecallLabel(L10n.text("粘贴"), symbol: "doc.on.clipboard")
        }.buttonStyle(FlatButton()).recallHelp(L10n.text("粘贴到收藏"), shortcut: "⌘ V")
        .keyboardShortcut(model.searching || model.sheet != nil || model.collectionPanel != nil ? nil : KeyboardShortcut("v", modifiers: .command))
        RecallButton {
            let inputs = CollectionIntake.files(multiple: true)
            if !inputs.isEmpty { model.collectionImporter.submit(inputs, model: model) }
        } label: {
            RecallLabel(L10n.text("导入"), symbol: "paperclip")
        }.buttonStyle(Pill())
        RecallButton { model.create(.bookmarks) } label: {
            RecallLabel(L10n.text("新建收藏"), symbol: "Plus")
        }.buttonStyle(PrimaryButton())
    }
}
