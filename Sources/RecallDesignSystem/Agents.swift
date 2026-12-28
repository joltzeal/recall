import SwiftUI
import RecallContracts

extension Workbench {
    func importProject(_ url: URL) async {
        guard overlay == nil, !busy, let owner = workspace.feature(.projects) else { return }
        busy = true
        defer { busy = false }
        do {
            let existing = try await workspace.projectForImport(url)
            guard !Task.isCancelled, overlay == nil else { return }
            if let existing {
                showProject(existing, tab: .all)
                notice = L10n.text("此目录已属于「%@」", "\(existing.title)")
            } else {
                var draft = owner.draft(text: url.lastPathComponent)
                draft.values["path"] = url.path
                sheet = .edit(draft)
            }
        } catch {
            notice = (error as? WorkspaceError)?.errorDescription ?? L10n.text("无法读取项目目录。")
        }
    }

    func launch(_ target: ProjectApplication, at path: String) {
        guard let openProject else { return }
        Task {
            do { try await openProject(path, target) }
            catch let issue as AntigravityFolderChoice {
                antigravityFolder = (path, issue.multiple)
            }
            catch { notice = (error as? WorkspaceError)?.errorDescription ?? L10n.text("打开项目失败。") }
        }
    }
}

struct ProjectOpenMenu: View {
    let model: Workbench
    let project: WorkspaceRecord
    let path: String

    var body: some View {
        if model.openProject != nil {
            RecallMenu(.compact) {
                ForEach(ProjectApplication.common, id: \.self) { app in
                    RecallButton(L10n.text("用 %@ 打开", "\(app.name)")) { model.launch(app, at: path) }
                }
                if project.values["projectAccess"] == "1" {
                    RecallSubmenu(L10n.text("复制回写说明并打开")) {
                        ForEach(ProjectApplication.common, id: \.self) { app in
                            RecallButton(app.name) {
                                model.copy(project.toolInstructions(actor: app.actor))
                                model.launch(app, at: path)
                            }
                        }
                    }
                }
                Divider()
                RecallButton(L10n.text("其他应用…")) {
                    guard let url = RecallFilePanel.open(title: L10n.text("选择应用程序"), prompt: L10n.text("打开")).first else { return }
                    model.launch(.selected(url), at: path)
                }
            } label: {
                MenuTitle(title: L10n.text("打开方式"), symbol: "Terminal")
            }.fixedSize()
        }
    }
}

extension PageContent {
    var agentGroups: some View {
        let available = rows.filter { !$0.values.projectRoots.isEmpty }
        return ForEach(ProjectApplication.common, id: \.self) { target in
            let sources = target.sources(in: model.agents)
            heading(target.name) {
                if preferences.showAgentSources, !sources.isEmpty {
                    Text(sources.map(\.localizedLabel).joined(separator: " · ")).foregroundStyle(Palette.muted)
                }
                RecallMenu(L10n.text("打开项目")) {
                    ForEach(available) { project in
                        ForEach(project.values.projectRoots, id: \.self) { path in
                            RecallButton(project.title + " · " + path) { model.launch(target, at: path) }
                        }
                    }
                    Divider()
                    RecallButton(L10n.text("选择目录…")) {
                        if let url = chooseDirectory() { model.launch(target, at: url.path) }
                    }
                }
            }
        }
    }
}
