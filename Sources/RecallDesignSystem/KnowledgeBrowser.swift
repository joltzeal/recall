import AppKit
import SwiftUI
import RecallContracts

struct KnowledgeBrowser: View {
    let model: Workbench
    let engine: any KnowledgeEngine

    private enum Page: Hashable {
        case search(String, Bool), library, links(RecordID)
    }

    @State private var page = Page.search("", false)
    @State private var route = [CollaborationSource]()
    @State private var query = ""
    @State private var semantic = false
    @State private var results = [CollaborationSource]()
    @State private var items = [KnowledgeItem]()
    @State private var links = [KnowledgeLink]()
    @State private var draft: KnowledgeItem?
    @State private var inspecting: CollaborationSource?
    @State private var loading = true
    @State private var saving = false
    @State private var problem: String?
    @State private var refresh = UUID()

    private var project: UUID? { model.knowledgeProject }
    private var current: CollaborationSource? { model.current.flatMap(model.workspace.collaborationSource) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let item = draft {
                KnowledgeEditor(project: project, pending: Binding(get: { draft ?? item }, set: { value in
                    if draft?.id == item.id { draft = value }
                }), cancel: {
                    draft = nil
                    problem = nil
                }, commit: commit)
            } else if let source = inspecting {
                HStack {
                    Text(source.title).fontWeight(.medium).lineLimit(1).recallHelp(source.title)
                    Spacer()
                    controls(source).fixedSize()
                    RecallButton(L10n.text("返回")) { inspecting = nil }.buttonStyle(Pill()).recallShortcut(.cancel)
                }
                ScrollView {
                    Text(verbatim: source.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                header
                Palette.divider.frame(height: ControlMetrics.hairline)
                if page == .library {
                    libraryActions
                } else if let node = route.last {
                    HStack {
                        RecallButton(L10n.text("上一级")) {
                            route.removeLast()
                            if let parent = route.last { load(.links(parent.id)) }
                            else { load(.search(query, semantic)) }
                        }.buttonStyle(Pill())
                        Text(node.title).fontWeight(.medium).lineLimit(1)
                        Spacer()
                        controls(node)
                    }
                } else {
                    searchBar
                }
                list.id(page)
            }
            if let problem { Text(problem).foregroundStyle(Palette.gold).lineLimit(2) }
        }
        .disabled(saving)
        .padding(16).frame(width: 680, height: 464, alignment: .top)
        .task(id: refresh) { await fetch() }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Glyph.mark("books.vertical", 17)
            Text(L10n.text("资料管理")).font(ContentFont.title).padding(.trailing, ControlMetrics.fieldInset)
            RecallTab(title: L10n.text("检索"), selected: route.isEmpty && page != .library) { route = []; load(.search(query, semantic)) }
            if let current {
                RecallTab(title: L10n.text("当前关联"), selected: !route.isEmpty) { route = [current]; load(.links(current.id)) }
            }
            RecallTab(title: L10n.text("记忆与文件"), selected: page == .library) { route = []; load(.library) }
            Spacer()
            if loading && (page == .library || !route.isEmpty) {
                RecallLoading(L10n.text("正在读取本地资料"), delayed: true).controlSize(.mini)
            }
            IconButton("X", L10n.text("关闭")) { model.sheet = nil }.recallShortcut(.cancel)
        }
    }

    private var searchBar: some View {
        HStack(spacing: 12) {
            RecallSearchField(L10n.text("搜索工作台、记忆与文件"), text: $query, loading: loading) {
                load(.search("", semantic))
            }
                .onSubmit { load(.search(query, semantic)) }
            if engine.supportsEmbedding {
                RecallCheckbox(L10n.text("包含相近内容"), isOn: $semantic)
                    .recallHelp(L10n.text("首次检索在本机分批计算向量。系统模型不可用时使用关键词。"))
                    .onChange(of: semantic) { load(.search(query, semantic)) }
            }
            RecallButton(L10n.text("搜索")) { load(.search(query, semantic)) }.buttonStyle(Pill())
        }
    }

