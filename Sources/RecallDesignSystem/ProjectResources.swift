import SwiftUI
import RecallContracts

struct ProjectResourceFilter: Equatable {
    enum Kind { case all, notes, bookmarks }
    enum Origin: String, CaseIterable {
        case all = "全部关联"
        case manual = "手动与已确认"
        case automatic = "自动关联"
    }

    var kind = Kind.all
    var origin = Origin.all
    var query = ""

    func results(in rows: [WorkspaceRecord], project: UUID, workspace: Workspace)
        -> (visible: [WorkspaceRecord], notes: Int, bookmarks: Int) {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var notes = 0
        var bookmarks = 0
        var visible = [WorkspaceRecord]()
        for row in rows {
            let note = workspace[row.id.feature]?.layout == .notes
            guard matches(row, project: project, term: term, note: note) else { continue }
            if note { notes += 1 } else { bookmarks += 1 }
            if kind == .all || kind == (note ? .notes : .bookmarks) { visible.append(row) }
        }
        return (visible, notes, bookmarks)
    }

    private func matches(_ row: WorkspaceRecord, project: UUID, term: String, note: Bool) -> Bool {
        if origin != .all {
            let automatic = row.resourceOrigin(in: project) == .automatic
            guard automatic == (origin == .automatic) else { return false }
        }
        if term.isEmpty { return true }
        if row.title.localizedStandardContains(term) || row.subtitle.localizedStandardContains(term) { return true }
        let keys = ["summary", "insight", "annotation",
                    "thought", "url", "meta.site", "meta.author", "assetName", "providerTitle",
                    "providerSubtitle", "sourceDescription", "body"]
        if keys.contains(where: { row.values[$0]?.localizedStandardContains(term) == true }) { return true }
        let tag = String(term.drop(while: { $0 == "#" || $0 == "＃" }))
        let tags = note ? row.noteTags : row.collectionTags
        return !tag.isEmpty && tags.contains { $0.localizedStandardContains(tag) }
    }
}

extension WorkspaceRecord {
    func resourceOrigin(in project: UUID) -> ResourceLink.Origin? {
        resourceLinks.first { $0.id == project }?.origin
    }

    func projectExcerpt(title: String, note: Bool) -> String {
        let candidates = note ? [value("summary"), value("insight"), subtitle]
            : [value("annotation"), value("thought"), value("summary")]
        for source in candidates where !source.isEmpty {
            let text = NoteMarkdown.excerpt(source)
            if !text.isEmpty && text != title { return text }
        }
        guard !note else { return "" }
        let excerpt = NoteMarkdown.excerpt(cardExcerpt)
        if !excerpt.isEmpty && excerpt != title { return excerpt }
        let address = value("url")
        return address == title ? "" : address.removingPercentEncoding ?? address
    }
}

