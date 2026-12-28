import SwiftUI
import RecallContracts

struct DocumentComparison: View {
    @Environment(\.recallTheme) private var theme
    let current: String
    let candidate: String
    let label: String
    var currentLabel = L10n.text("当前文档")

    var body: some View {
        let (left, right) = comparison()
        HStack(alignment: .top, spacing: 12) {
            pane(currentLabel, left, theme.gold)
            pane(label, right, theme.link)
        }
    }

    private func pane(_ title: String, _ text: AttributedString, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).foregroundStyle(color).fontWeight(.medium)
            ScrollView {
                Text(text.characters.isEmpty ? AttributedString(L10n.text("（空文档）")) : text)
                    .textSelection(.enabled).lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }.background(Palette.input, in: RoundedRectangle(cornerRadius: 8))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func comparison() -> (AttributedString, AttributedString) {
        // Bound the cost of the line diff for large manually written documents.
        guard current.utf8.count + candidate.utf8.count <= 262144 else {
            return (AttributedString(current), AttributedString(candidate))
        }
        let old = current.components(separatedBy: "\n")
        let new = candidate.components(separatedBy: "\n")
        guard old.count + new.count <= 1000 else {
            return (AttributedString(current), AttributedString(candidate))
        }
        var removed = Set<Int>()
        var added = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .insert(let index, _, _): added.insert(index)
            case .remove(let index, _, _): removed.insert(index)
            }
        }
        return (highlight(old, removed, theme.gold), highlight(new, added, theme.link))
    }

    private func highlight(_ lines: [String], _ changes: Set<Int>, _ color: Color) -> AttributedString {
        var result = AttributedString()
        for (index, line) in lines.enumerated() {
            var part = AttributedString(index == 0 ? line : "\n" + line)
            if changes.contains(index) { part.foregroundColor = color }
            result.append(part)
        }
        return result
    }
}

struct DocumentHistory: View {
    let model: Workbench
    let project: WorkspaceRecord
    let reader: any ProjectDocumentReading
    @State private var versions = [ProjectDocumentVersion]()
    @State private var selected: ProjectDocumentVersion?
    @State private var loading = true
    @State private var more = false
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Glyph("History")
                Text(L10n.text("文档历史")).font(ContentFont.title).fixedSize()
                Text(project.title).foregroundStyle(Palette.muted).lineLimit(1).recallHelp(project.title)
                Spacer()
                IconButton("X", L10n.text("关闭")) { model.sheet = nil }.recallShortcut(.cancel)
            }.panelHeader()
            if let selected {
                HStack {
                    RecallSelect(title: L10n.text("历史版本"), selection: Binding(get: { selected.id }, set: { revision in
                        self.selected = versions.first { $0.id == revision }
                    }), options: versions.map { version in
                        (version.id, L10n.text("v%@ · %@ 存档", "\(version.id)", "\(version.archived.formatted(date: .numeric, time: .shortened))"))
                    }).frame(maxWidth: 310, alignment: .leading)
                    if more { RecallButton(L10n.text("加载更早版本")) { loading = true }.disabled(loading) }
                    Spacer()
                    if loading { RecallLoading(L10n.text("正在读取更早版本")).controlSize(.mini) }
                }.padding(.horizontal, ControlMetrics.panelInset).frame(height: ControlMetrics.tabBar)
                DocumentComparison(current: project.value("document"), candidate: selected.text,
                                   label: L10n.text("历史版本 v%@", "\(selected.id)")).id(selected.id)
                    .padding(.horizontal, ControlMetrics.panelInset)
            } else if loading {
                RecallLoading(L10n.text("正在读取文档历史"), delayed: true).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if failure == nil {
                EmptyState("History", L10n.text("还没有历史版本"), hint: L10n.text("下次修改文档后，可在这里找回原文。"))
            } else if let failure {
                EmptyState("History", failure) {
                    RecallButton(L10n.text("重试")) { loading = true }
                }
            }
            if let selected {
                HStack {
                    if let failure { Text(failure).foregroundStyle(Palette.warning) }
                    else {
                        Text(selected.text == project.value("document") ? L10n.text("两版内容一致") : L10n.text("仅恢复文档，当前文档会存入历史。"))
                            .foregroundStyle(Palette.muted)
                    }
                    Spacer()
                    if selected.text != project.value("document") {
                        RecallButton(L10n.text("恢复此版本")) { restore(selected) }.buttonStyle(PrimaryButton()).fixedSize()
                    }
                }.padding(ControlMetrics.panelInset)
            }
        }.frame(width: 680, height: 458).disabled(saving)
            .task(id: loading) {
                guard loading else { return }
                defer { loading = false }
                do {
                    let page = try await reader.documents(for: project.id, before: versions.last?.id ?? project.revision,
                                                          limit: 11)
                    try Task.checkCancellation()
                    more = page.count > 10
                    versions += page.prefix(10)
                    if selected == nil { selected = versions.first }
                    failure = nil
                } catch { failure = L10n.text("文档历史读取失败") }
            }
    }

    private func restore(_ version: ProjectDocumentVersion) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                let saved = try await model.workspace.save(version.restoring(in: project))
                model.didSave(saved)
                model.notice = L10n.text("已恢复项目文档")
            } catch {
                failure = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("恢复失败，请重试。")
                model.refresh()
            }
        }
    }
}
