import SwiftUI
import RecallContracts

struct AssistantExecution: View {
    let run: BotRun
    let live: BotActivity?
    let desk: AssistantDesk
    let open: (RecordID) -> Void
    let refresh: () -> Void

    var body: some View {
        if let live {
            let title = live.current.isEmpty ? L10n.text("正在分析结果") : live.current
            RecallAIRunActivity(title: title, detail: L10n.text("%@ 次调用", "\(live.recent.count)"), running: true) {
                plan(live.steps)
                ForEach(live.recent.indices, id: \.self) { index in
                    Text(verbatim: live.recent[index]).font(ContentFont.caption).foregroundStyle(Palette.muted)
                }
            }
            if !live.output.isEmpty {
                Text(verbatim: live.output).lineLimit(5).truncationMode(.head)
                    .font(ContentFont.codeCaption).foregroundStyle(Palette.secondary).textSelection(.enabled)
            }
        } else if !run.toolCards.isEmpty && !run.active {
            let failures = run.toolCards.filter { $0.state == .failed }.count
            let suffix = failures > 0 ? L10n.text(" · %@ 次失败", "\(failures)") : ""
            RecallAIRunActivity(title: L10n.text("执行过程"), detail: L10n.text("%@ 次调用", "\(run.toolCards.count)") + suffix,
                                symbol: "point.3.connected.trianglepath.dotted") {
                plan(run.latestPlan)
                ForEach(run.toolCards) { item in
                    if item.isObservation {
                        RecallAIRunActivity(title: item.action.title, detail: timing(item),
                                            symbol: icon(item), warning: item.state == .failed) {
                            if item.state == .failed {
                                Text(verbatim: item.receipt).foregroundStyle(Palette.warning)
                                    .font(ContentFont.record).textSelection(.enabled)
                            } else {
                                AssistantToolCard(desk: desk, run: run, tool: item, open: open, refresh: refresh)
                            }
                        }
                    } else {
                        HStack {
                            Glyph(icon(item), 13)
                            Text(verbatim: item.action.title)
                            Text(verbatim: timing(item)).font(ContentFont.caption).monospacedDigit()
                        }.font(ContentFont.record).foregroundStyle(Palette.muted)
                    }
                }
            }
        }
    }

    @ViewBuilder private func plan(_ steps: [BotPlanStep]) -> some View {
        if !steps.isEmpty {
            Text(run.active ? L10n.text("执行计划") : L10n.text("最后一次计划")).font(ContentFont.heading)
            ForEach(steps.indices, id: \.self) { index in
                let step = steps[index]
                HStack(alignment: .firstTextBaseline, spacing: ControlMetrics.inset) {
                    Glyph(symbol(step.state), 13)
                    Text(verbatim: step.text).fixedSize(horizontal: false, vertical: true)
                }
                .font(ContentFont.record)
                .foregroundStyle(step.state == .running && run.active ? Palette.focus : Palette.secondary)
            }
            Divider()
        }
    }

    private func timing(_ item: BotTool) -> String {
        var parts = [String]()
        if item.state == .failed { parts.append(L10n.text("失败")) }
        if item.state == .pending { parts.append(L10n.text("待确认")) }
        if item.state == .declined { parts.append(L10n.text("已取消")) }
        if let date = item.started { parts.append(date.formatted(date: .omitted, time: .standard)) }
        if let duration = item.duration { parts.append(String(format: "%.2f s", duration)) }
        return parts.joined(separator: " · ")
    }

    private func icon(_ item: BotTool) -> String {
        if item.state == .failed { return "exclamationmark.triangle" }
        switch item.action {
        case .command, .process: return "terminal"
        case .inspect: return "folder"
        case .plan: return "checklist"
        case .file: return "doc"
        default: return "circle"
        }
    }

    private func symbol(_ state: BotPlanStep.State) -> String {
        switch state {
        case .done: "checkmark.circle.fill"
        case .running: run.active ? "circle.dotted" : "circle"
        case .pending: "circle"
        case .skipped: "minus.circle"
        }
    }
}

extension BotTool {
    var isObservation: Bool {
        if state == .failed { return true }
        return switch action {
        case .observation, .inspect, .command, .clock, .disk, .process: state == .completed
        case .file(let op, _): !op.writes
        default: false
        }
    }

    var isPlan: Bool {
        if case .plan = action { return true }
        return false
    }
}

struct AssistantFileReview: View {
    let run: BotRun
    let desk: AssistantDesk
    let refresh: () -> Void
    @State private var selected = Set<UUID>()
    @State private var busy = false
    @State private var errors = [UUID: String]()

    private var changes: [BotTool] { run.toolCards.filter { $0.isFileChange && $0.state != .failed } }
    private var pending: [BotTool] { changes.filter { $0.state == .pending } }
    private var choices: [BotTool] { pending.count == 1 ? pending : pending.filter { selected.contains($0.id) } }

    var body: some View {
        if !changes.isEmpty {
            if pending.isEmpty {
                RecallAIRunActivity(title: L10n.text("文件操作"), detail: summary, symbol: "folder") {
                    reviews
                }
            } else {
                pendingReview
            }
        }
    }

