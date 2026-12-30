import AppKit
import SwiftUI
import RecallContracts

extension PageContent {
    @ViewBuilder func detail(_ row: WorkspaceRecord) -> some View {
        if feature.layout == .projects && tab == .tasks {
            projectTasks().padding(.top, ControlMetrics.contentTop)
                .padding(.bottom, ControlMetrics.readingBottom)
        } else if feature.layout == .projects && tab == .resources {
            VStack(alignment: .leading, spacing: 0) { resourcePage(row) }
                .padding(.top, ControlMetrics.contentTop).padding(.bottom, ControlMetrics.readingBottom)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if feature.layout == .projects && tab == .document { document(row) }
                else if feature.layout == .projects { overview(row) }
                else if feature.layout == .notes { NoteReading(model: model, row: row).id(row.id) }
                else { record(row) }
                recordExtras(row)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, metrics.inset)
            .padding(.top, feature.layout == .projects ? ControlMetrics.sectionGap : metrics.top)
            .padding(.bottom, ControlMetrics.readingBottom)
        }
    }

    @ViewBuilder func recordExtras(_ row: WorkspaceRecord) -> some View {
        if feature.layout == .tasks, let conversations, let item = AgentConversation.linked(to: row) {
            RecallButton {
                Task { await conversations.open(item) }
            } label: {
                RecallLabel(L10n.text("在 %@ 中打开原对话", item.app.label), symbol: "ArrowUpRight")
            }.buttonStyle(Pill()).padding(.vertical, ControlMetrics.inset)
            if let message = conversations.feedback { Text(message).font(ContentFont.caption) }
        }
        if tab == .all && feature.layout.captureLabel != nil {
            RecordInsights(model: model, row: row).id(row.id)
        }
        let linked = feature.layout == .projects ? model.linked.filter { !model.isResource($0) } : model.linked
        if !linked.isEmpty && tab == .all {
            heading(L10n.text("关联记录"), count: String(linked.count), inline: true) { EmptyView() }.padding(.top, 20)
            ForEach(linked) { target in
                RecallButton { model.open(target) } label: {
                    HStack(spacing: 9) {
                        if let owner = model.workspace[target.id.feature] {
                            Glyph(owner.glyph).foregroundStyle(Palette.nav)
                            Text(owner.label).foregroundStyle(Palette.muted)
                        }
                        Text(target.title).lineLimit(1)
                        Spacer()
                        Glyph("ArrowRight", 13).foregroundStyle(Palette.muted)
                    }.frame(height: 35)
                }.buttonStyle(FlatButton(.row)).recallHelp(target.title)
            }
        }
    }

    @ViewBuilder func projectCredentials(_ row: WorkspaceRecord, inline: Bool) -> some View {
        if let desk = credentialDesk {
            let project = row.id.key
            let entries = desk.related(to: project)
            VStack(alignment: .leading, spacing: 0) {
                heading(L10n.text("项目凭据"), count: desk.unlocked ? String(entries.count) : nil, inline: inline) {
                    if desk.unlocked {
                        RecallButton(L10n.text("在凭据库中查看")) { model.openCredentials(desk, project: project) }
                        IconButton("lock", L10n.text("锁定凭据库")) { desk.lock() }
                    }
                    RecallButton {
                        if desk.unlocked { model.openCredentials(desk, project: project, creating: true) }
                        else { desk.quickCreate(project) }
                    } label: {
                        RecallLabel(L10n.text("新建凭据"), symbol: "Plus")
                    }.buttonStyle(Pill())
                }
                if desk.unlocked {
                    if entries.isEmpty {
                        Text(L10n.text("还没有关联的凭据")).foregroundStyle(Palette.muted)
                            .padding(.horizontal, inline ? 0 : metrics.inset).frame(height: metrics.row)
                    }
                    ForEach(inline ? Array(entries.prefix(2)) : entries) { item in
                        HStack(spacing: 8) {
                            RecallButton { model.openCredentials(desk, project: project, selecting: item.id) } label: {
                                HStack(spacing: 10) {
                                    CredentialIcon(kind: item.kind, size: 28)
                                    Text(item.name).lineLimit(1)
                                    Spacer(minLength: 4)
                                    if !metrics.narrow {
                                        Text(item.kind.localizedLabel).foregroundStyle(Palette.muted).frame(width: 86, alignment: .leading)
                                    }
                                    Text(item.environment).lineLimit(1).foregroundStyle(Palette.secondary)
                                        .frame(width: 70, alignment: .leading)
                                    Text("••••••••").font(ContentFont.code).foregroundStyle(Palette.muted)
                                }.frame(height: metrics.noteRow)
                            }.buttonStyle(FlatButton(.row))
                            IconButton("Copy", L10n.text("复制主要字段")) {
                                if let field = item.primary { desk.copy(field.value, from: [item]) }
                            }.disabled(item.primary == nil)
                        }.padding(.horizontal, inline ? 0 : metrics.rowMargin)
                    }
                    if let error = desk.message {
                        Text(error).foregroundStyle(Palette.warning)
                    }
                } else {
                    ProjectCredentialUnlock(desk: desk, project: project)
                        .id(project)
                        .padding(.horizontal, inline ? 0 : metrics.inset)
                }
            }
            .disabled(desk.busy)
            .padding(.bottom, ControlMetrics.sectionGap)
        }
    }

    @ViewBuilder private func overview(_ row: WorkspaceRecord) -> some View {
        let iconSide = metrics.narrow ? ControlMetrics.toolbarHeight : ControlMetrics.detailIcon
        HStack(alignment: .top, spacing: metrics.narrow ? ControlMetrics.labelSpacing : ControlMetrics.fieldInset) {
            Glyph.mark(row.glyph, metrics.narrow ? 18 : 21)
                .frame(height: iconSide)
            RecordTitle(model: model, row: row).lineLimit(2)
        }
        ForEach(["summary", "goal"], id: \.self) { key in
            if !row.value(key).isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: ControlMetrics.inset) {
                    paragraph(row.value(key), height: 24)
                    if let source = row.values.projectSources[key] {
                        Text(verbatim: source).font(ContentFont.caption).foregroundStyle(Palette.muted)
                            .lineLimit(1).recallHelp(source)
                    }
                }.padding(.top, ControlMetrics.inset)
            }
        }
        metadata(row).padding(.vertical, ControlMetrics.boardGap)
        let agenda = ProjectAgenda(tasks)
        ProjectBrief(model: model, project: row, agenda: agenda)
        if let reader = feature.reader as? any ProgressReading {
            ProgressHistory(reader: reader, record: row).padding(.leading, -ControlMetrics.inset)
        }
        let pending = agenda.pending
        if agenda.total > 0 {
            heading(pending.isEmpty ? L10n.text("待办已全部完成") : L10n.text("待处理"), count: pending.isEmpty ? nil : "\(pending.count)", inline: true) {
                if agenda.overdue > 0 { Text(L10n.text("%@ 项逾期", "\(agenda.overdue)")).foregroundStyle(Palette.warning) }
                RecallButton(L10n.text("全部待办")) {
                    model.route.scroll = nil
                    model.route.tab = .tasks
                }.buttonStyle(Pill(compact: true))
            }.padding(.top, ControlMetrics.inset)
            projectTaskRows(Array(pending.prefix(3)), inline: true)
        }
        ProjectCapture(model: model, project: row).padding(.vertical, ControlMetrics.boardGap)
        ProjectProfileView(model: model, row: row, agenda: agenda)
        ProjectRecommendations(model: model, project: row).id(row.id)
        recentResources(row)
        let document = row.value("document")
        heading(L10n.text("项目文档"), inline: true) {
            RecallButton(document.isEmpty ? L10n.text("撰写文档") : L10n.text("查看全文")) {
                if document.isEmpty { model.edit(row) }
                else {
                    model.route.scroll = nil
                    model.route.tab = .document
                }
            }.buttonStyle(Pill(compact: true))
        }.padding(.top, ControlMetrics.readingGap)
        if !document.isEmpty {
            Text(verbatim: NoteMarkdown.excerpt(document)).lineLimit(3).font(ContentFont.body)
                .lineSpacing(5).foregroundStyle(Palette.secondary).padding(.top, ControlMetrics.inset)
        }
        ProjectDirectory(model: model, record: row).id(row.value("path"))
            .padding(.vertical, ControlMetrics.sectionGap)
        projectCredentials(row, inline: true)
    }

    @ViewBuilder private func document(_ row: WorkspaceRecord) -> some View {
        let text = row.value("document")
        HStack(alignment: .top, spacing: ControlMetrics.inset) {
            RecordTitle(model: model, row: row).lineLimit(2)
            Spacer(minLength: 0)
            if !text.isEmpty {
                RecallSegmentedControl(title: L10n.text("文档视图"), selection: $showDocumentSource,
                                       options: [(false, L10n.text("阅读")), (true, L10n.text("原文"))]).fixedSize()
            }
        }
        HStack(spacing: ControlMetrics.inset) {
            if !text.isEmpty {
                RecallButton { model.edit(row) } label: {
                    RecallLabel(L10n.text("编辑文档"), symbol: "Pencil")
                }.buttonStyle(Pill())
            }
            if feature.writing != nil {
                RecallButton { model.sheet = .updateDocument(row) } label: {
                    RecallLabel(text.isEmpty ? L10n.text("AI 生成文档") : L10n.text("AI 更新文档"), symbol: "sparkles")
                }.foregroundStyle(Palette.focus)
            }
            Spacer(minLength: 0)
            if let reader = feature.reader as? any ProjectDocumentReading {
                RecallButton { model.sheet = .documentHistory(row, reader) } label: {
                    RecallLabel(L10n.text("文档历史"), symbol: "History")
                }
            }
            if text.isEmpty {
                RecallButton(L10n.text("复制交接")) { model.copy(row.projectHandoff) }
            } else {
                RecallMenu(.compact) {
                    RecallButton(L10n.text("复制文档")) { model.copy(text) }
                    RecallButton(L10n.text("复制交接")) { model.copy(row.projectHandoff) }
                } label: {
                    RecallLabel(L10n.text("复制"), symbol: "Copy")
                }.recallHelp(L10n.text("复制原文或项目交接"))
            }
        }
        .font(ContentFont.caption).foregroundStyle(Palette.secondary)
        .padding(.vertical, ControlMetrics.sectionGap)
        Palette.divider.frame(height: ControlMetrics.hairline).padding(.bottom, ControlMetrics.sectionGap)
        if text.isEmpty {
            EmptyState("FileText", L10n.text("还没有项目文档"), hint: L10n.text("可以从项目目标、关键决定或交付说明开始。")) {
                RecallButton(L10n.text("撰写文档")) { model.edit(row) }
            }.padding(.top, ControlMetrics.readingGap)
        } else if showDocumentSource {
            paragraph(text)
        } else {
            MarkdownView(text: text, textColor: Palette.ink)
        }
    }

    private func metadata(_ row: WorkspaceRecord) -> some View {
        Flow(spacing: ControlMetrics.noteItemGap, vertical: ControlMetrics.labelSpacing) {
            RecallSelectTrigger(title: L10n.text("项目状态"), current: row.projectStage.localizedLabel, selection: Binding(
                get: { row.projectStage },
                set: { stage in
                    if stage != row.projectStage { model.commit(row.changingProjectStage(to: stage)) }
                }
            ), options: ProjectStage.allCases.map { ($0, $0.localizedLabel) }) {
                HStack(spacing: 6) {
                    ProjectStageMark(stage: row.projectStage)
                    Text(row.projectStage.localizedLabel)
                }
            }
            if let path = row.values.projectRoots.first {
                ProjectOpenMenu(model: model, project: row, path: path)
            }
            if let updated = row.updated {
                HStack(spacing: 8) {
                    Glyph("History").foregroundStyle(Palette.muted)
                    Text(L10n.text("%@更新", updated.formatted(.relative(presentation: .named).locale(AppLanguage.current.locale))))
                }
            }
        }
        .foregroundStyle(Palette.secondary).buttonStyle(FlatButton()).padding(.vertical, 1)
    }

    private func paragraph(_ text: String, height: CGFloat = 27) -> some View {
        Text(text).font(ContentFont.reading).tracking(-0.12).foregroundStyle(Palette.secondary)
            .lineSpacing(height - 20).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled).frame(minHeight: height)
    }

    private func blockTitle(_ name: String) -> some View {
        Text(name).font(ContentFont.panelTitle).frame(minHeight: ControlMetrics.height)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func record(_ item: WorkspaceRecord) -> some View {
        let text = item.values["url"] ?? item.value("body")
        RecordTitle(model: model, row: item)
        Flow(spacing: 4, vertical: 7) {
            if feature.layout == .tasks {
                RecallButton {
                    let next: Stage = item.stage == .completed ? .waiting : .completed
                    model.commit(item.changingStage(to: next), previousStage: item.stage)
                } label: {
                    HStack(spacing: 6) {
                        StageMark(stage: item.stage)
                        Text(item.stage.localizedLabel)
                    }
                }
                RecallLabel(dayLabel(item.day), symbol: "CalendarDays")
                TaskHandoffButton(model: model, row: item)
                if let actor = item.values["completedBy"] { Text(actor + L10n.text(" 完成")) }
            }
            if let parent = model.projects.first(where: { $0.id.key == item.projectID }) {
                RecallButton { model.open(parent) } label: {
                    HStack(spacing: 6) {
                        Glyph.mark(parent.glyph)
                        Text(parent.title).lineLimit(1)
                    }
                }
            } else if feature.fields.contains(where: { $0.kind == .project }) {
                RecallButton { model.edit(item) } label: { HStack { Glyph("Box"); Text(L10n.text("关联项目")) } }
            }
            if !text.isEmpty {
                RecallButton { model.copy(text) } label: {
                    RecallLabel(item.values["url"] != nil ? L10n.text("复制网址") : L10n.text("复制正文"), symbol: "Copy")
                }
            }
        }.buttonStyle(FlatButton()).foregroundStyle(Palette.secondary).padding(.vertical, ControlMetrics.contentTop)
        if let action = feature.writing, !item.value(action.output).isEmpty {
            blockTitle(action.label)
            paragraph(item.value(action.output)).padding(.top, 8).padding(.bottom, 22)
            if !text.isEmpty { blockTitle(L10n.text("原文")).padding(.bottom, 8) }
        }
        if !text.isEmpty { paragraph(text) }
        if feature.layout == .list {
            ForEach(feature.fields) { field in
                blockTitle(field.label)
                paragraph(item.value(field.id)).padding(.bottom, 12)
            }
        }
    }
}

