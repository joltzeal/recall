import AppKit
import SwiftUI
import RecallContracts

struct CollectionReaderSections: Equatable {
    var overview = true
    var highlights = false
    var projects = false
    var cover = false
    var metadata = false
    var fileText = false
}

struct CollectionReadingPosition: Equatable {
    let id: RecordID
    let fraction: CGFloat
    let sections: CollectionReaderSections

    init(id: RecordID, frame: CGRect, viewportHeight: CGFloat, sections: CollectionReaderSections) {
        self.id = id
        self.sections = sections
        let distance = frame.height - viewportHeight
        fraction = distance > 0 ? min(1, max(0, -frame.minY / distance)) : 0
    }
}

/// Measure just the shared reader so the detail page's related records don't shift the handoff.
struct CollectionReaderPage<Footer: View>: View {
    let model: Workbench
    let row: WorkspaceRecord
    var selection: CollectionTagSelection?
    var showMedia = false
    var resume: CollectionReadingPosition?
    var report: ((CollectionReadingPosition) -> Void)?
    @ViewBuilder let footer: () -> Footer
    @State private var sections = CollectionReaderSections()
    @State private var readerHeight: CGFloat = 0
    @State private var postReady = false

    private struct Restore: Equatable {
        let position: CollectionReadingPosition?
        let height: CGFloat
    }

    var body: some View {
        let id = row.id
        let visibleSections = sections
        let canResume = row.webResource != .post || postReady
        GeometryReader { viewport in
            let viewportHeight = viewport.size.height
            let inset = ControlMetrics.collectionReaderInset(viewport.size.width)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        CollectionReader(model: model, row: row, selection: selection, showMedia: showMedia,
                                         sections: $sections, postLoaded: { postReady = true })
                            .padding(.top, inset).padding(.bottom, ControlMetrics.readingBottom)
                            .id("collectionContent")
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { readerHeight = $0 }
                            .onGeometryChange(for: CollectionReadingPosition.self) { geometry in
                                CollectionReadingPosition(id: id, frame: geometry.frame(in: .named(id)),
                                                          viewportHeight: viewportHeight, sections: visibleSections)
                            } action: { report?($0) }
                        footer()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, inset)
                }
                .coordinateSpace(name: id)
                .onChange(of: resume, initial: true) { _, value in
                    if let value, value.id == row.id { sections = value.sections }
                }
                .task(id: Restore(position: canResume ? resume : nil, height: readerHeight)) {
                    guard canResume, let resume, resume.id == id, readerHeight > 0 else { return }
                    // The same relative anchor survives line wrapping at a different window width.
                    proxy.scrollTo("collectionContent", anchor: UnitPoint(x: 0.5, y: resume.fraction))
                    // Allow the restored disclosures and loaded media to complete layout.
                    await Task.yield()
                    if !Task.isCancelled, model.collectionResume == resume { model.collectionResume = nil }
                }
            }
        }
        .background(Palette.surface)
    }
}

struct CollectionReader: View {
    let model: Workbench
    let row: WorkspaceRecord
    var selection: CollectionTagSelection?
    var showMedia = false
    @Binding var sections: CollectionReaderSections
    var postLoaded: (() -> Void)?

