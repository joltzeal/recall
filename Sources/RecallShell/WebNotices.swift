import AppKit
import Observation
import RecallContracts
import RecallDesignSystem

@MainActor @Observable
final class WebNotices {
    private(set) var current: WebNotice?
    @ObservationIgnored private var listener: Task<Void, Never>?
    private struct Pending {
        let row: WorkspaceRecord
        let guidance: ProjectGuidance
    }
    private var suggestions = [RecordID: Pending]()
    private var deferred = Set<RecordID>()
    private var visible = [RecordID: Int]()

    func start(workspace: Workspace, open: @escaping @MainActor (WebDestination) -> Void) {
        guard listener == nil, let reader = workspace.collectionReader else { return }
        listener = Task { [weak self] in
            let stream = await workspace.reading.changes()
            if let rows = try? await reader.list(query: "") {
                do {
                    let projects = try await workspace.feature(.projects)?.reader.list(query: "") ?? []
                    let plans = try await ProjectGuidance.pending(in: rows, projects: projects, policy: workspace.webSettings.policy)
                    for row in rows {
                        if let plan = plans[row.id] { self?.suggestions[row.id] = Pending(row: row, guidance: plan) }
                    }
                    self?.presentSuggestions(workspace, open: open)
                } catch { self?.message(L10n.text("无法读取项目建议。")) }
            }
            for await change in stream where change.state == .finished || change.state == .failed {
                guard let self else { return }
                do {
                    let row = try await reader.records(keys: [change.id.key]).first
                    if let row, row.values["webCategory"] != nil || row.hasWebSuggestion {
                        let projects = try await workspace.feature(.projects)?.reader.list(query: "") ?? []
                        let plan = ProjectGuidance(row: row, projects: projects, policy: workspace.webSettings.policy)
                        self.suggestions[change.id] = plan.pending ? Pending(row: row, guidance: plan) : nil
                    } else {
                        self.suggestions[change.id] = nil
                    }
                    if self.suggestions[change.id] == nil { self.deferred.remove(change.id) }
                    if change.state == .failed {
                        guard let row, !row.needsWebWork else { continue }
                        self.hide()
                        let stage = row.webFailureStage ?? L10n.text("网页处理失败")
                        self.present(stage + L10n.text("。收藏已保留。"), open: { [weak self] in
                            self?.hide()
                            open(.failures)
                        }, openTitle: L10n.text("查看失败记录"), transient: true, finished: { [weak self] in
                            self?.presentSuggestions(workspace, open: open)
                        })
                        continue
                    }
                    if let row, !change.linked.isEmpty {
                        let label: String
                        if change.linked.count == 1, let key = change.linked.first {
                            label = "「" + (try await workspace.webProject(key).title) + "」"
                        } else {
                            label = L10n.text("%@ 个项目", "\(change.linked.count)")
                        }
                        self.hide()
                        self.present(L10n.text("已自动关联到%@", "\(label)"), context: row.webTitle, undo: { [weak self] in
                            self?.hide()
                            Task {
                                do {
                                    _ = try await workspace.undoWebLinks(row, projects: change.linked)
                                    self?.message(L10n.text("已撤销关联"))
                                } catch { self?.message(L10n.text("资料已更新，请从详情解除关联。")) }
                            }
                        }, finished: { [weak self] in self?.presentSuggestions(workspace, open: open) })
                        continue
                    }
                    self.presentSuggestions(workspace, preferred: change.id, open: open)
                } catch { self.message(L10n.text("无法刷新收藏建议。")) }
            }
        }
    }

    private func presentSuggestions(_ workspace: Workspace, preferred: RecordID? = nil,
                                    open: @escaping @MainActor (WebDestination) -> Void) {
        var ids = Set(suggestions.keys).subtracting(deferred)
        if let preferred, ids.contains(preferred) {
            ids = [preferred]
        } else if visible.count == 1, let current = visible.keys.first, ids.contains(current) {
            ids = [current]
        }
        let revisions = suggestions.filter { ids.contains($0.key) }.mapValues(\.row.revision)
        guard revisions != visible else { return }
        hide()
        guard let id = ids.first, let pending = suggestions[id] else { return }
        let row = pending.row
        visible = revisions
        let single = ids.count == 1
        if single, pending.guidance.research {
            present(L10n.text("为这条收藏新建调研？"), context: row.webTitle, detail: row.researchReason, open: { [weak self] in
                self?.snooze()
                open(.research(id.key))
            }, openTitle: L10n.text("新建调研…"), ignore: { [weak self] in
                self?.commit(row) { try await workspace.dismissWebResearch(row) }
            }, ignoreTitle: L10n.text("仅收藏"))
            return
        }
        if single, pending.guidance.proposals.count == 1, let link = pending.guidance.proposals.first {
            let context = (link.local ? L10n.text("本地推荐 · ") : L10n.text("模型推荐 · ")) + row.webTitle
            present(L10n.text("关联到「%@」？", "\(link.title.prefix(48))"), context: context, detail: link.reason, open: { [weak self] in
                self?.commit(row) { try await workspace.changeResource(row, project: link.id, origin: .accepted) }
            }, openTitle: L10n.text("关联项目"), ignore: { [weak self] in
                self?.commit(row) { try await workspace.changeResource(row, project: link.id, origin: nil) }
            }, ignoreTitle: L10n.text("仅收藏"))
            return
        }
        present(single ? L10n.text("「%@」有多项关联建议", "\(row.webTitle.prefix(36))") : L10n.text("有 %@ 条收藏待处理", "\(ids.count)"), open: { [weak self] in
            self?.snooze()
            open(.suggestions)
        })
    }

    private func commit(_ row: WorkspaceRecord, change: @escaping @MainActor () async throws -> WorkspaceRecord) {
        guard visible[row.id] == row.revision else { return }
        hide()
        Task { [weak self] in
            do { _ = try await change() }
            catch { self?.message(L10n.text("资料有变动，请在收藏中处理。")) }
        }
    }

    private func snooze() {
        deferred.formUnion(visible.keys)
        hide()
    }

    private func hide() {
        current = nil
        visible.removeAll()
    }

    func message(_ text: String) {
        guard visible.isEmpty else { return }
        present(text)
    }

    private func present(_ text: String, context: String? = nil, detail: String? = nil,
                         open: (() -> Void)? = nil, openTitle: String = L10n.text("查看建议"),
                         transient: Bool = false, undo: (() -> Void)? = nil, ignore: (() -> Void)? = nil,
                         ignoreTitle: String = L10n.text("忽略"), finished: (() -> Void)? = nil) {
        let id = UUID()
        current = WebNotice(id: id, message: text, context: context, detail: detail, open: open,
                            openTitle: openTitle, dismiss: { [weak self] in
            guard let self, self.current?.id == id else { return }
            self.snooze()
            finished?()
        }, undo: undo, ignore: ignore, ignoreTitle: ignoreTitle, transient: transient, expire: { [weak self] in
            guard let self, self.current?.id == id else { return }
            self.hide()
            finished?()
        })
    }

    deinit { listener?.cancel() }
}
