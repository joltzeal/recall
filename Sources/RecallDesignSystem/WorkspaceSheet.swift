import SwiftUI
import RecallContracts

struct WorkspaceSheet: View {
    let item: Sheet
    let model: Workbench
    @Binding var grouped: Bool
    let shortcutAvailable: Bool
    let clipAvailable: Bool
    let metrics: Metrics
    let desk: AssistantDesk?

    var body: some View {
        Group {
            switch item {
            case .edit(let draft):
                Editor(workspace: model.workspace, initial: draft, projects: model.projects,
                       collectionOnly: model.workspace[draft.id.feature]?.layout == .bookmarks,
                       credentialSaved: { model.sheet = nil; model.notice = L10n.text("凭据已保存") },
                       cancel: {
                           model.sheet = nil
                           if draft.id == model.project?.id { model.refresh() }
                       }, didSave: model.didSave)
            case .links(let row, let archive):
                RecordLinks(model: model, item: row, archive: archive)
            case .versions(let row, let archive):
                NoteHistory(model: model, current: row, archive: archive) { draft, revision in
                    model.beginNote(draft, restoredFrom: revision, current: row)
                }
            case .progress(let row):
                ProgressEditor(model: model, record: row)
            case .documentHistory(let row, let reader):
                DocumentHistory(model: model, project: row, reader: reader)
            case .updateDocument(let row):
                Editor(workspace: model.workspace, initial: Draft(editing: row), projects: model.projects,
                       documentUpdate: true, cancel: {
                           model.sheet = nil
                           model.refresh()
                       }, didSave: model.didSave)
            case .knowledge:
                if let engine = model.workspace.knowledge {
                    KnowledgeBrowser(model: model, engine: engine)
                }
            case .organize:
                InboxOrganizer(model: model)
            case .trash:
                TrashView(model: model)
            case .preferences(let page, let anchor):
                SettingsView(model: model, grouped: $grouped,
                             shortcutAvailable: shortcutAvailable, clipAvailable: clipAvailable,
                             metrics: metrics, desk: desk, selection: page, anchor: anchor,
                             webPolicy: model.workspace.webSettings.policy)
            }
        }.modalSurface()
    }
}

struct Launcher: View {
    let model: Workbench
    let metrics: Metrics
    @State private var query = ""
    @State private var type: FeatureID?
    @State private var project = SearchProject.all
    @State private var results = [WorkspaceRecord]()
    @State private var reasons = [RecordID: String]()
    @State private var documents = [CollaborationSource]()
    @State private var expanded: RecordID?
    @State private var documentsFailed = false
    @State private var matches = [PluginMatch]()
    @State private var pluginQuery: Request?
    @State private var pluginFailure = false
    @State private var index = 0
    @State private var loaded: Request?
    @State private var extending: Request?
    @State private var error: String?
    @FocusState private var focused: Bool

    private struct Request: Hashable {
        let query: String
        let type: FeatureID?
        let project: SearchProject
        let page: Workbench.Request
    }

    private var request: Request {
        Request(query: query, type: type, project: project, page: model.request)
    }

    var body: some View {
        let key = request
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                RecallSearchField(L10n.text("搜索记录和资料"), text: $query, size: .quick,
                                  loading: loaded != key || (error == nil && (pluginQuery != key || extending == key)), focus: $focused)
                    .recallSearchKeys { step in
                        guard loaded == request, error == nil else { return .handled }
                        let count = results.count + documents.count + (pluginQuery == request ? matches.count : 0)
                        index = max(0, min(count - 1, index + step))
                        return .handled
                    } submit: {
                        guard loaded == request, error == nil else { return }
                        if results.indices.contains(index) { model.open(results[index]) }
                        else if documents.indices.contains(index - results.count) {
                            toggle(documents[index - results.count], position: index)
                        } else if matches.indices.contains(index - results.count - documents.count) {
                            open(matches[index - results.count - documents.count])
                        }
                    }
                if model.workspace.knowledge != nil {
                    RecallButton(L10n.text("管理资料")) { model.sheet = .knowledge }.buttonStyle(Pill())
                }
                IconButton("X", L10n.text("关闭搜索"), size: 18) { model.searching = false }
                    .recallShortcut(.cancel)
            }
            .workspaceHeader(metrics)
            filters
            if loaded == key, error == nil, pluginQuery == key, extending != key,
               results.isEmpty, documents.isEmpty, matches.isEmpty {
                emptyResults
            } else {
                resultsList(key)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
            .recallAnimation(value: expanded)
            .onAppear { focused = true }
            .task(id: key) { await search(key) }
            .task(id: key) { await searchPlugins(key) }
    }