    var body: some View {
        let content = CollectionPresentation(row)
        let context = CollectionReaderContext(model: model, row: row, content: content, sections: $sections)
        VStack(alignment: .leading, spacing: ControlMetrics.collectionReaderGap) {
            if row.webResource == .post {
                XPostCard(model: model, row: row, introduction: context, imagesLoaded: postLoaded)
                if !row.value("xTranslation").isEmpty {
                    section(L10n.text("中文译文"), row.value("xTranslation"))
                }
            } else {
                if row.webResource == .profile {
                    XProfileCard(model: model, row: row)
                } else {
                    identity(content)
                    if showMedia {
                        CollectionMediaPreview(model: model, row: row)
                            .frame(height: row.collectionKind == .audio ? ControlMetrics.collectionAudioHeight
                                                                        : ControlMetrics.collectionMediaHeight)
                            .background(Palette.canvas)
                            .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
                    } else if content.isWebPage, let aspect = content.thumbnail {
                        coverImage(aspect)
                            .frame(maxWidth: .infinity)
                    } else if sections.cover, let aspect = content.thumbnail {
                        cover(aspect, expanded: true)
                    }
                }
                if row.webResource != nil || !content.summary.isEmpty || !content.highlights.isEmpty
                    || !model.projects.isEmpty || row.values["meta.warning"] != nil {
                    context
                }
            }
            if !row.value("body").isEmpty, row.value("body") != content.title,
               row.value("body") != row.postText || !row.hasXCard {
                prose(row.value("body"))
            }
            if !content.isWebPage, !row.hasXCard, row.webResource != .repository, let source = row.values["sourceText"],
               !source.isEmpty, source != row.value("body"), source != content.summary {
                section(L10n.text("来源正文"), source)
            }
            if let text = row.values["assetText"], !text.isEmpty, [.document, .pdf, .image].contains(row.collectionKind) {
                RecallDisclosure(row.collectionKind == .image ? L10n.text("图片中的文字") : L10n.text("文件文字"), isExpanded: $sections.fileText) {
                    prose(text)
                }
            }
            if let excerpt = row.values["excerpt"], !excerpt.isEmpty, excerpt != row.value("body"),
               content.isWebPage || excerpt != row.value("sourceText"), row.webResource != .post || excerpt != row.postText {
                section(L10n.text("摘录"), excerpt)
            }
            Divider()
            CollectionTagEditor(model: model, selection: selection ?? CollectionTagSelection([row]), filter: filter)
            if !row.value("thought").isEmpty { section(L10n.text("我的想法"), row.value("thought")) }
            CollectionItemEditor(model: model, row: row)
            if !content.metadata.isEmpty {
                RecallDisclosure(L10n.text("来源信息"), isExpanded: $sections.metadata) {
                    CollectionMetadata(content: content)
                }
            }
        }
        .font(ContentFont.record)
        .foregroundStyle(Palette.ink)
        .lineLimit(nil)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func filter(_ tag: String) {
        guard let feature = model.workspace.feature(.bookmarks) else { return }
        model.collectionPanel = nil
        model.select(feature, grouped: false)
        model.route.collectionFilters.tags = [tag]
    }

    private func section(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(ContentFont.heading).foregroundStyle(Palette.secondary)
            prose(text)
        }
    }

    private func prose(_ text: String) -> some View {
        Text(verbatim: text).font(ContentFont.body).lineSpacing(ControlMetrics.collectionLineSpacing)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func identity(_ content: CollectionPresentation) -> some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                RecallLabel(content.source, symbol: row.collectionKind.symbol).foregroundStyle(Palette.secondary)
                RecordTitle(model: model, row: row, displayTitle: content.title)
                if !content.facts.isEmpty {
                    Flow(spacing: 15, vertical: 2) {
                        ForEach(content.facts, id: \.key) { fact in
                            switch fact.key {
                            case "stars": RecallLabel(fact.text, symbol: "Star").foregroundStyle(Palette.gold)
                            case "forks": RecallLabel(fact.text, symbol: "arrow.triangle.branch")
                            case "language":
                                HStack(spacing: 5) {
                                    Circle().fill(Palette.focus).frame(width: 8, height: 8)
                                    Text(verbatim: fact.text)
                                }
                            case "rating": Text(verbatim: fact.text).foregroundStyle(Palette.gold)
                            default: Text(verbatim: fact.text)
                            }
                        }
                    }.font(ContentFont.record).foregroundStyle(Palette.secondary).lineLimit(1)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !showMedia, !content.isWebPage, !sections.cover, let aspect = content.thumbnail {
                cover(aspect, expanded: false)
            }
        }
    }

