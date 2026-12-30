import SwiftUI
import RecallContracts

private struct NoteFilters: View {
    let model: Workbench
    let select: (() -> Void)?

    var body: some View {
        let route = model.route
        let project = model.projects.first { $0.id.key == route.noteProject }
        var seen = Set<String>()
        let tags = model.rows.flatMap(\.noteTags).filter { seen.insert($0.lowercased()).inserted }.sorted()
        let kind = route.noteKind.map { $0 == .quick ? L10n.text("速记") : L10n.text("文章") }
        let filters = [kind, route.tab == .pinned ? L10n.text("置顶") : nil,
                       route.noteProject == nil ? nil : project?.title ?? L10n.text("项目已失效"),
                       route.noteTag.map { "#" + $0 }].compactMap { $0 }
        let title = filters.isEmpty ? L10n.text("全部笔记") : filters.joined(separator: " · ")
        RecallIconMenu(title: L10n.text("筛选与整理笔记 · ") + title, symbol: "slider.horizontal.3",
                       tint: filters.isEmpty ? Palette.secondary : Palette.focus) {
            if let select {
                RecallButton(L10n.text("多选整理"), action: select)
                Divider()
            }
            RecallButton(L10n.text("清除筛选")) { model.filterNotes { $0.clearFilters() } }
                .disabled(!route.hasFilters)
            RecallMenuOptions(L10n.text("笔记类型"), selection: Binding(
                get: { model.route.noteKind },
                set: { kind in model.filterNotes { $0.noteKind = kind } }
            )) {
                Text(L10n.text("全部")).tag(NoteKind?.none)
                Text(L10n.text("速记")).tag(Optional(NoteKind.quick))
                Text(L10n.text("文章")).tag(Optional(NoteKind.article))
            }
            RecallMenuToggle(L10n.text("仅看置顶"), isOn: Binding(get: { route.tab == .pinned }, set: { pinned in
                model.filterNotes { $0.tab = pinned ? .pinned : .all }
            }))
            Divider()
            RecallSubmenu(L10n.text("项目")) {
                RecallMenuOptions(L10n.text("项目"), selection: Binding(
                    get: { route.noteProject },
                    set: { value in model.filterNotes { $0.noteProject = value } }
                )) {
                    Text(L10n.text("全部项目")).tag(UUID?.none)
                    if let id = route.noteProject, project == nil {
                        Text(L10n.text("项目已失效")).tag(Optional(id)).disabled(true)
                    }
                    ForEach(model.projects) { item in Text(item.title).tag(Optional(item.id.key)) }
                }
            }
            RecallSubmenu(L10n.text("标签")) {
                RecallMenuOptions(L10n.text("标签"), selection: Binding(
                    get: { route.noteTag },
                    set: { value in model.filterNotes { $0.noteTag = value } }
                )) {
                    Text(L10n.text("全部标签")).tag(String?.none)
                    if let tag = route.noteTag, !tags.contains(tag) {
                        Text(verbatim: tag).tag(Optional(tag)).disabled(true)
                    }
                    ForEach(tags, id: \.self) { tag in Text(verbatim: tag).tag(Optional(tag)) }
                }
            }
        }
        .accessibilityValue(title)
    }
}

enum NoteGroup: Int, CaseIterable {
    case pinned, today, yesterday, lastWeek, older

    var title: String {
        switch self {
        case .pinned: L10n.text("置顶")
        case .today: L10n.text("今天")
        case .yesterday: L10n.text("昨天")
        case .lastWeek: L10n.text("过去 7 天")
        case .older: L10n.text("更早")
        }
    }

    static func sections(_ notes: [WorkspaceRecord], now: Date = .now,
                         calendar: Calendar = .current) -> [Self: [WorkspaceRecord]] {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let week = calendar.date(byAdding: .day, value: -6, to: today) ?? yesterday
        return Dictionary(grouping: notes) { note in
            if note.pinned { return .pinned }
            guard let date = note.updated else { return .older }
            if date >= today { return .today }
            if date >= yesterday { return .yesterday }
            return date >= week ? .lastWeek : .older
        }
    }
}

extension Workbench {
    var libraryNotes: [WorkspaceRecord] {
        let notes = route.filtered(rows)
        return notes.filter(\.pinned) + notes.filter { !$0.pinned }
    }
}