    private var pendingReview: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.popoverInset) {
            HStack {
                Text(L10n.text("确认文件操作")).font(ContentFont.title).foregroundStyle(Palette.ink)
                Text(verbatim: summary).font(ContentFont.caption).foregroundStyle(Palette.muted)
                Spacer(minLength: 0)
                if pending.count > 1 {
                    let ids = Set(pending.map(\.id))
                    RecallCheckbox(L10n.text("全选"), isOn: Binding(get: { ids.isSubset(of: selected) },
                                                     set: { selected = $0 ? ids : [] }))
                }
            }
            Divider()
            reviews
            controls
        }
        .padding(ControlMetrics.panelInset)
        .background(Palette.section, in: RoundedRectangle(cornerRadius: ControlMetrics.dropdownRadius))
        .disabled(busy)
    }

    private var reviews: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.popoverInset) {
            ForEach(changes) { item in
                if item.id != changes.first?.id { Divider() }
                review(item)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: String {
        let count = changes.filter { $0.state == .completed }.count
        if !pending.isEmpty { return L10n.text("已选 %@ / %@", "\(choices.count)", "\(pending.count)") }
        let declined = changes.count - count
        if count == 0 { return L10n.text("已取消 %@ 项", "\(declined)") }
        return L10n.text("已执行 %@ 项", "\(count)") + (declined > 0 ? L10n.text(" · 已取消 %@ 项", "\(declined)") : "")
    }

    private func review(_ item: BotTool) -> some View {
        VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
            let source = item.files?.first
            let name = source?.url.lastPathComponent ?? item.change?.target.lastPathComponent ?? item.action.title
            HStack(spacing: ControlMetrics.inset) {
                if item.state == .pending && pending.count > 1 {
                    RecallCheckbox(name, isOn: Binding(get: { selected.contains(item.id) }, set: { value in
                        if value { selected.insert(item.id) } else { selected.remove(item.id) }
                    }))
                } else {
                    Glyph(source?.folder == true ? "folder" : "doc", 14).foregroundStyle(Palette.muted)
                    Text(verbatim: name)
                }
                Spacer(minLength: 0)
                Text(verbatim: item.state == .pending ? item.action.title : item.receipt)
                    .font(ContentFont.caption).foregroundStyle(Palette.secondary).fixedSize()
            }.font(ContentFont.heading).foregroundStyle(Palette.ink)
            if let file = source {
                path(file.url)
                let size = ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file)
                Text(verbatim: "\(file.id) · \(size) · \(file.modified.formatted())")
                    .font(ContentFont.caption).foregroundStyle(Palette.muted).textSelection(.enabled)
            }
            if let preview = item.change {
                if preview.original == nil {
                    path(preview.target, prefix: source == nil ? "" : "→ ")
                }
                if let updated = preview.updated {
                    if let original = preview.original {
                        DocumentComparison(current: original, candidate: updated, label: L10n.text("修改后"), currentLabel: L10n.text("修改前"))
                            .frame(height: AssistantTheme.diffHeight)
                    } else {
                        RecallAIRunActivity(title: L10n.text("预览新文件"), symbol: "doc.text") {
                            ScrollView {
                                Text(verbatim: updated).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.frame(height: 150)
                        }
                    }
                }
            }
            if item.state == .pending {
                switch item.action {
                case .trash(_, let reason):
                    Text(verbatim: reason).foregroundStyle(Palette.secondary)
                    if item.files?.first?.folder == true {
                        Text(L10n.text("将整个文件夹和子项移入废纸篓。")).foregroundStyle(Palette.warning)
                    }
                case .file(_, let fields): Text(verbatim: fields["reason"] ?? "").foregroundStyle(Palette.secondary)
                default: EmptyView()
                }
                if let error = errors[item.id] {
                    Text(verbatim: error).font(ContentFont.caption).foregroundStyle(Palette.warning)
                }
            }
        }.font(ContentFont.record).fixedSize(horizontal: false, vertical: true)
    }

    private func path(_ url: URL, prefix: String = "") -> some View {
        Text(verbatim: prefix + url.path).lineLimit(1).truncationMode(.middle)
            .textSelection(.enabled).font(ContentFont.caption).foregroundStyle(Palette.muted)
            .recallHelp(url.path)
    }

    private var controls: some View {
        let trash = choices.filter { if case .trash = $0.action { return true }; return false }
        let title = trash.isEmpty ? L10n.text("确认执行") : (trash.count == choices.count ? L10n.text("确认移入废纸篓") : L10n.text("执行并移入废纸篓"))
        return HStack {
            RecallButton(pending.count == 1 ? L10n.text("取消") : L10n.text("取消所选")) { resolve(choices, approve: false) }
            Spacer()
            RecallButton(title) { resolve(choices, approve: true) }
                .buttonStyle(PrimaryButton())
        }.disabled(choices.isEmpty)
    }

    private func resolve(_ items: [BotTool], approve: Bool) {
        guard !busy, !items.isEmpty else { return }
        busy = true
        Task {
            defer { busy = false }
            let results = await desk.resolveFiles(run: run, items: items, approve: approve)
            errors = results
            selected = Set(results.keys)
            if results.count < items.count { refresh() }
        }
    }
}

extension AssistantDesk {
    /// Per-item receipts make partial failures retryable without repeating successes.
    func resolveFiles(run: BotRun, items: [BotTool], approve: Bool) async -> [UUID: String] {
        var errors = [UUID: String]()
        let chosen = Set(items.map(\.id))
        for item in run.toolCards where item.isFileChange && chosen.contains(item.id) && item.state == .pending {
            do {
                try await service.perform(.resolveTool(run: run.id, tool: item.id, accepting: approve ? item.action : nil))
            } catch {
                errors[item.id] = (error as? WorkspaceError)?.errorDescription ?? L10n.text("操作失败，请核对后重试。")
            }
        }
        await reload()
        if errors.isEmpty && !history.contains(where: { $0.id == run.id && $0.needsMe }) { handled?(run) }
        return errors
    }
}