    @ViewBuilder private var emptyResults: some View {
        if type != nil || project != .all {
            EmptyState("Search", L10n.text("没有符合条件的记录"), hint: L10n.text("清除筛选后，在所有项目和类型中搜索。"), size: .page) {
                RecallButton(L10n.text("清除筛选")) {
                    type = nil
                    project = .all
                    focused = true
                }
            }
        } else if !query.isEmpty {
            EmptyState("Search", L10n.text("没有匹配的记录"), hint: L10n.text("试试其他关键词，或缩短搜索内容。"), size: .page) {
                RecallButton(L10n.text("清空搜索")) {
                    query = ""
                    focused = true
                }
            }
        } else {
            EmptyState("Search", L10n.text("还没有可搜索的记录"), hint: L10n.text("添加记录后，可以在这里搜索和打开。"), size: .page) {
                if model.workspace.feature(.tasks)?.writer != nil {
                    RecallButton { model.capture() } label: {
                        RecallLabel(L10n.text("快速记录"), symbol: "Plus")
                    }
                }
            }
        }
        searchWarnings
    }

    @ViewBuilder private var searchWarnings: some View {
        if loaded == request && documentsFailed {
            Text(L10n.text("记忆和文件暂时不可用")).font(ContentFont.caption).foregroundStyle(Palette.muted)
        }
        if pluginQuery == request && pluginFailure {
            Text(L10n.text("插件缓存暂时不可用")).font(ContentFont.caption).foregroundStyle(Palette.muted)
        }
    }

