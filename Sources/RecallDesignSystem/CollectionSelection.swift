import SwiftUI
import RecallContracts

private enum CollectionFieldEdit: String, Identifiable {
    case folder = "移至文件夹"
    case project = "关联项目"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .folder: "Folder"
        case .project: "Box"
        }
    }

    var placeholder: String {
        switch self {
        case .folder: L10n.text("查找或输入文件夹路径")
        case .project: L10n.text("查找项目")
        }
    }
}

/// Build the folder and project lists only after the corresponding command is chosen.
private struct CollectionFieldEditor: View {
    let model: Workbench
    let rows: [WorkspaceRecord]
    let field: CollectionFieldEdit
    let dismiss: () -> Void
    @State private var input = ""
    @State private var options: [CollectionFilterOption]?

    private var changes: CollectionChange? {
        switch field {
        case .project: nil
        case .folder: input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : .folder(input)
        }
    }

    var body: some View {
        RecallPopover(symbol: field.symbol, title: field.localizedLabel) {
            if options == nil { RecallLoading(L10n.text("正在读取选项")) }
            Text(L10n.text("%@ 项", "\(rows.count)")).monospacedDigit()
        } content: {
            HStack(spacing: 6) {
                PopoverField(placeholder: field.placeholder, text: $input, search: field == .project)
                    .onSubmit { if let changes { apply(changes) } }
                if field != .project {
                    RecallButton(L10n.text("应用")) { if let changes { apply(changes) } }
                        .buttonStyle(PrimaryButton()).disabled(changes == nil)
                }
            }
            if let options {
                let matches = options.filter { input.isEmpty || $0.title.localizedCaseInsensitiveContains(input) }
                if matches.isEmpty {
                    PopoverEmpty(symbol: field.symbol, message: field == .folder ? L10n.text("输入路径即可创建文件夹") : L10n.text("没有匹配的项目"))
                } else {
                    PopoverList(count: matches.count) {
                        ForEach(matches, id: \.value) { option in
                            PopoverChoice(title: option.title, selected: false) {
                                apply(field == .folder ? .folder(option.value) : .project(UUID(uuidString: option.value)))
                            }
                        }
                    }
                }
            }
        }
        .task {
            options = await CollectionFilterOption.options(field == .folder ? .folder : .project,
                                                           rows: model.rows, projects: model.projects)
        }
    }

    private func apply(_ change: CollectionChange) {
        dismiss()
        model.changeCollection(rows, change)
    }
}

struct CollectionCommands: ViewModifier {
    let model: Workbench
    let row: WorkspaceRecord
    let rows: [WorkspaceRecord]
    let canMerge: Bool
    var browse: (() -> Void)?
    var showsButton = true
    @State private var editor: CollectionFieldEdit?

    func body(content: Content) -> some View {
        HoverActions(alignment: .topTrailing) { _ in
            content.recallContextMenu { commands }
        } actions: {
            Group {
                if showsButton {
                    let shape = RoundedRectangle(cornerRadius: ControlMetrics.rowRadius, style: .continuous)
                    RecallIconMenu(title: L10n.text("整理 %@ 项", "\(rows.count)")) { commands }
                        .background(Palette.surface.opacity(0.94), in: shape)
                        .clipShape(shape)
                } else {
                    // Context-menu-only rows anchor the editor at the row's trailing corner.
                    Color.clear.frame(width: 1, height: 1)
                }
            }
            .recallDropdown(item: $editor) { field in
                CollectionFieldEditor(model: model, rows: rows, field: field) { editor = nil }
            }
            .padding(showsButton ? 6 : 0)
        }
    }

    @ViewBuilder private var commands: some View {
        if let browse { RecallButton(L10n.text("展开堆叠"), action: browse) }
        RecallButton(L10n.text("预览")) { model.collectionPanel = .viewer(rows, row.id) }
        RecallButton(L10n.text("查看详情")) { model.route.scroll = row.id; model.open(row) }
        RecallButton(L10n.text("编辑收藏")) { model.edit(row) }
        if row.webResource != nil {
            if let handle = row.xAuthorHandle {
                RecallButton(L10n.text("筛选作者 ") + handle) { model.route.collectionFilters.xAuthors = [handle.lowercased()] }
                if row.webResource == .post, rows.count == 1 {
                    RecallButton(L10n.text("收藏博主 ") + handle) { model.saveXProfile(handle) }
                }
            }
            if rows.count == 1, model.canCompleteXPost(row, includeRefresh: true) {
                RecallButton(L10n.text("用 FxEmbed 补全图文")) { model.completeXPost(row) }
            } else if model.workspace.provider(for: row.value("url")) != nil {
                RecallButton(rows.count == 1 ? row.refreshTitle : L10n.text("重新读取网页资料")) {
                    model.queueWeb(rows, analyze: false, refresh: true)
                }
            }
            if model.workspace.collectionAI.webEnabled, model.workspace.ai != nil,
               rows.contains(where: { !$0.needsWebWork && model.workspace.provider(for: $0.value("url")) != nil }) {
                RecallButton(rows.webAnalysisTitle + "…") { model.collectionPanel = .webAnalysis(rows) }
            }
        }
        if let address = row.values["url"] { RecallButton(L10n.text("复制链接")) { model.copy(address) } }
        Divider()
        RecallSubmenu(L10n.text("评分")) {
            ForEach(1...5, id: \.self) { stars in
                RecallButton(String(repeating: "★", count: stars)) { model.changeCollection(rows, .rating(stars)) }
            }
            RecallButton(L10n.text("清除评分")) { model.changeCollection(rows, .rating(0)) }
        }
        RecallButton(L10n.text("移至文件夹…")) { editor = .folder }
        if let folder = model.activeSmartFolder {
            RecallButton(L10n.text("从「%@」移出（%@ 项）", "\(folder.name)", "\(rows.count)")) {
                model.removeFromSmartFolder(Set(rows.map(\.id.key)), folder: folder)
            }
        }
        RecallButton(L10n.text("关联项目…")) { editor = .project }
        Divider()
        if canMerge {
            RecallButton(L10n.text("合并堆叠")) {
                model.editCollection { try await model.updateStack(rows, name: rows.first?.value("stackName") ?? "") }
            }
        }
        if rows.contains(where: { $0.values["stackID"] != nil }) {
            RecallButton(L10n.text("移出堆叠 / 解散所选")) { model.changeCollection(rows, .unstack) }
        }
        RecallButton(L10n.text("导出所选…")) { model.exportCollection(rows) }
        if rows.contains(where: { $0.values["assetName"] != nil && $0.collectionKind != .folder }) {
            RecallButton(L10n.text("重建文件预览")) {
                model.editCollection {
                    defer { model.refresh() }
                    let saved = try await model.workspace.processing.rebuild(rows)
                    model.notice = L10n.text("已重建 %@ 项", "\(saved.count)")
                }
            }
        }
        Divider()
        RecallButton(L10n.text("AI 建议标签…")) { model.collectionPanel = .ai(rows) }
        if rows.count == 1 {
            RecallButton(L10n.text("以此创建 Provider 规则…")) { model.collectionPanel = .rules(rows.first) }
        } else {
            RecallButton(L10n.text("管理 Provider 规则…")) { model.collectionPanel = .rules(nil) }
        }
        Divider()
        RecallButton(L10n.text("移到废纸篓（%@ 项）", "\(rows.count)"), role: .destructive) { model.moveToTrash(rows) }
    }
}
