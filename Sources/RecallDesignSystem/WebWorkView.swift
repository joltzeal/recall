import SwiftUI
import RecallContracts

extension WorkspaceRecord {
    var requiresBrowser: Bool { values["meta.browserOnly"] == "1" }
    var needsWebRead: Bool { values["sourceURL"] == nil || (hasSiteIconPreview && !requiresBrowser) }

    var webFailureSummary: String? {
        guard let stage = webFailureStage else { return nil }
        guard let date = webFailureDate else { return L10n.text("旧版记录 · ") + stage + L10n.text("，可重新处理") }
        return stage + " · " + date.formatted(date: .numeric, time: .standard)
    }

    var webStatus: String {
        if values["fetchPending"] != nil { return L10n.text("正在获取网页资料") }
        if values["webJob"] == "analyze" { return L10n.text("等待 AI 分析") }
        if values["webJob"] == "match" { return L10n.text("等待匹配项目") }
        if let reason = values["webFetchError"] ?? values["webIssue"] { return reason }
        if requiresBrowser { return L10n.text("已收藏，动态内容请在浏览器中查看") }
        if values["webResearch"] == "creating" { return L10n.text("上次建项未完成，可继续创建") }
        if hasSiteIconPreview { return L10n.text("仅有站点图标，可补读网页") }
        if !resourceProjects.isEmpty { return L10n.text("已关联项目资料") }
        if values["webCategory"] != nil { return L10n.text("已分析并索引") }
        return values["sourceURL"] != nil ? L10n.text("已读取并索引") : L10n.text("仅保存网址")
    }
}

extension Workbench {
    func queueWeb(_ items: [WorkspaceRecord], analyze: Bool, refresh: Bool) {
        editCollection {
            defer { self.refresh() }
            var queued = 0
            var issue: String?
            for row in items where row.webResource != nil && !row.needsWebWork {
                do {
                    try await self.workspace.processWeb(row, analyze: analyze, refresh: refresh)
                    queued += 1
                } catch {
                    issue = (error as? WorkspaceError)?.errorDescription ?? L10n.text("加入处理队列失败。")
                }
            }
            self.notice = L10n.text("已安排 %@ 项", "\(queued)") + (issue.map { " · " + $0 } ?? "")
        }
    }

    func stopWeb(_ row: WorkspaceRecord) {
        editCollection {
            try await self.workspace.stopWeb(row)
            self.refresh()
        }
    }

    func linkWeb(_ row: WorkspaceRecord, key: UUID, origin: ResourceLink.Origin?) {
        editCollection {
            _ = try await self.workspace.changeResource(row, project: key, origin: origin)
            self.refresh()
        }
    }
}

struct WebWorkView: View {
    let model: Workbench
    @State private var rows = [WorkspaceRecord]()
    @State private var guidance = [RecordID: ProjectGuidance]()
    enum Filter: String, CaseIterable {
        case pending = "待处理", failed = "失败", suggestions = "项目建议", all = "全部"
    }
    @State private var filter: Filter
    @State private var issue: String?

    init(model: Workbench, filter: Filter = .pending) {
        self.model = model
        _filter = State(initialValue: filter)
    }

    private var visible: [WorkspaceRecord] {
        rows.filter { row in
            switch filter {
            case .failed: row.webFailureStage != nil
            case .suggestions: guidance[row.id] != nil || row.values["webResearch"] == "creating"
            case .pending:
                row.needsWebWork || row.needsWebRead || guidance[row.id] != nil ||
                    row.values["webResearch"] == "creating" || row.webFailureStage != nil
            case .all: true
            }
        }
    }