    private func coverImage(_ aspect: CGFloat) -> some View {
        CollectionCover(model: model, row: row, detail: true)
            .aspectRatio(aspect, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
    }

    private func cover(_ aspect: CGFloat, expanded: Bool) -> some View {
        let size = ControlMetrics.collectionThumbnailSize
        let label = expanded ? L10n.text("收起封面") : L10n.text("放大封面")
        return RecallButton { sections.cover.toggle() } label: {
            coverImage(expanded ? aspect : min(2.4, max(0.8, aspect)))
                .frame(maxWidth: expanded ? .infinity : size.width, maxHeight: expanded ? nil : size.height)
        }
        .buttonStyle(FlatButton(.inline)).accessibilityLabel(label).recallHelp(label)
    }
}

struct CollectionReaderContext: View {
    let model: Workbench
    let row: WorkspaceRecord
    let content: CollectionPresentation
    @Binding var sections: CollectionReaderSections

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if row.hasXCard { XReaderActions(model: model, row: row) }
            status
            if !content.summary.isEmpty || !content.highlights.isEmpty {
                overview
            }
            CollectionProjects(model: model, row: row, expanded: $sections.projects)
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                RecallButton { sections.overview.toggle() } label: {
                    HStack(spacing: 6) {
                        Glyph(content.generated ? "sparkles" : "FileText", 16).foregroundStyle(Palette.focus)
                        Text(content.generated ? L10n.text("AI 摘要") : L10n.text("简介")).font(ContentFont.title)
                        DisclosureGlyph(open: sections.overview)
                    }
                }.buttonStyle(FlatButton(.inline))
                Spacer()
                if sections.overview, !content.highlights.isEmpty {
                    RecallButton(sections.highlights ? L10n.text("收起要点") : L10n.text("查看要点")) {
                        sections.highlights.toggle()
                    }.buttonStyle(FlatButton(.compact)).foregroundStyle(Palette.nav)
                }
            }
            if sections.overview {
                if !content.summary.isEmpty {
                    Text(verbatim: content.summary).font(ContentFont.body).lineSpacing(ControlMetrics.collectionLineSpacing)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if sections.highlights {
                    ForEach(content.highlights, id: \.self) { text in
                        Text(verbatim: "•  " + text).lineSpacing(4).foregroundStyle(Palette.secondary).textSelection(.enabled)
                    }
                }
            }
        }
        .padding(ControlMetrics.panelInset)
        .background(Palette.section, in: RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
    }

    @ViewBuilder private var status: some View {
        if row.needsWebWork {
            HStack {
                RecallLoading(row.webStatus, showsLabel: true)
                RecallButton(L10n.text("停止")) { model.stopWeb(row) }.buttonStyle(Pill())
            }
        } else if let message = row.values["webFetchError"] ?? row.values["webIssue"] ?? row.values["meta.warning"] {
            HStack {
                Text(message).foregroundStyle(Palette.warning).recallHelp(row.webFailureSummary ?? message)
                if row.webFailureStage != nil && model.workspace.provider(for: row.value("url")) != nil {
                    RecallButton(L10n.text("重试")) {
                        if row.values["webFailedJob"] == "analyze" { model.collectionPanel = .webAnalysis([row]) }
                        else if row.values["webFailedJob"] == "fullPost", model.canCompleteXPost(row, includeRefresh: true) {
                            model.completeXPost(row)
                        } else { model.queueWeb([row], analyze: false, refresh: row.values["webFailedJob"] != "match") }
                    }.buttonStyle(Pill())
                }
            }
        } else if row.requiresBrowser {
            Text(row.webStatus).foregroundStyle(Palette.secondary)
        } else if row.webResource == .post && model.workspace.webSettings.xPostMode == .local {
            Text(L10n.text("当前仅保存链接，可在「浏览器与网页」中开启推文读取。")).foregroundStyle(Palette.muted)
        } else if row.webResource == .profile && [.local, .embed].contains(model.workspace.webSettings.xPostMode) {
            Text(L10n.text("可在「浏览器与网页」中选择 FxEmbed 或官方 API 读取博主资料。")).foregroundStyle(Palette.muted)
        } else if content.url != nil, row.needsWebRead, model.workspace.provider(for: row.value("url")) == nil {
            Text(L10n.text("仅标准端口的公开 HTTPS 网页可联网读取。")).foregroundStyle(Palette.muted)
        }
    }
}

private struct CollectionMetadata: View {
    let content: CollectionPresentation

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 9) {
            ForEach(content.metadata, id: \.key) { fact in
                GridRow {
                    Text(fact.key).foregroundStyle(Palette.muted).fixedSize()
                    Text(verbatim: fact.text).textSelection(.enabled)
                }
            }
        }.foregroundStyle(Palette.secondary)
    }
}

struct CollectionDetailToolbar: View {
    let model: Workbench
    let row: WorkspaceRecord
    let inViewer: Bool
    private let content: CollectionPresentation
    @State private var exporting = false
    @State private var information = false