extension PageContent {
    @ViewBuilder func resourcePage(_ project: WorkspaceRecord) -> some View {
        @Bindable var model = model
        let filter = model.route.resourceFilter
        let data = resources
        let results = filter.results(in: data, project: project.id.key, workspace: model.workspace)
        VStack(alignment: .leading, spacing: ControlMetrics.boardGap) {
            if !data.isEmpty {
                HStack(spacing: ControlMetrics.inset) {
                    RecallSegmentedControl(title: L10n.text("资料类型"), selection: $model.route.resourceFilter.kind, options: [
                        (.all, L10n.text("全部 %@", "\(results.notes + results.bookmarks)")), (.notes, L10n.text("笔记 %@", "\(results.notes)")),
                        (.bookmarks, L10n.text("收藏 %@", "\(results.bookmarks)"))
                    ]).fixedSize().monospacedDigit()
                    Spacer(minLength: 0)
                    RecallButton(L10n.text("匹配历史收藏…")) { model.collectionPanel = .history(project) }
                        .foregroundStyle(Palette.secondary)
                    RecallButton { model.create(.bookmarks) } label: {
                        RecallLabel(L10n.text("添加收藏"), symbol: "Bookmark")
                    }.buttonStyle(Pill())
                }
                HStack(spacing: ControlMetrics.inset) {
                    RecallSearchField(L10n.text("搜索标题、笔记、标签或来源"), text: $model.route.resourceFilter.query, size: .compact)
                    RecallSelect(title: L10n.text("关联方式"), selection: $model.route.resourceFilter.origin,
                                 options: ProjectResourceFilter.Origin.allCases.map { ($0, $0.localizedLabel) },
                                 symbol: "line.3.horizontal.decrease").fixedSize()
                    if let desk = credentialDesk {
                        let label = desk.unlocked ? L10n.text("凭据 %@", "\(desk.related(to: project.id.key).count)") : L10n.text("凭据")
                        RecallButton { showCredentials.toggle() } label: {
                            RecallLabel(label, symbol: desk.unlocked ? "lock.open" : "lock")
                        }.buttonStyle(Pill(selected: showCredentials)).recallHelp(L10n.text("项目凭据")).fixedSize()
                            .accessibilityValue(showCredentials ? L10n.text("已展开") : L10n.text("已收起"))
                    }
                }
            }
        }
        .font(ContentFont.caption)
        .padding(.horizontal, metrics.inset)
        .onChange(of: filter) { model.route.scroll = nil }
        if showCredentials || data.isEmpty {
            projectCredentials(project, inline: false)
                .padding(.top, data.isEmpty ? 0 : ControlMetrics.contentTop)
        }
        if data.isEmpty {
            EmptyState("FileText", L10n.text("还没有项目资料")) { resourceCreation(project) }
        } else if results.visible.isEmpty {
            EmptyState("Search", L10n.text("没有符合条件的资料")) {
                RecallButton(L10n.text("清除筛选")) { model.route.resourceFilter = ProjectResourceFilter() }
            }.padding(.top, ControlMetrics.readingGap)
        } else {
            LazyVGrid(columns: projectColumns, spacing: ControlMetrics.boardGap) {
                ForEach(results.visible) { item in
                    resourceCard(item, project: project.id.key).id(item.id)
                }
            }
            .padding(.horizontal, metrics.inset)
            .padding(.top, ControlMetrics.sectionGap)
        }
    }

    func resourceCreation(_ project: WorkspaceRecord) -> some View {
        HStack(spacing: ControlMetrics.inset) {
            createButton(L10n.text("写笔记"), .notes)
            createButton(L10n.text("添加收藏"), .bookmarks).buttonStyle(Pill())
            RecallButton(L10n.text("匹配历史收藏…")) { model.collectionPanel = .history(project) }.buttonStyle(Pill())
        }
    }

    @ViewBuilder func recentResources(_ project: WorkspaceRecord) -> some View {
        let data = resources
        if let latest = data.first {
            let notes = data.count { model.workspace[$0.id.feature]?.layout == .notes }
            let other = data.first { $0.id.feature != latest.id.feature } ?? data.dropFirst().first
            VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                HStack(spacing: ControlMetrics.labelSpacing) {
                    RecallButton { resourcesExpanded.toggle() } label: {
                        HStack(spacing: ControlMetrics.labelSpacing) {
                            Text(L10n.text("项目资料")).font(ContentFont.panelTitle)
                            Text(L10n.text("笔记 %@ · 收藏 %@", "\(notes)", "\(data.count - notes)")).monospacedDigit().foregroundStyle(Palette.muted)
                            DisclosureGlyph(open: resourcesExpanded)
                        }
                    }
                    .padding(.leading, -ControlMetrics.inset)
                    .accessibilityValue(resourcesExpanded ? L10n.text("已展开") : L10n.text("已收起"))
                    resourceButtons()
                    Spacer(minLength: 0)
                    RecallButton(L10n.text("查看全部")) {
                        model.route.resourceFilter = ProjectResourceFilter()
                        model.route.scroll = nil
                        model.route.tab = .resources
                    }.buttonStyle(Pill(compact: true))
                }.font(ContentFont.caption).frame(height: ControlMetrics.sectionHeight)
                if resourcesExpanded {
                    HStack(spacing: ControlMetrics.boardGap) {
                        ForEach([latest, other].compactMap { $0 }) { item in
                            resourceCard(item, project: project.id.key).id(item.id)
                        }
                    }
                }
            }.recallAnimation(value: resourcesExpanded)
        } else {
            heading(L10n.text("项目资料"), inline: true) { resourceCreation(project) }
        }
    }

    private func resourceCard(_ row: WorkspaceRecord, project: UUID) -> some View {
        let note = model.workspace[row.id.feature]?.layout == .notes
        return RecordLine(model: model, row: row, inset: ControlMetrics.inset,
                          height: ControlMetrics.resourceCardHeight, actionsOnLastLine: true,
                          taskProject: note ? project : nil) { actionWidth in
            RecallButton { openRecord(row) } label: {
                ProjectResourceLabel(model: model, row: row, project: project, note: note, actionWidth: actionWidth)
            }
            .buttonStyle(FlatButton(.chip))
            .recallHelp(row.title)
        }
    }
}

