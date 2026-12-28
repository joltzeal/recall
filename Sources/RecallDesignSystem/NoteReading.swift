import SwiftUI
import RecallContracts

// Lives in RecordDetail's reading column. Insights and manual links follow this view.
struct NoteReading: View {
    let model: Workbench
    let row: WorkspaceRecord
    @State private var expanded = false
    @State private var imageActivity: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !row.value("title").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                RecordTitle(model: model, row: row)
            }
            metadata
            if !row.value("summary").isEmpty { summary }
            if !row.value("body").isEmpty {
                let files = NoteFiles(record: row.id, archive: model.workspace.noteArchive)
                NoteDocumentView(text: row.value("body"), files: files)
                    .noteFileLinks(files)
            } else if row.imageID == nil {
                EmptyState("FileText", L10n.text("暂无正文")) {
                    RecallButton(L10n.text("编辑笔记")) { model.edit(row) }
                }
            }
            if let imageID = row.imageID, let archive = model.workspace.noteArchive {
                NoteImage(record: row.id, imageID: imageID, archive: archive)
            }
            if !row.noteSources.isEmpty { sources }
        }.padding(.bottom, ControlMetrics.contentTop)
        .onPreferenceChange(LoadingActivity.self) { imageActivity = $0 }
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            IconButton(row.pinned ? "pin.fill" : "Pin", row.pinned ? L10n.text("取消置顶") : L10n.text("置顶"),
                       size: 14, tint: row.pinned ? Palette.gold : Palette.muted) {
                model.toggle(row, key: "pinned")
            }
            if let parent = model.projects.first(where: { $0.id.key == row.projectID }) {
                RecallButton { model.open(parent) } label: {
                    HStack(spacing: 5) {
                        Glyph.mark(parent.glyph, 14)
                        Text(parent.title).lineLimit(1)
                    }
                }.recallHelp(parent.title)
            } else {
                RecallButton(L10n.text("关联项目")) { model.edit(row) }
            }
            if let first = row.noteTags.first {
                RecallMenu(.compact) {
                    ForEach(row.noteTags, id: \.self) { tag in
                        RecallButton("#" + tag) {
                            guard let feature = model.workspace[row.id.feature] else { return }
                            model.select(feature, grouped: false)
                            model.route.noteTag = tag
                        }
                    }
                } label: {
                    Text("#" + first + (row.noteTags.count > 1 ? " +\(row.noteTags.count - 1)" : ""))
                        .lineLimit(1).frame(maxWidth: 112, alignment: .leading)
                }.recallHelp(row.noteTags.joined(separator: "、"))
            }
            Spacer(minLength: 0)
            if let imageActivity { RecallLoading(imageActivity).controlSize(.mini) }
            if model.workspace.feature(.tasks) != nil {
                IconButton("CircleCheck", L10n.text("转为待办"), size: 15) {
                    model.proposeTask(row.title, project: row.projectID)
                }
            }
            Text(L10n.text("第 %@ 版", "\(row.revision)")).monospacedDigit().foregroundStyle(Palette.muted)
                .recallHelp(L10n.text("笔记版本，每次保存修改后递增"))
            if !row.value("body").isEmpty {
                IconButton("Copy", L10n.text("复制正文"), size: 14) { model.copy(row.value("body")) }
            }
        }.font(ContentFont.caption).foregroundStyle(Palette.secondary).buttonStyle(FlatButton())
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            RecallButton { expanded.toggle() } label: {
                HStack(spacing: 8) {
                    DisclosureGlyph(open: expanded)
                    Text(L10n.text("摘要")).font(ContentFont.heading)
                    if !expanded {
                        Text(verbatim: String(row.value("summary").prefix(140)))
                            .lineLimit(1).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    }
                    Spacer(minLength: 0)
                }.frame(height: ControlMetrics.height)
            }.buttonStyle(FlatButton(.row, selected: expanded))
                .accessibilityLabel(expanded ? L10n.text("收起摘要") : L10n.text("展开摘要"))
            if expanded {
                Text(verbatim: row.value("summary")).font(ContentFont.record)
                    .lineSpacing(4).foregroundStyle(Palette.secondary).textSelection(.enabled)
            }
        }.recallAnimation(value: expanded)
    }

    private var sources: some View {
        let ids = row.noteSources
        let rows = Dictionary(model.rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return VStack(alignment: .leading, spacing: 4) {
            Text(L10n.text("来源笔记 · %@", "\(ids.count)")).font(ContentFont.heading)
            ForEach(ids.indices, id: \.self) { index in
                if let source = rows[ids[index]] {
                    RecallButton { model.open(source) } label: {
                        HStack(spacing: 8) {
                            Glyph("FileText", 14)
                            Text(source.title).lineLimit(1)
                            Spacer()
                            Glyph("ArrowRight", 13)
                        }.frame(height: ControlMetrics.fieldHeight)
                    }.buttonStyle(FlatButton(.row)).recallHelp(source.title)
                } else {
                    Text(L10n.text("来源笔记不可用")).foregroundStyle(Palette.muted)
                }
            }
        }.padding(.top, 12)
    }
}
