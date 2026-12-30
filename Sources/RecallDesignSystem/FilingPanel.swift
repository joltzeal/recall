import SwiftUI
import RecallContracts

enum FilingPage: Equatable {
    case preview, history, settings, folder(String)

    var title: String {
        switch self {
        case .preview: L10n.text("智能整理")
        case .history: L10n.text("整理记录")
        case .settings: L10n.text("整理设置")
        case .folder(let path): path
        }
    }
}

struct FilingSettings: View {
    @Binding var options: FilingOptions

    var body: some View {
        SettingToggle(L10n.text("自动整理新收藏"),
                      L10n.text("新收藏加入后，模型会参考已授权的历史内容、文件夹名称和示例，自动归档高匹配项。"),
                      isOn: $options.automatic)
        SettingToggle(L10n.text("图片内容理解"), L10n.text("将图片预览交给支持视觉的文本模型。"), isOn: $options.images)
        if options.automatic {
            SettingToggle(L10n.text("自动创建文件夹"), isOn: $options.create)
            SettingToggle(L10n.text("自动归入已有文件夹"), isOn: $options.append)
        }
        SettingRow(L10n.text("整理强度")) {
            RecallSelect(title: L10n.text("整理强度"), selection: $options.strength, options: [
                (.careful, L10n.text("保守")), (.standard, L10n.text("标准")), (.broad, L10n.text("积极"))
            ])
        }
        SettingRow(L10n.text("自动建夹最少收藏数")) {
            RecallStepper(L10n.text("自动建夹最少收藏数"), value: $options.minimum, in: 2...12)
        }
    }
}

extension FilingProgress {
    var label: String {
        let title: String
        switch phase {
        case .content: title = L10n.text("分析收藏语义")
        case .grouping: title = L10n.text("识别共同主题")
        case .reviewing: title = L10n.text("检查归属关系")
        }
        return "\(title)  \(done) / \(total)"
    }
}

struct FilingPanel: View {
    let model: Workbench
    @State var page: FilingPage
    @State private var policy: CollectionAI.Settings
    @State private var plan = FilingPlan()
    @State private var showingPlan = false
    @State private var state = FilingState()
    @State private var history = [FilingRun]()
    @State private var progress: FilingProgress?
    @State private var job: Task<Void, Never>?
    @State private var saving = false
    @State private var error: String?
    @State private var detail = ""
    @State private var locked = false
    @State private var destination = ""
    @State private var confirming = false

    init(model: Workbench, page: FilingPage) {
        self.model = model
        _page = State(initialValue: page)
        _policy = State(initialValue: model.workspace.collectionAI.settings)
    }

