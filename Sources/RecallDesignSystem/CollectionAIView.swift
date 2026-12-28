import SwiftUI
import RecallContracts

struct CollectionAIView: View {
    let model: Workbench
    let rows: [WorkspaceRecord]
    let close: () -> Void

    @State private var plan: CollectionAIPlan?
    @State private var tags = [String]()
    @State private var chosen = Set<String>()
    @State private var toAll = false
    @State private var reused = false
    @State private var failure: String?
    @State private var generating: Task<Void, Never>?
    @State private var saving = false

    private var service: CollectionAI { model.workspace.collectionAI }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Glyph.mark("sparkles", 16)
                Text(tags.isEmpty ? L10n.text("预览发送内容") : L10n.text("共同标签")).font(ContentFont.title)
                Spacer()
                IconButton("X", L10n.text("关闭")) { dismiss() }.recallShortcut(.cancel).disabled(saving)
            }
            Palette.divider.frame(height: 1)
            actions
            if let plan {
                if tags.isEmpty {
                    preview(plan)
                } else {
                    suggestions(plan)
                }
            } else if failure == nil {
                RecallLoading(L10n.text("正在准备发送内容")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Spacer()
            }
            if let failure {
                Text(failure).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
            }
            if plan == nil { Spacer() }
        }
        .padding(16).frame(width: 560, height: 420).modalSurface()
        .interactiveDismissDisabled(saving)
        .task { await prepare() }
        .onDisappear { generating?.cancel() }
    }

    private func preview(_ plan: CollectionAIPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text("已选 %@ 项 · 符合条件 %@ 项 · 取样 %@ 项", "\(plan.selected.count)", "\(plan.eligible.count)", "\(plan.sampleCount)"))
                .foregroundStyle(Palette.secondary)
            ScrollView {
                Text(verbatim: plan.request.text).textSelection(.enabled).lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }.background(Palette.input, in: RoundedRectangle(cornerRadius: 8))
            Text(L10n.text("仅发送以上文字，整组请求一次。图片、音视频和 PDF 最多使用标题。"))
                .font(ContentFont.caption).foregroundStyle(Palette.muted)
        }
    }

    private func suggestions(_ plan: CollectionAIPlan) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(reused ? L10n.text("已复用本次运行中的建议，未再次发送。") : L10n.text("勾选要追加的标签，保留各项已有标签。"))
                .foregroundStyle(Palette.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(tags, id: \.self) { tag in
                        RecallCheckbox(tag, isOn: Binding(get: { chosen.contains(tag) }, set: { value in
                            if value { chosen.insert(tag) } else { chosen.remove(tag) }
                        }))
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }.background(Palette.input, in: RoundedRectangle(cornerRadius: 8))
            if plan.selected.count != plan.eligible.count {
                RecallCheckbox(L10n.text("同时应用到取样条件以外的 %@ 项", "\(plan.selected.count - plan.eligible.count)"), isOn: $toAll)
            }
        }.disabled(saving)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            if let plan, !tags.isEmpty {
                let drafts = plan.edits(adding: tags.filter(chosen.contains), toAll: toAll)
                Text(drafts.isEmpty ? (chosen.isEmpty ? L10n.text("请选择标签") : L10n.text("已包含所选标签")) : L10n.text("将更新 %@ 项", "\(drafts.count)"))
                    .foregroundStyle(Palette.muted)
                Spacer()
                if saving { RecallLoading(L10n.text("正在保存标签")) }
                RecallButton(L10n.text("追加标签")) { apply(drafts) }.buttonStyle(PrimaryButton()).disabled(drafts.isEmpty || saving)
            } else if let plan, let ai = model.workspace.ai {
                Spacer()
                if generating != nil {
                    RecallLoading(L10n.text("正在生成标签"))
                    RecallButton(L10n.text("取消")) { dismiss() }.buttonStyle(Pill())
                } else {
                    RecallButton(L10n.text("发送并生成标签")) { send(plan, using: ai) }
                        .buttonStyle(PrimaryButton())
                }
            } else {
                Spacer()
                RecallButton(L10n.text("收藏与智能处理…")) {
                    dismiss()
                    model.sheet = .preferences(.module(.bookmarks), anchor: .collectionAI)
                }.buttonStyle(FlatButton())
                RecallButton(L10n.text("关闭")) { dismiss() }.buttonStyle(Pill())
            }
        }.frame(height: 32)
    }

    private func prepare() async {
        do {
            let preview = try await CollectionAIPlan.prepare(rows: rows, settings: service.settings)
            try Task.checkCancellation()
            if let cached = service.cachedTags(for: preview) {
                tags = cached
                chosen = Set(cached)
                reused = true
            } else if model.workspace.ai == nil {
                throw WorkspaceError.invalid(L10n.text("请先配置 AI 服务。"))
            }
            plan = preview
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private func send(_ plan: CollectionAIPlan, using ai: any TextGeneration) {
        guard generating == nil else { return }
        failure = nil
        generating = Task {
            defer { generating = nil }
            do {
                let result = try await service.suggestTags(for: plan, using: ai)
                try Task.checkCancellation()
                tags = result
                chosen = Set(result)
            } catch {
                if !Task.isCancelled {
                    failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("生成失败，请检查模型设置。")
                }
            }
        }
    }

    private func apply(_ drafts: [Draft]) {
        guard !saving, !drafts.isEmpty else { return }
        saving = true
        failure = nil
        Task {
            defer { saving = false }
            do {
                _ = try await model.applyCollectionEdits(drafts)
                close()
            } catch {
                failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("标签保存失败，请重试。")
            }
        }
    }

    private func dismiss() {
        generating?.cancel()
        close()
    }
}