    var body: some View {
        let items = visible
        let missing = items.filter { !$0.needsWebWork && $0.needsWebRead && model.workspace.provider(for: $0.value("url")) != nil }
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.text("网页处理与项目建议")).font(ContentFont.heading)
                Spacer()
                IconButton("X", L10n.text("关闭")) { model.collectionPanel = nil }.recallShortcut(.cancel)
            }
            HStack {
                ForEach(Filter.allCases, id: \.self) { item in
                    RecallButton(item.localizedLabel) { filter = item }.buttonStyle(Pill(selected: item == filter))
                }
                Spacer()
                RecallButton(L10n.text("补读 %@ 项", "\(missing.count)")) { model.queueWeb(missing, analyze: false, refresh: true) }
                    .buttonStyle(Pill()).disabled(missing.isEmpty || model.busy)
            }
            if let issue { Text(issue).foregroundStyle(Palette.warning) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty { Text(L10n.text("此处暂无网页")).foregroundStyle(Palette.muted) }
                    ForEach(items) { row in
                        let plan = guidance[row.id]
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                RecallButton { model.collectionPanel = nil; model.open(row) } label: {
                                    Text(verbatim: row.webTitle).lineLimit(1)
                                }.buttonStyle(FlatButton(.fitted))
                                if let failure = row.webFailureSummary {
                                    Text(failure).font(ContentFont.caption).foregroundStyle(Palette.warning)
                                }
                                Text(row.webStatus).foregroundStyle(Palette.secondary).recallHelp(row.webStatus)
                            }
                            Spacer()
                            if row.needsWebWork {
                                RecallLoading(row.webStatus)
                                RecallButton(L10n.text("停止")) { model.stopWeb(row) }
                            } else {
                                if plan?.research == true || row.values["webResearch"] == "creating" {
                                    RecallButton(L10n.text("建项…")) { model.collectionPanel = .research(row) }
                                }
                                if model.workspace.provider(for: row.value("url")) != nil {
                                    if model.workspace.collectionAI.webEnabled && model.workspace.ai != nil {
                                        if row.values["webCategory"] != nil && model.workspace.webSettings.policy.needsDecision(for: row) {
                                            RecallButton(L10n.text("匹配项目")) { model.queueWeb([row], analyze: false, refresh: false) }
                                        } else {
                                            RecallButton(row.values["sourceURL"] == nil ? L10n.text("读取并分析…") : L10n.text("分析…")) {
                                                model.collectionPanel = .webAnalysis([row])
                                            }
                                        }
                                    }
                                    RecallButton(L10n.text("重新读取")) { model.queueWeb([row], analyze: false, refresh: true) }
                                }
                            }
                        }.buttonStyle(Pill())
                        if plan?.research == true && !row.needsWebWork {
                            HStack {
                                Text(verbatim: row.researchReason ?? L10n.text("建议独立调研此仓库")).foregroundStyle(Palette.secondary)
                                Spacer()
                                RecallButton(L10n.text("忽略调研")) {
                                    model.editCollection {
                                        try await model.workspace.dismissWebResearch(row)
                                        model.refresh()
                                    }
                                }.buttonStyle(Pill()).disabled(model.busy)
                            }
                        }
                        ForEach(plan?.proposals ?? []) { link in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text((link.local ? L10n.text("本地推荐 · ") : L10n.text("模型推荐 · ")) + link.title).lineLimit(1)
                                    Text(verbatim: link.reason).foregroundStyle(Palette.secondary).lineLimit(2)
                                }
                                Spacer()
                                RecallButton(L10n.text("关联")) { model.linkWeb(row, key: link.id, origin: .accepted) }

                                RecallButton(L10n.text("忽略")) { model.linkWeb(row, key: link.id, origin: nil) }
                            }.buttonStyle(Pill()).disabled(model.busy)
                        }
                        Divider()
                    }
                }
            }
        }.padding(20).frame(width: 600, height: 454)
        .recallToast(model.toast?.undo == nil ? Bindable(model).toast : .constant(nil))
        .task(id: model.request.generation) {
            do {
                let all = try await model.workspace.collectionReader?.list(query: "") ?? []
                try Task.checkCancellation()
                let projects = try await model.workspace.feature(.projects)?.reader.list(query: "") ?? []
                let plans = try await ProjectGuidance.pending(in: all, projects: projects, policy: model.workspace.webSettings.policy)
                try Task.checkCancellation()
                guidance = plans
                rows = all.filter { $0.webResource != nil }
            } catch { if !Task.isCancelled { issue = L10n.text("读取网页列表失败。") } }
        }
    }
}

extension Array where Element == WorkspaceRecord {
    var webAnalysisTitle: String {
        if !isEmpty, allSatisfy({ $0.webResource == .post }) { return L10n.text("分析所选推文") }
        if !isEmpty, allSatisfy({ $0.webResource == .profile }) { return L10n.text("分析所选博主") }
        return L10n.text("分析所选网页")
    }
}

struct WebAnalysisReview: View {
    let model: Workbench
    let rows: [WorkspaceRecord]