    private var libraryActions: some View {
        HStack {
            Text(project == nil ? L10n.text("全局知识") : L10n.text("全局与当前项目")).foregroundStyle(Palette.nav)
            Spacer()
            if !engine.adapters.isEmpty {
                RecallButton(L10n.text("导入文件")) { chooseFile() }.buttonStyle(Pill())
            }
            RecallButton(L10n.text("添加记忆")) {
                problem = nil
                draft = KnowledgeItem(kind: .memory, origin: current?.id, project: project, title: "", text: "")
            }.buttonStyle(PrimaryButton())
        }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 5) {
                if !loading {
                    switch page {
                    case .library:
                        if items.isEmpty && problem == nil {
                            EmptyState("books.vertical", L10n.text("还没有记忆或文件"))
                                .containerRelativeFrame(.vertical)
                        }
                        ForEach(items) { item in
                            HStack {
                                row(item.source, detail: (item.project == nil ? L10n.text("全局") : L10n.text("项目")) +
                                    (item.kind == .memory ? L10n.text("记忆") : L10n.text("文件")))
                                RecallButton(L10n.text("编辑")) { problem = nil; draft = item }.buttonStyle(Pill())
                            }
                        }
                    case .links:
                        if links.isEmpty && problem == nil {
                            EmptyState("Link2", L10n.text("暂无关联记录")).containerRelativeFrame(.vertical)
                        }
                        ForEach(links) { link in
                            row(link.source, detail: link.relation == .manual ? link.relation.localizedLabel :
                                (link.incoming ? "← " : "→ ") + link.relation.localizedLabel)
                        }
                    case .search(let phrase, _):
                        if !results.isEmpty {
                            Text(L10n.text("检索结果 · %@", "\(results.count)")).foregroundStyle(Palette.muted)
                        } else if problem == nil && !phrase.isEmpty {
                            EmptyState("Search", L10n.text("没有匹配的资料")) {
                                RecallButton(L10n.text("清空搜索")) {
                                    query = ""
                                    load(.search("", semantic))
                                }
                            }
                            .containerRelativeFrame(.vertical)
                        } else if problem == nil {
                            EmptyState("books.vertical", L10n.text("暂无可检索的资料")).containerRelativeFrame(.vertical)
                        }
                        ForEach(results) { source in row(source) }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ source: CollaborationSource, detail: String? = nil) -> some View {
        HStack(spacing: 8) {
            RecallButton { inspecting = source } label: {
                Text(verbatim: source.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 32).contentShape(Rectangle())
            }.buttonStyle(FlatButton()).recallHelp(L10n.text("预览内容"))
            Text(detail ?? model.workspace[source.id.feature]?.label ?? L10n.text("知识库")).foregroundStyle(Palette.nav)
            IconButton("Link2", L10n.text("查看关联")) {
                route.append(source)
                load(.links(source.id))
            }
            if model.workspace[source.id.feature] != nil {
                IconButton("arrow.up.right", L10n.text("打开原记录")) { model.open(id: source.id) }
            }
        }
    }

    private func controls(_ source: CollaborationSource) -> some View {
        HStack {
            if route.last?.id != source.id {
                RecallButton(L10n.text("查看关联")) {
                    inspecting = nil
                    route.append(source)
                    load(.links(source.id))
                }.buttonStyle(Pill())
            }
            if model.workspace[source.id.feature] != nil {
                RecallButton(L10n.text("打开原记录")) { model.open(id: source.id) }.buttonStyle(Pill())
            }
        }
    }

    private func load(_ next: Page) {
        page = next
        problem = nil
        refresh = UUID()
    }

    private func fetch() async {
        let token = refresh
        loading = true
        defer { if token == refresh { loading = false } }
        do {
            switch page {
            case .search(let phrase, let mixed):
                let matches = try await model.workspace.collaborationSources(matching: phrase, project: project, semantic: mixed)
                guard !Task.isCancelled, token == refresh else { return }
                results = matches
            case .library:
                let saved = try await engine.items(project: project)
                guard !Task.isCancelled, token == refresh else { return }
                items = saved
            case .links(let id):
                let related = try await engine.links(to: id, project: project)
                guard !Task.isCancelled, token == refresh else { return }
                links = related
            }
        } catch {
            if !Task.isCancelled && token == refresh {
                results = []; items = []; links = []
                problem = L10n.text("读取知识库失败，请重试。")
            }
        }
    }

    private func chooseFile() {
        let formats = engine.adapters.flatMap(\.extensions).sorted().joined(separator: " · ")
        guard let url = RecallFilePanel.open(title: L10n.text("选择知识文件"), prompt: L10n.text("预览"), message: formats,
                                            resolveAliases: false).first else { return }
        guard let adapter = engine.adapters.first(where: { $0.extensions.contains(url.pathExtension.lowercased()) })
        else { problem = L10n.text("请选择支持的文件类型。"); return }
        saving = true
        Task {
            defer { saving = false }
            do {
                var preview = try await adapter.preview(url)
                preview.project = project
                draft = preview
                problem = nil
            } catch {
                problem = (error as? WorkspaceError)?.errorDescription ?? L10n.text("文件读取失败。")
            }
        }
    }

    private func commit(_ item: KnowledgeItem, remove: Bool) {
        saving = true
        Task {
            defer { saving = false }
            do {
                if remove { try await engine.remove(item) }
                else { _ = try await engine.save(item) }
                draft = nil
                load(.library)
            } catch {
                problem = (error as? WorkspaceError)?.errorDescription ?? L10n.text("保存失败，请重试。")
            }
        }
    }
}

struct KnowledgeEditor: View {
    let project: UUID?
    let pending: Binding<KnowledgeItem>
    let cancel: () -> Void
    let commit: (KnowledgeItem, Bool) -> Void
    @State private var deleting = false

    var body: some View {
        let item = pending.wrappedValue
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(item.kind == .memory ? L10n.text("记忆") : L10n.text("文件快照")).fontWeight(.medium)
                Spacer()
                if let project {
                    RecallSelect(title: L10n.text("范围"), selection: pending.project,
                                 options: [(nil, L10n.text("全局")), (Optional(project), L10n.text("当前项目"))], showsLabel: true)
                        .frame(width: 180)
                } else { Text(L10n.text("全局")).foregroundStyle(Palette.nav) }
                if item.revision > 0 {
                    RecallButton(L10n.text("移除")) { deleting = true }.buttonStyle(Pill())
                        .recallActionDialog(L10n.text("从知识库移除此项？"), isPresented: $deleting) {
                            RecallButton(L10n.text("移除"), role: .destructive) { commit(item, true) }
                        }
                }
                RecallButton(L10n.text("取消"), action: cancel).buttonStyle(Pill()).recallShortcut(.cancel)
                RecallButton(L10n.text("保存")) { commit(item, false) }.buttonStyle(PrimaryButton())
                    .recallShortcut(.submit)
            }
            RecallTextField(L10n.text("标题"), text: pending.title)
            RecallTextArea(title: L10n.text("正文"), text: pending.text)
        }
    }
}
