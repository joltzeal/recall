import SwiftUI
import RecallContracts

struct ProjectProfileView: View {
    let model: Workbench
    let row: WorkspaceRecord
    let agenda: ProjectAgenda
    @State private var showingHooks = false

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            HStack {
                Text(L10n.text("项目属性")).font(ContentFont.panelTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                if row.values["projectAccess"] == "1" {
                    RecallButton(L10n.text("复制工具交接说明")) { model.copy(row.toolInstructions()) }.buttonStyle(Pill(compact: true))
                }
                RecallButton(L10n.text("编辑属性")) { model.edit(row) }.buttonStyle(Pill(compact: true))
            }
            ForEach(["projectKind", "aliases", "tags"], id: \.self) { key in
                if let value = row.values[key], !value.isEmpty {
                    let titles = ["projectKind": L10n.text("类型"), "aliases": L10n.text("别名"), "tags": L10n.text("标签")]
                    line(titles[key] ?? key, value, source: row.values.projectSources[key])
                }
            }
            ForEach(row.values.projectProperties) { property in
                if property.kind == .project, let target = model.projects.first(where: { $0.id.key.uuidString == property.value }) {
                    RecallButton { model.showProject(target, tab: .all) } label: {
                        RecallLabel(property.name + "　" + target.title, symbol: "Link2")
                    }.buttonStyle(FlatButton(.compact))
                } else {
                    line(property.name, property.kind == .project ? L10n.text("项目已移走") : property.value, source: property.source)
                }
            }
            if agenda.total > 0 || row.values["reporter"] != nil {
                HStack(spacing: ControlMetrics.inset) {
                    RecallButton {
                        model.route.scroll = nil
                        model.route.tab = .kanban
                    } label: {
                        RecallLabel(L10n.text("看板　已完成 %@ / %@", "\(agenda.completed)", "\(agenda.total)"), symbol: "LayoutDashboard")
                    }
                    RecallButton {
                        model.route.scroll = nil
                        model.route.tab = .activity
                    } label: {
                        RecallLabel(L10n.text("项目动态"), symbol: "History")
                    }
                }.buttonStyle(FlatButton(.compact))
            }
            if let report = row.projectReportLabel, let time = Double(row.value("reportedAt")) {
                line(L10n.text("最近回传"), report + " · " + Date(timeIntervalSince1970: time).formatted(date: .abbreviated, time: .shortened))
            }
            if let service = model.workspace.projectHooks, !row.values.projectRoots.isEmpty {
                RecallDisclosure(L10n.text("自动回写"), isExpanded: $showingHooks) {
                    if showingHooks {
                        VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                            if row.values["projectAccess"] == "1" {
                                Text(L10n.text("启用后，请在客户端信任项目和钩子，开启新会话。文件编辑工具调用和每轮结果自动记入动态，工具根据实际工作提交进度和看板变更。"))
                            } else {
                                Text(L10n.text("请在「编辑属性」中允许本机工具读写并保存，再启用自动回写。"))
                            }
                            ForEach(row.values.projectRoots, id: \.self) { root in
                                Text(verbatim: root).lineLimit(1).truncationMode(.middle).recallHelp(root)
                                ForEach(ProjectHookClient.allCases, id: \.self) { client in
                                    ProjectHookRow(model: model, row: row, root: root, client: client, service: service)
                                }
                            }
                        }.font(ContentFont.caption).foregroundStyle(Palette.secondary)
                            .padding(.top, ControlMetrics.inset)
                    }
                }
            }
            if let time = Double(row.value("createdAt")) {
                line(L10n.text("创建时间"), Date(timeIntervalSince1970: time).formatted(date: .abbreviated, time: .shortened))
            }
            ForEach(row.values.additionalRoots, id: \.self) { path in
                HStack {
                    Glyph("Folder", 14)
                    Text(verbatim: path).lineLimit(1).truncationMode(.middle).recallHelp(path)
                    Spacer()
                    IconButton("Copy", L10n.text("复制目录"), size: 13, box: .compact) { model.copy(path) }
                    ProjectOpenMenu(model: model, project: row, path: path)
                }
            }
        }.padding(.bottom, ControlMetrics.sectionGap)
    }

    private func line(_ name: String, _ value: String, source: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: ControlMetrics.inset) {
            Text(verbatim: name).foregroundStyle(Palette.muted)
                .frame(width: ControlMetrics.choiceWidth, alignment: .leading)
            Text(verbatim: value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let source {
                Text(verbatim: source).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    .lineLimit(1).recallHelp(source)
            }
        }
    }
}

private struct ProjectHookRow: View {
    let model: Workbench
    let row: WorkspaceRecord
    let root: String
    let client: ProjectHookClient
    let service: any ProjectHookConfiguring
    @State private var state: ProjectHookState?
    @State private var saving = false
    @State private var failure: String?
    @State private var confirm = false

    var body: some View {
        HStack(spacing: ControlMetrics.inset) {
            Text(verbatim: client.name)
            Text(verbatim: client.directory + "/hooks.json").foregroundStyle(Palette.muted)
            Spacer()
            if let state {
                if state != .absent {
                    RecallButton(L10n.text("移除")) { update(false) }
                }
                if state != .installed {
                    RecallButton(state == .legacy ? L10n.text("更新配置") :
                        state == .outdated ? L10n.text("修复配置") : L10n.text("启用")) { confirm = true }
                        .disabled(row.values["projectAccess"] != "1")
                } else {
                    Text(row.values["projectAccess"] == "1" ? L10n.text("已配置") : L10n.text("已停用"))
                }
            } else if failure != nil {
                RecallButton(L10n.text("重试")) { Task { await load() } }
            } else { RecallLoading(L10n.text("正在读取"), delayed: true) }
        }
        .buttonStyle(Pill(compact: true)).disabled(saving)
        .task(id: row.revision) { await load() }
        .recallConfirmation(L10n.text("启用 %@ 自动回写？", "\(client.name)"), isPresented: $confirm) {
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("启用")) { update(true) }
        } message: {
            Text(L10n.text("将 Recall 的程序路径和项目标识写入此目录的 %@/hooks.json。客户端在会话开始时取得回写说明，并调用本机 Recall 记录编辑工具调用和每轮结果。", "\(client.directory)"))
            if client == .codex { Text(L10n.text("收到审批请求时提醒你在 Codex 中处理。")) }
        }
        if let failure { Text(verbatim: failure).foregroundStyle(Palette.warning) }
    }

    private func load() async {
        do {
            let current = try await service.state(client, at: root, project: row.id.key)
            guard !Task.isCancelled else { return }
            state = current
            failure = nil
        } catch {
            if !Task.isCancelled { failure = L10n.text("无法读取配置，请检查权限和 JSON 格式。") }
        }
    }

    private func update(_ enabled: Bool) {
        saving = true
        Task {
            defer { saving = false }
            do {
                if enabled {
                    guard let current = try await model.workspace.project(at: root, exact: true),
                          current.id == row.id, current.values["projectAccess"] == "1" else { throw WorkspaceError.conflict }
                }
                try await service.set(client, at: root, project: row.id.key, enabled: enabled)
                await load()
            } catch {
                failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("无法更新自动回写配置，请检查目录权限。")
            }
        }
    }
}

extension WorkspaceRecord {
    var projectReportLabel: String? {
        guard let actor = values["reporter"] else { return nil }
        return actor + (values["reportStatus"].map { " · " + $0 } ?? L10n.text(" · 已提交更新"))
    }
}
