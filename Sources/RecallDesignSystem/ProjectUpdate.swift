import SwiftUI
import RecallContracts

struct ProjectUpdate: View {
    let workspace: Workspace
    let draft: Draft
    let action: WritingAction
    let direct: Bool
    let saveError: String?
    let cancel: () -> Void
    let confirm: (String) -> Void

    @State private var records = [ProjectMaterial]()
    @State private var progress = [ProjectMaterial]()
    @State private var historyLimit = 10
    @State private var more = false
    @State private var loading = true
    @State private var loadError = false
    @State private var selection = Set<ProjectMaterial.ID>()
    @State private var includeDocument = true
    @State private var reference = false
    @State private var preview: WritingRequest?
    @State private var answer: String?
    @State private var operation: UUID?
    @State private var failure: String?
    @State private var copyStatus: String?

    private var brief: Bool { action.output == WritingAction.projectBrief.output }
    private var current: String { draft.values[action.output] ?? "" }
    private var selectedCount: Int {
        var count = selection.count
        if includeDocument && !current.isEmpty { count += 1 }
        if reference { count += 1 }
        return count
    }

    private var heading: String {
        if answer != nil { return brief ? L10n.text("项目简报与下一步") : L10n.text("核对文档差异") }
        return preview == nil ? L10n.text("选择项目材料") : L10n.text("预览发送内容")
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 9) {
                Glyph.mark("sparkles", 16)
                Text(heading).fontWeight(.medium).fixedSize()
                Text(draft.values["name"] ?? "").foregroundStyle(Palette.nav).lineLimit(1)
                Spacer()
                if preview == nil { actions.fixedSize() }
                IconButton("X", L10n.text("关闭")) { cancel() }.recallShortcut(.cancel)
            }
            Palette.divider.frame(height: 1)
            if preview != nil {
                actions.frame(height: 32)
            }
            if let answer {
                if brief {
                    ScrollView {
                        Text(answer).textSelection(.enabled).lineSpacing(6)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                } else { DocumentComparison(current: current, candidate: answer, label: L10n.text("AI 草稿")) }
            } else if let preview {
                ScrollView {
                    Text(verbatim: preview.text).textSelection(.enabled).lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.background(Palette.input, in: RoundedRectangle(cornerRadius: 8))
            } else {
                sources
            }
            if let error = failure ?? (answer == nil ? nil : saveError) {
                Text(error).foregroundStyle(Palette.gold).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding(16).frame(width: 674, height: 450)
            .task(id: historyLimit) { await loadMaterials() }
            .task(id: operation) {
                if let token = operation { await run(token) }
            }
    }

    private var sources: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("项目名称会随所选材料发送给模型。")).foregroundStyle(Palette.nav)
                if !current.isEmpty { RecallCheckbox(L10n.text("现有项目文档"), isOn: $includeDocument) }
                if let label = action.referenceLabel {
                    RecallCheckbox(label + L10n.text("（开头最多 48 KiB）"), isOn: $reference)
                }
                group(L10n.text("项目进度"), progress)
                if more {
                    RecallButton(L10n.text("加载更早进度")) { historyLimit += 10 }.buttonStyle(Pill()).disabled(loading)
                }
                group(L10n.text("项目笔记"), records(for: .notes))
                group(L10n.text("项目收藏"), records(for: .bookmarks))
                group(L10n.text("项目待办"), records(for: .tasks))
                if loadError {
                    RecallButton(L10n.text("材料读取失败，重试")) { Task { await loadMaterials() } }
                }
            }.padding(12)
        }.background(Palette.input, in: RoundedRectangle(cornerRadius: 8))
            .disabled(operation != nil)
    }

    private func records(for layout: FeatureLayout) -> [ProjectMaterial] {
        records.filter {
            guard case .record(let id) = $0.id else { return false }
            return workspace[id.feature]?.layout == layout
        }
    }

    @ViewBuilder private func group(_ title: String, _ items: [ProjectMaterial]) -> some View {
        if !items.isEmpty {
            Text(title).foregroundStyle(Palette.muted).fontWeight(.medium).padding(.top, 7)
            ForEach(items) { item in
                RecallCheckbox(item.title, isOn: Binding(get: { selection.contains(item.id) }, set: { checked in
                    if checked { selection.insert(item.id) } else { selection.remove(item.id) }
                })).lineLimit(1).recallHelp(item.title)
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            if operation != nil {
                RecallLoading(preview == nil ? L10n.text("正在准备材料") : L10n.text("正在生成"), showsLabel: true)
                Spacer()
                RecallButton(L10n.text("取消")) { operation = nil }.buttonStyle(Pill())
            } else if let answer {
                RecallButton(L10n.text("重新选材")) {
                    preview = nil
                    self.answer = nil
                    copyStatus = nil
                }.buttonStyle(Pill())
                RecallButton(L10n.text("复制草稿")) { copyStatus = Workbench.copyText(answer) }.buttonStyle(FlatButton())
                if let copyStatus { Text(copyStatus).foregroundStyle(Palette.nav) }
                Spacer()
                if brief {
                    RecallButton(L10n.text("建议转为待办…")) {
                        let suggestion = answer.split(whereSeparator: \.isNewline).last.map(String.init) ?? answer
                        confirm(suggestion)
                    }.buttonStyle(PrimaryButton())
                } else if current == answer {
                    Text(L10n.text("两版内容一致")).foregroundStyle(Palette.nav)
                } else {
                    RecallButton(direct ? L10n.text("确认更新文档") : L10n.text("采用到编辑器")) { confirm(answer) }
                        .buttonStyle(PrimaryButton())
                }
            } else if let preview {
                RecallButton(L10n.text("返回选材")) {
                    self.preview = nil
                    failure = nil
                }.buttonStyle(Pill())
                Spacer()
                Text(L10n.text("发送 %@ 字节", "\(preview.text.utf8.count)")).foregroundStyle(Palette.muted)
                RecallButton(L10n.text("发送并生成")) { operation = UUID() }.buttonStyle(PrimaryButton())
            } else {
                if loading {
                    RecallLoading(more ? L10n.text("正在读取更早进度") : L10n.text("正在读取项目材料")).controlSize(.mini)
                }
                Text(L10n.text("已选 %@ 项", "\(selectedCount)")).foregroundStyle(Palette.nav)
                Spacer()
                RecallButton(L10n.text("预览发送内容")) { operation = UUID() }.buttonStyle(PrimaryButton()).disabled(loading)
            }
        }
    }

    private func loadMaterials() async {
        loading = true
        loadError = false
        defer { loading = false }
        do {
            if historyLimit == 10 { records = try await workspace.projectMaterials(for: draft.id) }
            guard let reader = workspace[draft.id.feature]?.reader as? any ProgressReading else { return }
            let entries = try await reader.history(for: draft.id, limit: historyLimit + 1)
            try Task.checkCancellation()
            more = entries.count > historyLimit
            var items = [ProjectMaterial]()
            if let current = ProjectMaterial(current: draft) { items.append(current) }
            for (index, entry) in entries.prefix(historyLimit).enumerated() {
                if index == 0, entry.last == draft.values["last"], entry.next == draft.values["next"] { continue }
                if entry.id <= (draft.expectedRevision ?? 0) { items.append(ProjectMaterial(progress: entry)) }
            }
            progress = items
        } catch {
            if !Task.isCancelled { loadError = true }
        }
    }

    private func run(_ token: UUID) async {
        guard token == operation else { return }
        failure = nil
        defer { if token == operation { operation = nil } }
        do {
            if let preview {
                guard let ai = workspace.ai else { throw WorkspaceError.invalid(L10n.text("请先配置 AI 服务。")) }
                let text = try await preview.generate(using: ai)
                if token == operation && !Task.isCancelled { answer = text }
            } else {
                let chosen = (progress + records).filter { selection.contains($0.id) }
                var values = draft.documentInput(includeDocument: includeDocument && !brief, materials: chosen)
                if reference { values["path"] = draft.values["path"] }
                let request = try await action.prepare(values: values, includeReference: reference)
                if token == operation && !Task.isCancelled { preview = request }
            }
        } catch {
            guard token == operation, !Task.isCancelled else { return }
            if case WorkspaceError.invalid(let message) = error {
                failure = message
            } else {
                failure = L10n.text("生成失败，请检查模型设置后重试。")
            }
        }
    }
}
