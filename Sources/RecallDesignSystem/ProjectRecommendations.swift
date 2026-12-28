import SwiftUI
import RecallContracts

extension Workbench {
    func resolveSuggestion(_ suggestion: ProjectSuggestion, accept: Bool) {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let saved = try await workspace.respond(to: suggestion, accept: accept)
                if current?.id == saved.id { current = saved }
                notice = accept ? L10n.text("已关联到「%@」", "\(suggestion.project.title)") : L10n.text("已忽略这条建议")
                refresh()
            } catch {
                notice = (error as? WorkspaceError)?.errorDescription ?? L10n.text("更新关联失败，请重试。")
                refresh()
            }
        }
    }
}

struct ProjectRecommendations: View {
    let model: Workbench
    let project: WorkspaceRecord
    @State private var suggestions = [ProjectSuggestion]()
    @State private var limit = 3
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            if failed {
                RecallButton(L10n.text("重试匹配历史资料")) { model.refresh() }.buttonStyle(Pill())
            } else if !suggestions.isEmpty {
                Text(L10n.text("推荐关联 · %@", "\(suggestions.count)")).font(ContentFont.panelTitle)
                ForEach(suggestions.prefix(limit)) { item in
                    HStack(spacing: ControlMetrics.inset) {
                        RecallButton { model.open(item.row) } label: {
                            VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                                RecallLabel(item.row.title, symbol: model.workspace[item.row.id.feature]?.glyph ?? "FileText")
                                    .lineLimit(1)
                                Text(verbatim: item.reason).font(ContentFont.caption).foregroundStyle(Palette.muted)
                                    .lineLimit(1).recallHelp(item.reason)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(FlatButton(.row))
                        RecallButton(L10n.text("忽略")) { model.resolveSuggestion(item, accept: false) }.buttonStyle(FlatButton(.compact))
                        RecallButton(L10n.text("关联")) { model.resolveSuggestion(item, accept: true) }.buttonStyle(Pill(compact: true))
                    }.disabled(model.busy)
                }
                if suggestions.count > limit {
                    RecallButton(L10n.text("查看更多")) { limit += 10 }.buttonStyle(FlatButton())
                }
            }
        }
        .padding(.bottom, suggestions.isEmpty ? 0 : ControlMetrics.sectionGap)
        .task(id: [model.request.generation, project.revision]) {
            do {
                let result = try await model.workspace.projectSuggestions(for: project)
                try Task.checkCancellation()
                suggestions = result
                failed = false
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct InboxSuggestion<Fallback: View>: View {
    let model: Workbench
    let row: WorkspaceRecord
    @ViewBuilder let fallback: () -> Fallback

    var body: some View {
        Group {
            if let match = model.inboxSuggestions[row.id], match.row.revision == row.revision {
                RecallMenu(.compact) {
                    RecallButton(L10n.text("关联「%@」", "\(match.project.title)")) { model.resolveSuggestion(match, accept: true) }
                    RecallButton(L10n.text("忽略这条建议")) { model.resolveSuggestion(match, accept: false) }
                } label: {
                    RecallLabel(match.project.title, symbol: "sparkles", size: 12).lineLimit(1)
                        .frame(maxWidth: ControlMetrics.choiceWidth, alignment: .trailing)
                }.recallHelp(match.reason)
            } else { fallback() }
        }
    }
}