    private var service: CollectionIntelligence { model.workspace.intelligence }
    private var paths: [String] {
        Set(model.rows.map(\.filingPath)).filter { !$0.isEmpty && !state.locked($0) }.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
            HStack {
                if page != .preview {
                    IconButton("chevron.left", L10n.text("返回")) { page = .preview }
                }
                RecallLabel(page.title, symbol: "sparkles").font(ContentFont.title).lineLimit(1)
                Spacer()
                if page == .preview && job == nil {
                    RecallButton(L10n.text("整理记录")) { page = .history }.buttonStyle(FlatButton(.compact))
                    IconButton("gearshape", L10n.text("整理设置")) { page = .settings }
                }
                IconButton("X", L10n.text("关闭")) { close() }.recallShortcut(.cancel)
            }.disabled(saving)
            Divider()
            Group {
                switch page {
                case .preview: preview
                case .settings: settings
                case .history: runs
                case .folder(let path): folder(path)
                }
            }.disabled(saving)
            if let error {
                Text(error).font(ContentFont.caption).foregroundStyle(Palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if saving { RecallLoading(L10n.text("正在保存")) }
        }
        .padding(ControlMetrics.popoverInset)
        .frame(width: 600, height: 436).modalSurface()
        .interactiveDismissDisabled(saving)
        .onDisappear { job?.cancel() }
        .task(id: page) { await load() }
    }

    private func load() async {
        error = nil
        do {
            state = try await service.filingState()
            switch page {
            case .history:
                history = try await service.filingHistory()
            case .folder(let path):
                detail = state.folders[path]?.detail ?? ""
                locked = state.folders[path]?.locked ?? false
            case .preview:
                if !showingPlan, let pending = try await service.pendingReview(), pending.version == state.version {
                    plan = pending
                    showingPlan = true
                }
            case .settings: break
            }
        } catch { report(error) }
    }

    private var settings: some View {
        ScrollView {
            SettingsGroup(L10n.text("收藏 AI")) {
                SettingToggle(L10n.text("智能整理"), isOn: $policy.smartFolders)
                SettingToggle(L10n.text("网页分析与调研"), isOn: $policy.webEnabled)
                SettingToggle(L10n.text("文字与文件摘要"), L10n.text("允许发送文字、文件提取文字和图片识别结果。"),
                              isOn: $policy.analyzeFiles)
                if policy.smartFolders { FilingSettings(options: $policy.filing) }
            }
        }
        .onChange(of: policy) { _, new in
            model.workspace.collectionAI.settings = new
            showingPlan = false
            model.refresh()
        }
    }

    @ViewBuilder private var preview: some View {
        if let progress {
            Spacer()
            RecallLoading(progress.label).frame(maxWidth: .infinity)
            Spacer()
            RecallButton(L10n.text("取消")) { job?.cancel() }.buttonStyle(Pill())
        } else if showingPlan {
            review
        } else {
            scope
        }
    }

    private var scope: some View {
        let rows = model.rows.filter { $0.filingPath.isEmpty && !state.held.contains($0.id.key) }
        let status = model.folderStatus
        return VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
            let count = Set(rows.map { $0.values["stackID"] ?? $0.id.key.uuidString }).count
            Text(L10n.text("待整理 %@ 项 · 共 %@ 条记录", "\(count)", "\(rows.count)")).font(ContentFont.heading)
            Text(L10n.text("按主题推荐文件夹和名称。先预览，再确认归档。已手动归档或移出的收藏会跳过。"))
            Divider()
            Text(L10n.text("本次发送范围")).font(ContentFont.heading)
            Text(L10n.text("通过 Magpie 发送以下已授权内容，以及可用的文件夹名称、说明和归档示例。"))
            if policy.webEnabled {
                RecallLabel(L10n.text("网页摘要或公开资料片段"), symbol: "globe")
            }
            if policy.analyzeFiles {
                RecallLabel(L10n.text("文字、文件提取内容和图片识别结果"), symbol: "doc.text")
            }
            if policy.filing.images {
                RecallLabel(L10n.text("图片预览"), symbol: "photo")
            }
            Spacer(minLength: 0)
            if status.failed && status.message == nil {
                Text(L10n.text("部分摘要或归类失败")).foregroundStyle(Palette.warning)
            }
            if let info = status.message { Text(info).foregroundStyle(Palette.muted) }
            HStack {
                if status.failed {
                    RecallButton(L10n.text("重试")) { Task { await service.retry() } }.buttonStyle(Pill())
                }
                if status.running { RecallLoading(status.progress?.label ?? L10n.text("正在分析收藏")) }
                Spacer()
                if policy.smartFolders && (policy.webEnabled || policy.analyzeFiles || policy.filing.images) {
                    RecallButton(L10n.text("分析并预览")) { analyze() }
                        .buttonStyle(PrimaryButton()).disabled(rows.isEmpty || status.running)
                } else {
                    RecallButton(L10n.text("整理设置")) { page = .settings }.buttonStyle(PrimaryButton())
                }
            }
        }.font(ContentFont.record)
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
            if !plan.groups.isEmpty {
                let proposed = plan.groups.reduce(0) { $0 + $1.items.count }
                Text(L10n.text("找到 %@ 项建议 · %@ 个目标文件夹", "\(proposed)", "\(Set(plan.groups.map(\.name)).count)"))
                    .font(ContentFont.heading)
            }
            if plan.missing > 0 {
                HStack {
                    Text(L10n.text("%@ 条缺少可用内容或授权", "\(plan.missing)")).foregroundStyle(Palette.muted)
                    RecallButton(L10n.text("整理设置")) { page = .settings }.buttonStyle(FlatButton(.compact))
                }
            }
            if plan.unavailableImages > 0 {
                Text(L10n.text("部分图片识别失败，请检查视觉模型。")).foregroundStyle(Palette.warning)
            }
            if plan.skippedStacks > 0 {
                Text(L10n.text("已保留 %@ 个归属不完整的堆叠", "\(plan.skippedStacks)")).foregroundStyle(Palette.muted)
            }
            if plan.groups.isEmpty {
                EmptyState("sparkles", L10n.text("暂未发现足够相关的收藏。"), size: .page)
            } else {
                let options = Array(Set(paths + plan.groups.map(\.name))).sorted()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
                        ForEach($plan.groups) { $group in
                            FilingGroupView(model: model, group: $group, options: options)
                        }
                    }
                }
            }
            HStack {
                RecallButton(L10n.text("重新分析")) { showingPlan = false }.buttonStyle(Pill())
                Spacer()
                RecallButton(L10n.text("确认整理 %@ 项", "\(plan.selectedCount)")) {
                    let reviewed = plan
                    perform { try await service.apply(reviewed) }
                }
                .buttonStyle(PrimaryButton()).disabled(plan.selectedCount == 0 || plan.groups.contains {
                    $0.selectedCount > 0 && $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                })
            }
        }.font(ContentFont.caption)
    }

    private var runs: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
                if history.isEmpty { Text(L10n.text("暂无整理记录")).foregroundStyle(Palette.muted) }
                ForEach(history) { run in
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(run.title).font(ContentFont.heading)
                            Text(run.date.formatted(date: .abbreviated, time: .shortened) + " · " +
                                 L10n.text("%@ 项", "\(run.changes.count)")).foregroundStyle(Palette.muted)
                            Text(verbatim: Set(run.changes.compactMap { $0.after ?? $0.before }).sorted().joined(separator: " · "))
                                .lineLimit(2)
                        }
                        Spacer()
                        if run.undone {
                            Text(L10n.text("已撤销")).foregroundStyle(Palette.muted)
                        } else {
                            RecallButton(L10n.text("撤销")) { perform { try await service.undoFiling(run.id) } }
                                .buttonStyle(Pill())
                        }
                    }
                    Divider()
                }
            }
        }
    }

    private func folder(_ path: String) -> some View {
        let targets = paths.filter { $0 != path && !$0.hasPrefix(path + "/") }
        return VStack(alignment: .leading, spacing: ControlMetrics.sectionGap) {
            RecallCheckbox(L10n.text("锁定文件夹，暂停自动归入"), isOn: $locked)
            RecallTextField(L10n.text("描述希望归入此处的内容"), text: $detail, axis: .vertical).lineLimit(2...4)
            HStack {
                Spacer()
                RecallButton(L10n.text("保存")) {
                    perform { try await service.editFolder(path, locked: locked, detail: detail, version: state.version) }
                }.buttonStyle(PrimaryButton())
            }
            Divider()
            if !targets.isEmpty {
                RecallSelect(title: L10n.text("合并到"), selection: $destination,
                             options: [("", L10n.text("选择文件夹"))] + targets.map { ($0, $0) }, showsLabel: true)
                    .onChange(of: destination) { _, _ in confirming = false }
            }
            Text(destination.isEmpty ? L10n.text("解散后，文件夹及子目录中的收藏会回到未归类。") :
                    L10n.text("将全部成员移入目标文件夹，保留子目录。")).foregroundStyle(Palette.muted)
            Spacer()
            HStack {
                Spacer()
                RecallButton(confirming ? L10n.text("确认操作") :
                                (destination.isEmpty ? L10n.text("解散文件夹") : L10n.text("合并文件夹"))) {
                    guard confirming else { confirming = true; return }
                    perform {
                        try await service.relocateFolder(path, to: destination.isEmpty ? nil : destination,
                                                         version: state.version)
                    }
                }.buttonStyle(Pill())
            }
        }
    }

    private func analyze() {
        guard job == nil else { return }
        error = nil
        progress = FilingProgress(phase: .content, done: 0, total: model.rows.count)
        job = Task {
            defer { progress = nil; job = nil }
            do {
                let result = try await service.preview { value in
                    await MainActor.run { progress = value }
                }
                try Task.checkCancellation()
                plan = result
                showingPlan = true
            } catch { report(error) }
        }
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await action()
                model.route.clearCollectionFilters()
                model.collectionUndo = []
                model.refresh()
                close()
            } catch { report(error) }
        }
    }

    private func close() {
        job?.cancel()
        model.collectionPanel = nil
    }

    private func report(_ failure: Error) {
        if Task.isCancelled { return }
        error = (failure as? WorkspaceError)?.errorDescription ?? L10n.text("智能整理失败，请检查模型后重试。")
    }
}