struct NoteLibrary: View {
    let model: Workbench
    let feature: Feature
    let metrics: Metrics
    @State private var externalRows = [WorkspaceRecord]()
    @State private var loadFailed = false

    var body: some View {
        let notes = model.inNoteLibrary ? model.libraryNotes : externalRows
        let canSelect = model.inNoteLibrary && !model.loading && !model.busy &&
            model.overlay == nil && !model.searching
        HStack(spacing: 0) {
            if !model.inNoteLibrary {
                NoteDirectory(model: model, feature: feature, metrics: metrics, notes: notes, loadFailed: loadFailed)
                    .frame(width: metrics.noteListWidth)
                Palette.divider.frame(width: ControlMetrics.hairline)
            }
            VStack(spacing: 0) {
                if model.inNoteLibrary {
                    NoteActions(model: model, feature: feature, metrics: metrics)
                    WorkspacePageError(model: model, metrics: metrics)
                }
                if let session = model.noteSession {
                    NoteEditorHost(workspace: model.workspace, session: session, projects: model.projects,
                                   metrics: metrics, cancel: { model.finishNote(session) },
                                   didSave: { model.finishNote(session, saved: $0) },
                                   inLibrary: model.inNoteLibrary,
                                   updated: notes.first { $0.id == session.original.id }?.updated)
                        .id(ObjectIdentifier(session))
                } else if model.loading {
                    RecallLoading(L10n.text("正在读取笔记"), delayed: true).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if model.route.hasFilters && notes.isEmpty {
                    EmptyState("Search", L10n.text("没有符合条件的笔记"), size: .page) {
                        RecallButton(L10n.text("清除筛选")) { model.filterNotes { $0.clearFilters() } }
                    }
                } else {
                    Spacer()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .task(id: model.request) {
            guard !model.inNoteLibrary else { return }
            do {
                let result = try await feature.reader.list(query: "")
                guard !Task.isCancelled else { return }
                externalRows = result.filter(\.pinned) + result.filter { !$0.pinned }
                loadFailed = false
            } catch {
                if !Task.isCancelled { loadFailed = true }
            }
        }
        .onChange(of: notes, initial: true) {
            if canSelect { model.selectLibraryNote(from: notes) }
        }
        .onChange(of: canSelect && model.noteSession == nil, initial: true) {
            if canSelect && model.noteSession == nil { model.selectLibraryNote(from: notes) }
        }
    }
}

struct NoteDirectory: View {
    let model: Workbench
    let feature: Feature
    let metrics: Metrics
    let notes: [WorkspaceRecord]
    var loadFailed = false
    var back: (() -> Void)?
    @State private var showSearch = false
    @State private var selecting = false
    @State private var selection = Set<RecordID>()
    @State private var query = ""
    @State private var matches: Set<RecordID>?
    @State private var searchFailed = false
    @State private var cursor: RecordID?
    @FocusState private var searching: Bool

    private struct SearchRequest: Equatable {
        let page: Workbench.Request
        let text: String
    }

    private var search: SearchRequest {
        SearchRequest(page: model.request, text: query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        let visible = search.text.isEmpty ? notes : notes.filter { matches?.contains($0.id) == true }
        VStack(spacing: 0) {
            if let back {
                directoryHeader(back: back, visible: visible)
                if showSearch { searchField(visible) }
                if selecting { controls(visible) }
            } else {
                listHeader
                searchField(visible)
                controls(visible)
            }
            noteList(visible)
        }
        .task(id: search) { await lookup(search) }
        .onChange(of: visible) {
            selection.formIntersection(visible.map(\.id))
            if visible.isEmpty { selecting = false }
            cursor = nil
        }
        .onChange(of: model.noteSession?.original.id) {
            selecting = false
            selection.removeAll()
            if model.noteSession?.draft.expectedRevision == nil { query = "" }
        }
    }

    private func directoryHeader(back: @escaping () -> Void, visible: [WorkspaceRecord]) -> some View {
        let canSelect = feature.compose != nil && !visible.isEmpty
        return HStack(spacing: 0) {
            RecallButton(action: back) {
                HStack(spacing: ControlMetrics.labelSpacing) {
                    Glyph("chevron.left", 11).foregroundStyle(Palette.secondary)
                    Text(feature.label).font(ContentFont.title).lineLimit(1)
                }
                .padding(.horizontal, metrics.compactNoteList ? ControlMetrics.noteItemGap : ControlMetrics.labelSpacing)
                .frame(height: ControlMetrics.height)
            }
            .buttonStyle(FlatButton(.fitted))
            .fixedSize()
            .recallHelp(L10n.text("返回工作台"))
            .accessibilityLabel(L10n.text("返回工作台"))
            Spacer(minLength: 0).frame(height: metrics.navHeading).background(WindowDragArea())
            IconButton("Search", L10n.text("搜索笔记"), size: 14, box: .compact, shortcut: "⌘ F") {
                if showSearch && searching {
                    query = ""
                    showSearch = false
                } else {
                    showSearch = true
                    searching = true
                }
            }
            .keyboardShortcut("f")
            if !model.route.hasFilters && search.text.isEmpty {
                NewNoteFolderButton(model: model)
            }
            NoteFilters(model: model, select: canSelect ? { selecting = true } : nil)
        }
        .padding(.horizontal, metrics.navInset)
    }

    private var listHeader: some View {
        HStack(spacing: ControlMetrics.labelSpacing) {
            RecallLabel(feature.label, symbol: feature.glyph, size: 16)
                .font(ContentFont.title).fixedSize()
            Spacer(minLength: 0).frame(height: ControlMetrics.titleBar).background(WindowDragArea())
            if feature.writer != nil {
                IconButton("SquarePen", L10n.text("新建笔记"), size: 16, tint: Palette.ink) { model.create(.notes) }
            }
        }
        .workspaceHeader(metrics)
    }

    private func searchField(_ notes: [WorkspaceRecord]) -> some View {
        RecallSearchField(L10n.text("搜索笔记"), text: $query, loading: !search.text.isEmpty && matches == nil,
                          focus: $searching)
            .overlay(alignment: .trailing) {
                if query.isEmpty && !searching {
                    KeyHint(text: "⌘ F").padding(.trailing, ControlMetrics.inset).allowsHitTesting(false)
                }
            }
            .background {
                if back == nil {
                    RecallButton(L10n.text("搜索笔记")) { searching = true }
                        .keyboardShortcut("f").opacity(0).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .recallSearchKeys { delta in
                guard !notes.isEmpty, !selecting, !search.text.isEmpty else { return .ignored }
                let index = notes.firstIndex { $0.id == cursor } ?? (delta > 0 ? -1 : notes.count)
                cursor = notes[min(notes.count - 1, max(0, index + delta))].id
                return .handled
            } submit: {
                guard !selecting, let row = notes.first(where: { $0.id == cursor }) ?? notes.first else { return }
                searching = false
                if model.noteSession?.original.id != row.id { open(row) }
            }
            .onExitCommand {
                query = ""
                searching = false
                showSearch = false
            }
            .padding(.horizontal, metrics.navInset)
            .padding(.top, back == nil ? ControlMetrics.contentTop : 0)
            .padding(.bottom, ControlMetrics.inset)
    }

    private func lookup(_ request: SearchRequest) async {
        matches = nil
        searchFailed = false
        guard !request.text.isEmpty else { return }
        do {
            try await Task.sleep(for: .milliseconds(150))
            let results = try await feature.reader.list(query: request.text)
            guard !Task.isCancelled, request == search else { return }
            matches = Set(results.map(\.id))
        } catch {
            guard !Task.isCancelled, request == search else { return }
            searchFailed = true
            matches = []
        }
    }

    private func open(_ row: WorkspaceRecord) {
        model.beginNote(Draft(editing: row), preview: model.inNoteLibrary)
    }

    private var compactRows: Bool { model.inNoteLibrary && search.text.isEmpty }
    private var rowHeight: CGFloat { compactRows ? NoteTheme.treeRow : metrics.noteRow }

    private func noteList(_ notes: [WorkspaceRecord]) -> some View {
        let projects = Dictionary(uniqueKeysWithValues: model.projects.map { ($0.id.key, $0.title) })
        let selected = model.noteSession?.original.id
        let grouped = model.inNoteLibrary && !selecting && !model.route.hasFilters && search.text.isEmpty
        let folders = grouped ? model.noteFolders : []
        let ids = Set(folders.map(\.id))
        let groups = Dictionary(grouping: notes) { row in
            row.noteFolderID.flatMap { ids.contains($0) ? $0 : nil }
        }
        let sections = NoteGroup.sections(groups[nil] ?? [])
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: compactRows ? NoteTheme.treeGap : ControlMetrics.noteItemGap) {
                    if loadFailed || searchFailed {
                        RecallButton(L10n.text("重试加载笔记")) { model.refresh() }
                    } else if notes.isEmpty && !search.text.isEmpty && matches != nil {
                        Text(L10n.text("没有匹配的笔记")).foregroundStyle(Palette.muted)
                            .font(ContentFont.caption).padding(.top, ControlMetrics.contentTop)
                    }
                    if let session = model.noteSession, session.original.expectedRevision == nil, search.text.isEmpty {
                        let folder = folders.first { $0.id.uuidString == session.draft.values["noteFolderID"] }
                        let draft = DraftRow(session: session, height: rowHeight, compact: compactRows, folderName: folder?.name)
                        if session.dirty && model.inNoteLibrary && !selecting {
                            draft.draggable(NoteDrag(scope: model.noteDragScope, source: .draft(session.original.id)))
                                .modifier(NoteDrop(model: model, target: .draft(session.original.id)))
                        } else {
                            draft
                        }
                    }
                    ForEach(folders) { folder in
                        let members = groups[folder.id] ?? []
                        NoteFolderRow(model: model, folder: folder, members: members,
                                      project: folder.projectID.flatMap { projects[$0] })
                        if model.expandedNoteFolders.contains(folder.id) {
                            noteRows(members, selected: selected, inset: NoteTheme.treeIndent)
                        }
                    }
                    ForEach(NoteGroup.allCases, id: \.self) { group in
                        if let members = sections[group] {
                            HStack(spacing: ControlMetrics.labelSpacing) {
                                if group == .pinned { Glyph("Pin", 12) }
                                Text(group.title)
                                Spacer()
                            }
                            .font(ContentFont.heading).foregroundStyle(Palette.muted)
                            .padding(.horizontal, ControlMetrics.inset)
                            .frame(height: ControlMetrics.sectionHeight)
                            noteRows(members, selected: selected, inset: 0)
                        }
                    }
                }.padding(.horizontal, metrics.navInset).padding(.bottom, ControlMetrics.contentTop)
            }
            .onChange(of: selected, initial: true) {
                if let selected { proxy.scrollTo(selected) }
            }
            .onChange(of: notes.first?.id) {
                if search.text.isEmpty, let selected { proxy.scrollTo(selected) }
            }
            .onChange(of: cursor) { if let cursor { proxy.scrollTo(cursor) } }
            .onChange(of: model.noteSession?.original.values["noteFolderID"], initial: true) { _, key in
                if let key, let id = UUID(uuidString: key) {
                    model.expandedNoteFolders.insert(id)
                }
            }
        }
    }

    private func noteRows(_ notes: [WorkspaceRecord], selected: RecordID?, inset: CGFloat) -> some View {
        ForEach(notes) { row in
            let label = Group {
                if !selecting, selected == row.id, let session = model.noteSession, session.dirty {
                    DraftRow(session: session, height: rowHeight, compact: compactRows)
                } else {
                    note(row, active: selected == row.id)
                }
            }
            .overlay {
                if searching && cursor == row.id {
                    RoundedRectangle(cornerRadius: ControlMetrics.rowRadius)
                        .strokeBorder(Palette.focus).allowsHitTesting(false)
                }
            }
            .padding(.leading, inset)
            if model.inNoteLibrary && !selecting {
                label.draggable(NoteDrag(scope: model.noteDragScope, source: .note(row.id, row.revision)))
                    .modifier(NoteDrop(model: model, target: .note(row)))
                    .id(row.id)
            } else {
                label.id(row.id)
            }
        }
    }

    private func controls(_ visible: [WorkspaceRecord]) -> some View {
        let chosen = visible.filter { selection.contains($0.id) }
        return HStack(spacing: 2) {
            if selecting {
                RecallButton(L10n.text("取消")) {
                    selecting = false
                    selection.removeAll()
                }
                Spacer(minLength: 0)
                if feature.writer?.trash != nil {
                    IconButton("trash", L10n.text("移到废纸篓"), size: 14, box: .compact) {
                        model.moveToTrash(chosen)
                    }.disabled(chosen.isEmpty)
                }
                RecallButton(L10n.text("整理 (%@)", "\(chosen.count)")) {
                    do {
                        guard let compose = feature.compose else { return }
                        model.beginNote(try compose(chosen))
                    } catch { model.error = error.localizedDescription }
                }.disabled(chosen.isEmpty).recallHelp(L10n.text("合并为新笔记"))
            } else {
                Text(L10n.text("全部笔记 · %@", "\(visible.count)"))
                Spacer()
            }
        }
        .buttonStyle(FlatButton(.compact)).font(ContentFont.caption).foregroundStyle(Palette.secondary)
        .lineLimit(1).padding(.horizontal, metrics.rowMargin).frame(height: ControlMetrics.tabBar)
    }

    private func note(_ row: WorkspaceRecord, active: Bool) -> some View {
        let checked = selection.contains(row.id)
        let suppressActions = selecting || !model.inNoteLibrary
        let preview = [row.value("summary"), row.value("insight"), row.subtitle].first { !$0.isEmpty } ?? ""
        return RecordLine(model: model, row: row, inset: ControlMetrics.chipInset, height: rowHeight,
                          selecting: suppressActions, sidebarTint: Palette.secondary, actionsOnLastLine: !compactRows) { actionWidth in
            RecallButton {
                if selecting {
                    if !selection.insert(row.id).inserted { selection.remove(row.id) }
                } else if !active {
                    open(row)
                }
            } label: {
                HStack(spacing: ControlMetrics.labelSpacing) {
                    if selecting { RecallCheckmark(isOn: checked) }
                    if compactRows {
                        if !selecting { Glyph.mark(row.noteKind == .quick ? "Pencil" : "FileText", 14) }
                        Text(verbatim: NoteMarkdown.excerpt(row.title))
                            .font(active ? ContentFont.heading : ContentFont.record)
                            .foregroundStyle(active ? Palette.ink : Palette.glassLabel)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if row.pinned && actionWidth == 0 { Glyph("Pin", 12).foregroundStyle(Palette.muted) }
                    } else {
                        NoteRowLabel(title: row.title, preview: preview)
                    }
                    if !compactRows, !metrics.compactNoteList, let archive = model.workspace.noteArchive {
                        NoteThumbnail(row: row, archive: archive)
                            .opacity(!suppressActions && actionWidth > 0 ? 0 : 1)
                            .frame(minWidth: suppressActions ? 0 : actionWidth)
                    } else if !suppressActions && actionWidth > 0 {
                        Spacer().frame(width: actionWidth)
                    }
                }
                .padding(.horizontal, ControlMetrics.inset)
                .frame(height: rowHeight)
            }.buttonStyle(FlatButton(.row, selected: selecting ? checked : active)).recallHelp(row.title)
        }
        .font(ContentFont.caption).lineLimit(1)
    }
}

private struct DraftRow: View {
    let session: NoteEditSession
    let height: CGFloat
    let compact: Bool
    var folderName: String?

    var body: some View {
        let title = session.draft.values["title"] ?? ""
        let body = session.draft.values["body"] ?? ""
        let lines = body.prefix(240).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let first = lines.first ?? L10n.text("新建笔记")
        let preview = lines.dropFirst(title.isEmpty ? 1 : 0).first ?? ""
        HStack(spacing: ControlMetrics.labelSpacing) {
            if compact {
                Glyph.mark("Pencil", 14)
                Text(verbatim: title.isEmpty ? first : title).font(ContentFont.heading)
                    .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                NoteRowLabel(title: title.isEmpty ? first : title, preview: preview)
            }
            if let folderName { Glyph("Folder", 13).recallHelp(folderName) }
            Text(L10n.text("草稿")).font(ContentFont.small).foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, ControlMetrics.inset)
        .frame(height: height)
        .background(Palette.selected, in: RoundedRectangle(cornerRadius: ControlMetrics.radius))
        .id(session.original.id)
    }
}

private struct NoteRowLabel: View {
    let title: String
    let preview: String

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
            Text(verbatim: NoteMarkdown.excerpt(title))
                .font(ContentFont.heading).foregroundStyle(Palette.ink)
                .lineLimit(preview.isEmpty ? 2 : 1)
            if !preview.isEmpty {
                Text(verbatim: NoteMarkdown.excerpt(preview))
                    .font(ContentFont.caption).foregroundStyle(Palette.secondary).lineLimit(1)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