extension Workbench {
    func copy(_ text: String) {
        notice = Self.copyText(text)
    }

    static func copyText(_ text: String) -> String {
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(text, forType: .string) ? L10n.text("已复制") : L10n.text("复制失败")
    }
}

struct Flow: Layout {
    let spacing: CGFloat
    let vertical: CGFloat

    private func arrange(width: CGFloat, _ items: Subviews) -> (positions: [CGRect], height: CGFloat) {
        var positions = [CGRect]()
        var x: CGFloat = 0
        var y: CGFloat = 0
        var height: CGFloat = 0
        let available = max(0, min(width, ControlMetrics.popoverWidth))
        var lineStart = 0
        func centerLine() {
            for index in lineStart..<positions.count {
                positions[index].origin.y += (height - positions[index].height) / 2
            }
            lineStart = positions.count
        }
        for item in items {
            var size = item.sizeThatFits(.unspecified)
            if size.width > available {
                size = item.sizeThatFits(ProposedViewSize(width: available, height: nil))
                size.width = available
            }
            size.height = max(size.height, ControlMetrics.height)
            if x > 0 && x + size.width > width {
                centerLine()
                y += height + vertical
                x = 0
                height = 0
            }
            positions.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            height = max(height, size.height)
        }
        centerLine()
        return (positions, y + height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? ControlMetrics.readingWidth
        return CGSize(width: width, height: arrange(width: width, subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let positions = arrange(width: bounds.width, subviews).positions
        for (item, rect) in zip(subviews, positions) {
            item.place(at: CGPoint(x: bounds.minX + rect.minX, y: bounds.minY + rect.midY), anchor: .leading,
                       proposal: ProposedViewSize(rect.size))
        }
    }
}

private struct ProjectCredentialUnlock: View {
    let desk: VaultDesk
    let project: UUID
    @State private var requesting = false

    var body: some View {
        if requesting {
            VStack(spacing: 10) {
                if let error = desk.message { Text(error).foregroundStyle(Palette.warning) }
                VaultUnlock(desk: desk).id(desk.reset)
                if desk.busy { RecallLoading(L10n.text("正在验证")) }
                RecallButton(L10n.text("取消")) { requesting = false; desk.lock() }
            }
            .frame(maxWidth: .infinity)
            .onDisappear {
                if !desk.unlocked && !desk.isPresented { desk.lock() }
            }
        } else {
            HStack {
                Glyph("lock", 14)
                Text(L10n.text("解锁后查看项目凭据"))
                Spacer()
                RecallButton(L10n.text("解锁")) { requesting = true; desk.present(project: project) }.buttonStyle(Pill())
            }.foregroundStyle(Palette.muted).frame(height: ControlMetrics.sectionHeight)
        }
    }
}