private extension FilingRun {
    var title: String {
        switch kind {
        case .automatic: L10n.text("自动整理新收藏")
        case .review: L10n.text("智能整理")
        case .merge: L10n.text("合并文件夹")
        case .dissolve: L10n.text("解散文件夹")
        }
    }
}

private struct FilingGroupView: View {
    let model: Workbench
    @Binding var group: FilingSuggestion
    let options: [String]
    @State private var expanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                RecallCheckbox(group.name, isOn: Binding(get: { group.selectedCount == group.items.count },
                    set: { value in
                        for index in group.items.indices { group.items[index].selected = value }
                    }), showsLabel: false)
                RecallTextField(L10n.text("文件夹名称"), text: $group.name)
                if options.contains(where: { $0 != group.name }) {
                    RecallMenu(.compact) {
                        ForEach(options.filter { $0 != group.name }, id: \.self) { path in
                            RecallButton(path) { group.name = path }
                        }
                    } label: { Text(L10n.text("合并到")) }
                }
                RecallButton {
                    expanded.toggle()
                } label: {
                    RecallLabel("\(group.selectedCount) / \(group.items.count)", symbol: expanded ? "chevron.up" : "chevron.down")
                }.buttonStyle(FlatButton(.compact))
            }
            Text(verbatim: group.detail).foregroundStyle(Palette.muted).lineLimit(2)
            if expanded {
                ForEach($group.items) { $item in
                    HStack {
                        let row = item.rows[0]
                        RecallCheckbox(row.displayCollectionTitle, isOn: $item.selected, showsLabel: false)
                        thumbnail(row)
                        Text(verbatim: row.displayCollectionTitle).lineLimit(1).truncationMode(.middle).recallHelp(row.displayCollectionTitle)
                        if item.rows.count > 1 { Text(L10n.text("共 %@ 项", "\(item.rows.count)")) }
                        Spacer()
                        if item.split { Text(L10n.text("拆出堆叠")).foregroundStyle(Palette.warning) }
                        else if item.review { Text(L10n.text("待确认")).foregroundStyle(Palette.muted) }
                        Text(item.score.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                    }
                }
            } else {
                RecallButton { expanded = true } label: {
                    HStack {
                        ForEach(group.items.prefix(7)) { item in thumbnail(item.rows[0]) }
                        if group.items.contains(where: \.split) {
                            Text(L10n.text("包含拆分建议")).foregroundStyle(Palette.warning)
                        } else if group.selectedCount == 0 {
                            Text(L10n.text("待确认")).foregroundStyle(Palette.muted)
                        }
                    }
                }.buttonStyle(FlatButton(.quiet))
            }
            Divider()
        }
    }

    private func thumbnail(_ row: WorkspaceRecord) -> some View {
        Group {
            if row.values["previewAspect"] != nil { CollectionCover(model: model, row: row) }
            else { Glyph.mark(row.collectionKind.symbol, 15) }
        }
        .frame(width: 42, height: 32)
        .background(Palette.input).clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
        .recallHelp(row.displayCollectionTitle)
    }
}