    private func resultsList(_ key: Request) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    if loaded == key, let error {
                        Text(error).padding()
                    } else if loaded?.page == key.page {
                        let projects = Dictionary(uniqueKeysWithValues: model.projects.map { ($0.id.key, $0) })
                        ForEach(Array(results.enumerated()), id: \.element.id) { position, row in
                            result(row, parent: row.projectID.flatMap { projects[$0] }, position: position).id(position)
                        }
                        ForEach(Array(documents.enumerated()), id: \.element.id) { offset, source in
                            documentResult(source, position: results.count + offset).id(results.count + offset)
                        }
                        if pluginQuery == key {
                            ForEach(Array(matches.enumerated()), id: \.offset) { position, match in
                                pluginResult(match, position: position).id(results.count + documents.count + position)
                            }
                        }
                    }
                    searchWarnings
                }
                .padding(.horizontal, metrics.rowMargin)
                .padding(.top, ControlMetrics.contentTop).padding(.bottom, ControlMetrics.readingBottom)
                .disabled(loaded != key)
                .accessibilityHidden(loaded != key)
            }.onChange(of: index) { _, new in
                proxy.scrollTo(new)
            }
        }.id(loaded)
    }

    private func searchPlugins(_ key: Request) async {
        guard !Task.isCancelled, request == key else { return }
        matches = []
        pluginQuery = nil
        pluginFailure = false
        defer { if !Task.isCancelled && request == key { pluginQuery = key } }
        guard key.type == nil, key.project == .all, !key.query.isEmpty,
              let host = model.workspace.externalPlugins else { return }
        do {
            try await Task.sleep(for: .milliseconds(180))
            var found = try await host.search(key.query)
            if found.isEmpty, key.query.count >= 4 {
                for term in SearchTerms.words(in: key.query).prefix(4) where term != key.query {
                    try Task.checkCancellation()
                    found = try await host.search(term)
                    if !found.isEmpty { break }
                }
            }
            if !Task.isCancelled && request == key { matches = found }
        } catch {
            if !Task.isCancelled && request == key { pluginFailure = true }
        }
    }

    private func open(_ match: PluginMatch) {
        guard loaded == request, error == nil, pluginQuery == request else { return }
        model.openPlugin(match.plugin, action: match.item)
    }

    private func pluginResult(_ match: PluginMatch, position: Int) -> some View {
        RecallButton { open(match) } label: {
            HStack(spacing: 12) {
                Glyph("puzzlepiece.extension", 16)
                Text(verbatim: match.item.title).frame(maxWidth: .infinity, alignment: .leading)
                Text(match.plugin.manifest.displayName).font(ContentFont.caption).foregroundStyle(Palette.muted)
            }.lineLimit(1).padding(.horizontal, ControlMetrics.inset).frame(height: metrics.row)
        }.buttonStyle(FlatButton(.fitted, selected: index == results.count + documents.count + position))
            .recallHelp(match.item.title)
    }

    private func toggle(_ source: CollaborationSource, position: Int) {
        guard loaded == request else { return }
        index = position
        expanded = expanded == source.id ? nil : source.id
    }

    private func documentResult(_ source: CollaborationSource, position: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            RecallButton { toggle(source, position: position) } label: {
                HStack(spacing: 12) {
                    Glyph("doc.text", 16)
                    Text(verbatim: source.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(L10n.text("资料")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    DisclosureGlyph(open: expanded == source.id)
                }.padding(.horizontal, ControlMetrics.inset).frame(height: metrics.row)
            }.buttonStyle(FlatButton(.fitted, selected: index == position))
                .recallHelp(source.title)
            if expanded == source.id {
                Text(verbatim: source.text).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).padding(12)
            }
        }
    }

    private func result(_ row: WorkspaceRecord, parent: WorkspaceRecord?, position: Int) -> some View {
        let owner = model.workspace[row.id.feature]
        return RecallButton {
            if loaded == request { model.open(row) }
        } label: {
            HStack(spacing: 12) {
                if owner?.layout == .projects {
                    Glyph.mark(row.glyph, 16)
                } else {
                    Glyph(owner?.glyph ?? "FileText", 16)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.title)
                    if let reason = reasons[row.id] {
                        Text(verbatim: reason).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                if project == .all, let parent {
                    HStack(spacing: 6) {
                        Glyph.mark(parent.glyph, 14)
                        Text(parent.title).font(ContentFont.caption).foregroundStyle(Palette.nav)
                    }.frame(maxWidth: metrics.agendaProjectWidth, alignment: .trailing).recallHelp(parent.title)
                }
                Text(owner?.label ?? "").font(ContentFont.caption).foregroundStyle(Palette.muted).fixedSize()
            }.lineLimit(1).padding(.horizontal, ControlMetrics.inset)
                .frame(height: reasons[row.id] == nil ? metrics.row : metrics.noteRow)
        }.buttonStyle(FlatButton(.fitted, selected: index == position))
            .recallHelp(row.title)
            .recallContextMenu {
                if loaded == request { MoveToTrashButton(model: model, row: row) }
            }
    }

    private var filters: some View {
        HStack(spacing: 4) {
            RecallSelect(title: L10n.text("项目"), selection: $project,
                         options: [(.all, L10n.text("全部项目")), (.unassigned, L10n.text("未归类"))]
                             + model.projects.map { (SearchProject.project($0.id.key), $0.title) })
                .frame(maxWidth: 195, alignment: .leading).lineLimit(1)
                .onChange(of: project) { focused = true }
            Spacer(minLength: 4)
            RecallTab(title: L10n.text("全部类型"), selected: type == nil) { type = nil }
            ForEach(model.workspace.features.filter(\.searchable)) { feature in
                RecallTab(title: feature.label, selected: type == feature.id) { type = feature.id }
            }
        }.padding(.horizontal, metrics.inset).frame(height: ControlMetrics.tabBar)
            .onChange(of: type) { focused = true }
    }

    private func search(_ key: Request) async {
        guard !Task.isCancelled, key == request else { return }
        // Keep the last list in place during typing. Only the current request accepts input.
        extending = nil
        expanded = nil
        documentsFailed = false
        index = 0
        error = nil
        do {
            if !key.query.isEmpty { try await Task.sleep(for: .milliseconds(60)) }
            let found = try await model.workspace.recall(key.query, type: key.type, project: key.project,
                                                        context: model.knowledgeProject)
            guard key == request && !Task.isCancelled else { return }
            results = found.records
            reasons = found.reasons
            documents = found.documents
            documentsFailed = found.documentsFailed
            loaded = key
            if key.query.count >= 4, found.records.isEmpty, found.documents.isEmpty,
               model.workspace.knowledge?.supportsEmbedding == true {
                extending = key
                defer { if !Task.isCancelled && key == request { extending = nil } }
                try await Task.sleep(for: .milliseconds(300))
                let extended = try? await model.workspace.recall(key.query, type: key.type, project: key.project,
                                                                  context: model.knowledgeProject, semantic: true)
                guard key == request && !Task.isCancelled, let extended else { return }
                results = extended.records
                reasons = extended.reasons
            }
        } catch {
            guard key == request && !Task.isCancelled else { return }
            results = []
            documents = []
            self.error = L10n.text("搜索失败，请重新搜索。")
        }
        loaded = key
    }
}