private struct ProjectResourceLabel: View {
    let model: Workbench
    let row: WorkspaceRecord
    let project: UUID
    let note: Bool
    let actionWidth: CGFloat
    @Environment(\.displayScale) private var scale
    @State private var screenshot: CGImage?

    var body: some View {
        let collection = note ? nil : CollectionPresentation(row)
        let title = collection?.title ?? NoteMarkdown.excerpt(row.title)
        let excerpt = row.projectExcerpt(title: title, note: note)
        let origin = row.resourceOrigin(in: project)
        let tags = collection?.tags ?? row.noteTags
        let source = collection.map { $0.source == title ? row.collectionKind.label : $0.source }
        VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            HStack(spacing: ControlMetrics.labelSpacing) {
                Glyph(note ? "FileText" : row.collectionKind.symbol, 14)
                Text(verbatim: source ?? row.noteKind.label)
                    .lineLimit(1).truncationMode(.middle)
                if row.pinned {
                    Glyph("pin.fill", 11).foregroundStyle(Palette.gold).accessibilityLabel(L10n.text("已置顶"))
                }
                Spacer(minLength: 0)
                if let updated = row.updated {
                    Text(updated, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                        .monospacedDigit().foregroundStyle(Palette.muted).fixedSize()
                }
            }.foregroundStyle(Palette.icon)
            HStack(alignment: .top, spacing: ControlMetrics.fieldInset) {
                VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                    Text(verbatim: title).font(ContentFont.title).lineLimit(excerpt.isEmpty ? 3 : 2)
                        .truncationMode(row.values["assetName"] == nil ? .tail : .middle)
                        .foregroundStyle(Palette.ink).layoutPriority(1)
                    if !excerpt.isEmpty {
                        Text(verbatim: excerpt).font(ContentFont.record).foregroundStyle(Palette.secondary)
                            .lineSpacing(3).lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if note ? row.imageID != nil : row.values["previewAspect"] != nil {
                    thumbnail
                        .frame(width: ControlMetrics.resourceThumbnail, height: ControlMetrics.resourceThumbnail)
                        .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.radius))
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack(spacing: ControlMetrics.inset) {
                if let origin {
                    Text(origin == .automatic ? L10n.text("自动关联") : origin == .accepted ? L10n.text("已确认") : L10n.text("手动关联"))
                        .foregroundStyle(origin == .automatic ? Palette.focus : Palette.nav).fixedSize()
                } else if row.projectID != project {
                    RecallLabel(L10n.text("关联记录"), symbol: "Link2", size: 12).fixedSize()
                }
                if !tags.isEmpty {
                    Text(verbatim: tags.prefix(3).map { "#" + $0 }.joined(separator: "  "))
                        .lineLimit(1)
                } else if let size = collection?.facts.first(where: { $0.key == "size" }) {
                    Text(verbatim: size.text).lineLimit(1)
                } else if row.imageID != nil {
                    RecallLabel(L10n.text("含截图"), symbol: "photo", size: 12)
                }
            }
            .foregroundStyle(Palette.muted)
            .padding(.trailing, actionWidth)
            .frame(minHeight: ControlMetrics.checkSize)
        }
        .font(ContentFont.caption).multilineTextAlignment(.leading)
        .padding(ControlMetrics.projectCardInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: ControlMetrics.resourceCardHeight)
    }

    @ViewBuilder private var thumbnail: some View {
        if let id = row.imageID, note {
            Group {
                if let screenshot {
                    Image(decorative: screenshot, scale: scale).resizable().scaledToFill()
                } else {
                    Glyph("photo").foregroundStyle(Palette.muted)
                }
            }
            .task(id: id) {
                screenshot = nil
                guard let data = try? await model.workspace.noteArchive?.image(for: row.id, key: id),
                      !Task.isCancelled else { return }
                let image = await Self.downsample(data, pixels: Int(ControlMetrics.resourceThumbnail * scale))
                if !Task.isCancelled { screenshot = image }
            }
        } else {
            CollectionCover(model: model, row: row)
        }
    }

    nonisolated private static func downsample(_ data: Data, pixels: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ] as CFDictionary)
    }
}