    var body: some View {
        let items = rows.filter { !$0.needsWebWork && model.workspace.provider(for: $0.value("url")) != nil }
        VStack(alignment: .leading, spacing: 14) {
            Text(items.webAnalysisTitle).font(ContentFont.heading)
            if items.allSatisfy({ $0.webResource == .profile }) {
                Text(L10n.text("AI 将分析博主的公开昵称、用户名和简介，每项最多 8 KB。"))
            } else if items.allSatisfy({ $0.webResource == .post }) {
                Text(L10n.text("AI 将分析公开作者信息、正文和引用文字。纯媒体推文使用公开媒体描述。每条最多 8 KB。"))
            } else {
                Text(L10n.text("AI 将分析公开网页资料或 GitHub 仓库信息与代码片段，每项最多 8 KB。"))
                if items.contains(where: { $0.webResource?.isWebPage == true }) {
                    Text(L10n.text("将重新读取所选网页，正文摘录仅用于本次分析。")).foregroundStyle(Palette.secondary)
                }
            }
            if model.workspace.decision != nil, items.contains(where: model.workspace.webSettings.policy.needsDecision) {
                Text(L10n.text("将通过 Magpie 发送摘要、主题、AI 建议及已授权的项目画像，按你的规则匹配项目。")).foregroundStyle(Palette.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(items) { item in
                        Text(verbatim: item.webTitle).font(ContentFont.heading)
                        Text(verbatim: item.publicWebText.isEmpty ? item.value("url") : item.publicWebText)
                            .textSelection(.enabled).foregroundStyle(Palette.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                RecallButton(L10n.text("取消")) { model.collectionPanel = nil }.buttonStyle(Pill()).recallShortcut(.cancel)
                RecallButton(L10n.text("发送并分析 %@ 项", "\(items.count)")) {
                    model.collectionPanel = nil
                    model.queueWeb(items, analyze: true, refresh: false)
                }.buttonStyle(PrimaryButton()).disabled(items.isEmpty)
            }
        }.padding(20).frame(width: 566, height: 434)
    }
}

struct ProjectHistoryMatch: View {
    let model: Workbench
    let project: WorkspaceRecord
    @State private var items = [WorkspaceRecord]()
    @State private var selected = Set<RecordID>()
    @State private var issue: String?
    @State private var busy = false
    @State private var progress = ""

    var body: some View {
        let policy = model.workspace.webSettings.policy
        let allowed = policy.matchProjects && policy.projects.contains(project.id.key) && model.workspace.collectionAI.webEnabled
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.text("为「%@」匹配历史收藏", "\(project.title)")).font(ContentFont.heading).lineLimit(1)
            if allowed {
                Text(L10n.text("通过 Magpie 发送归一化摘要和项目画像，每条一次请求。匹配结果进入关联建议。"))
            } else {
                Text(L10n.text("启用收藏 AI，在「浏览器与网页」开启项目匹配并勾选此项目后可重新判断。也可直接关联选中项。"))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty { Text(L10n.text("暂未发现主题相近的已分析网页")).foregroundStyle(Palette.muted) }
                    ForEach(items) { row in
                        RecallCheckbox(row.title, isOn: Binding(get: { selected.contains(row.id) }, set: { enabled in
                            if enabled { selected.insert(row.id) } else { selected.remove(row.id) }
                        })).lineLimit(2)
                        Text(row.value("insight")).lineLimit(2).foregroundStyle(Palette.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if let issue { Text(issue).foregroundStyle(Palette.warning) }
            HStack {
                RecallButton(L10n.text("关闭")) { model.collectionPanel = nil }.recallShortcut(.cancel)
                Spacer()
                if busy { RecallLoading(progress, showsLabel: true) }
                if allowed { RecallButton(L10n.text("匹配 %@ 项", "\(selected.count)")) { run(match: true) }.disabled(selected.isEmpty) }
                RecallButton(L10n.text("关联选中资料")) { run(match: false) }.disabled(selected.isEmpty)
            }.buttonStyle(Pill())
        }.padding(20).frame(width: 570, height: 430).disabled(busy).interactiveDismissDisabled(busy)
        .task {
            do {
                let all = try await model.workspace.collectionReader?.list(query: "") ?? []
                items = await Task.detached { WebRanking.history(for: project, rows: all, policy: policy) }.value
            } catch { issue = L10n.text("历史资料读取失败。") }
        }
    }

    private func run(match: Bool) {
        busy = true
        let batch = items.filter { selected.contains($0.id) }
        Task {
            defer { busy = false; model.refresh() }
            do {
                for (index, row) in batch.enumerated() {
                    progress = "\(index + 1) / \(batch.count)"
                    if match { _ = try await model.workspace.matchWebPage(row, only: project.id.key) }
                    else { _ = try await model.workspace.changeResource(row, project: project.id.key, origin: .accepted) }
                    selected.remove(row.id)
                    items.removeAll { $0.id == row.id }
                }
                model.collectionPanel = match ? .web : nil
            } catch { issue = (error as? WorkspaceError)?.errorDescription ?? L10n.text("匹配失败，请稍后重试。") }
        }
    }
}
