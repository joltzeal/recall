import AppKit
import Observation
import RecallContracts
import RecallDesignSystem

@MainActor @Observable
final class WebNotices: WebNoticePresenting {
    private(set) var current: WebNotice?
    private var visible = false
    private var record: RecordID?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var lookup: Task<Void, Never>?

    func setVisible(_ visible: Bool) {
        self.visible = visible
        if !visible { clear() }
    }

    func start(workspace: Workspace, open: @escaping @MainActor (WebDestination) -> Void) {
        guard listener == nil else { return }
        listener = Task { [weak self] in
            for await change in await workspace.reading.changes() {
                guard let self else { return }
                if self.record == change.id { self.clear() }
                guard self.visible, change.isNewResult else { continue }
                self.clear()
                self.record = change.id
                self.lookup = Task { [weak self] in
                    do {
                        try await self?.showResult(change, workspace: workspace, open: open)
                    } catch {
                        if !Task.isCancelled { self?.present(L10n.text("无法刷新收藏建议。")) }
                    }
                }
            }
        }
    }

    private func showResult(_ change: ReadingQueue.Change, workspace: Workspace,
                            open: @escaping @MainActor (WebDestination) -> Void) async throws {
        guard let row = try await workspace.collectionReader?.records(keys: [change.id.key]).first,
              !row.needsWebWork else { return }
        try Task.checkCancellation()
        if change.state == .failed {
            guard let stage = row.webFailureStage else { return }
            present(stage + L10n.text("。收藏已保留。"), open: { open(.failures) },
                    openTitle: L10n.text("查看失败记录"))
            return
        }
        if !change.linked.isEmpty {
            let label: String
            if change.linked.count == 1, let key = change.linked.first {
                label = "「" + (try await workspace.webProject(key).title) + "」"
            } else {
                label = L10n.text("%@ 个项目", "\(change.linked.count)")
            }
            present(L10n.text("已自动关联到%@", label), context: row.webTitle, undo: { [weak self] in
                Task {
                    do {
                        _ = try await workspace.undoWebLinks(row, projects: change.linked)
                        self?.message(L10n.text("已撤销关联"))
                    } catch { self?.message(L10n.text("资料已更新，请从详情解除关联。")) }
                }
            })
            return
        }
        guard row.values["webCategory"] != nil || row.hasWebSuggestion else { return }
        let projects = try await workspace.feature(.projects)?.reader.list(query: "") ?? []
        let plan = ProjectGuidance(row: row, projects: projects, policy: workspace.webSettings.policy)
        if plan.research {
            present(L10n.text("为这条收藏新建调研？"), context: row.webTitle, detail: row.researchReason,
                    open: { open(.research(row.id.key)) }, openTitle: L10n.text("新建调研…"), ignore: { [weak self] in
                self?.commit { try await workspace.dismissWebResearch(row) }
            })
        } else if plan.proposals.count == 1, let link = plan.proposals.first {
            let context = (link.local ? L10n.text("本地推荐 · ") : L10n.text("模型推荐 · ")) + row.webTitle
            present(L10n.text("关联到「%@」？", "\(link.title.prefix(48))"), context: context, detail: link.reason, open: { [weak self] in
                self?.commit { try await workspace.changeResource(row, project: link.id, origin: .accepted) }
            }, openTitle: L10n.text("关联项目"), ignore: { [weak self] in
                self?.commit { try await workspace.changeResource(row, project: link.id, origin: nil) }
            })
        } else if !plan.proposals.isEmpty {
            present(L10n.text("「%@」有多项关联建议", "\(row.webTitle.prefix(36))"), open: { open(.suggestions) })
        }
    }

    private func commit(_ change: @escaping @MainActor () async throws -> WorkspaceRecord) {
        Task { [weak self] in
            do { _ = try await change() }
            catch { self?.message(L10n.text("资料有变动，请在收藏中处理。")) }
        }
    }

    private func clear() {
        lookup?.cancel()
        lookup = nil
        current = nil
        record = nil
    }

    func message(_ text: String) {
        clear()
        present(text)
    }

    private func present(_ text: String, context: String? = nil, detail: String? = nil,
                         open: (() -> Void)? = nil, openTitle: String = L10n.text("查看建议"),
                         undo: (() -> Void)? = nil, ignore: (() -> Void)? = nil) {
        guard visible, !Task.isCancelled else { return }
        let id = UUID()
        func consume(_ action: @escaping () -> Void) -> () -> Void {
            { [weak self] in
                guard let self, self.current?.id == id else { return }
                self.clear()
                action()
            }
        }
        current = WebNotice(id: id, message: text, context: context, detail: detail, open: open.map(consume),
                            openTitle: openTitle, dismiss: consume({}), undo: undo.map(consume),
                            ignore: ignore.map(consume), ignoreTitle: L10n.text("仅收藏"), transient: true)
    }

    deinit {
        listener?.cancel()
        lookup?.cancel()
    }
}