    init(model: Workbench, row: WorkspaceRecord, inViewer: Bool = false) {
        self.model = model
        self.row = row
        self.inViewer = inViewer
        content = CollectionPresentation(row)
    }

    var body: some View {
        HStack(spacing: 6) {
            if exporting { RecallLoading(L10n.text("正在导出原件")) }
            if let url = content.url {
                IconButton("Copy", L10n.text("复制网址")) { model.copy(url.absoluteString) }
            } else if !row.value("body").isEmpty {
                IconButton("Copy", L10n.text("复制正文")) { model.copy(row.value("body")) }
            }
            RecallIconMenu(title: L10n.text("更多操作")) { actions }
                .recallPopover(isPresented: $information) {
                    ScrollView { CollectionMetadata(content: content).padding(16) }.frame(width: 360, height: 230).lineLimit(nil)
                }
            if let url = content.url {
                RecallLink(destination: url) { RecallLabel(content.openTitle, symbol: "arrow.up.right") }
                    .buttonStyle(Pill()).fixedSize()
            } else if row.collectionKind == .folder {
                RecallButton(L10n.text("在 Finder 中显示"), action: showFolder).buttonStyle(Pill())
            } else if !inViewer {
                RecallButton(L10n.text("预览"), action: preview).buttonStyle(Pill())
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if !content.metadata.isEmpty {
            RecallButton(L10n.text("资料信息")) { information = true }
        }
        if !inViewer, content.url != nil || row.collectionKind == .folder { RecallButton(L10n.text("预览"), action: preview) }
        if !row.needsWebWork, model.workspace.provider(for: row.value("url")) != nil {
            if model.canCompleteXPost(row, includeRefresh: true) {
                RecallButton(L10n.text("用 FxEmbed 补全图文")) { model.completeXPost(row) }
            } else {
                RecallButton(row.values["sourceURL"] == nil ? L10n.text("读取资料") : row.refreshTitle) {
                    model.queueWeb([row], analyze: false, refresh: true)
                }
            }
            if model.workspace.collectionAI.webEnabled && model.workspace.ai != nil {
                RecallButton((content.generated ? L10n.text("重新") : "") + row.analysisTitle + "…") {
                    model.collectionPanel = .webAnalysis([row])
                }
                if row.values["webCategory"] != nil, model.workspace.decision != nil,
                   model.workspace.webSettings.policy.needsDecision(for: row) {
                    RecallButton(L10n.text("重新匹配项目")) { model.queueWeb([row], analyze: false, refresh: false) }
                }
            }
        }
        if row.webResource == .repository && !row.needsWebWork {
            RecallButton(row.researchProject == nil ? L10n.text("新建独立调研…") : L10n.text("项目调研…")) {
                model.collectionPanel = .research(row)
            }
        }
        if inViewer {
            RecallButton(L10n.text("编辑收藏")) {
                model.collectionPanel = nil
                model.edit(row)
            }
        }
        if row.collectionKind != .folder, let name = row.values["assetName"] {
            RecallButton(L10n.text("导出原件")) { export(name) }.disabled(exporting)
        }
        Divider()
        if let archive = model.workspace.noteArchive {
            RecallButton(L10n.text("关联记录")) {
                if inViewer { model.collectionPanel = nil }
                model.sheet = .links(row, archive)
            }
        }
        RecallButton(row.values["providerName"] ?? L10n.text("创建 Provider 规则…")) { model.collectionPanel = .rules(row) }
    }

    private func preview() { model.collectionPanel = .viewer([row], row.id) }

    private func showFolder() {
        Task {
            do {
                guard let url = try await model.workspace.collectionReader?.folder(for: row.id),
                      try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                    throw WorkspaceError.unavailable
                }
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch { model.notice = L10n.text("找不到原文件夹，请确认磁盘已连接。") }
        }
    }

    private func export(_ name: String) {
        guard let url = RecallFilePanel.save(name: (name as NSString).lastPathComponent),
              let reader = model.workspace.collectionReader else { return }
        exporting = true
        Task {
            defer { exporting = false }
            do {
                try await reader.export(row.id, to: url)
                model.notice = L10n.text("已导出原件")
            } catch { model.notice = L10n.text("导出失败，请检查保存位置。") }
        }
    }
}
