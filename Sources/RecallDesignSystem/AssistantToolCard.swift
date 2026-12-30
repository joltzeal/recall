import SwiftUI
import RecallContracts

struct AssistantToolCard: View {
    let desk: AssistantDesk
    let run: BotRun
    let tool: BotTool
    let open: (RecordID) -> Void
    let refresh: () -> Void
    @State private var title = ""
    @State private var content = ""
    @State private var date = Date()
    @State private var scheduled = false
    @State private var initialized = false
    @State private var busy = false
    @State private var issue: String?

    var body: some View {
        RecallAIArtifact(title: tool.action.title, detail: detail) {
            if let record = tool.record {
                RecallButton(L10n.text("打开")) { open(record) }.buttonStyle(Pill())
            } else if case .reminder = tool.action, desk.jobs.contains(where: { $0.id == tool.id }) {
                RecallButton(L10n.text("查看提醒")) { desk.select(tool.id) }.buttonStyle(Pill())
            } else if run.unread && tool.state != .pending {
                IconButton("checkmark", L10n.text("标为已读")) { desk.perform(.read(run.id)) }
            }
        } content: {
            VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                if tool.state == .pending {
                    editor
                    HStack {
                        RecallButton(L10n.text("取消")) { decide(nil) }
                        Spacer()
                        RecallButton(confirmationTitle) {
                            decide(edited)
                        }.buttonStyle(PrimaryButton()).disabled(!initialized)
                    }
                } else if tool.state == .completed {
                    receipt
                }
                if let issue { Text(issue).font(ContentFont.caption).foregroundStyle(Palette.warning) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(busy)
        .onAppear {
            guard !initialized else { return }
            switch tool.action {
            case let .task(text, day):
                title = text
                scheduled = !day.isEmpty
                date = LocalDay.date(day) ?? .now
            case let .note(name, body):
                title = name
                content = body
            case let .reminder(message, when):
                content = message
                date = when
            default: break
            }
            initialized = true
        }
    }

    private var detail: String? {
        if tool.state == .pending { return L10n.text("待确认") }
        if tool.state == .completed {
            switch tool.action {
            case .observation, .command, .file, .process: return nil
            default: break
            }
        }
        return tool.receipt
    }

    private var confirmationTitle: String {
        switch tool.action {
        case .disk: L10n.text("检查系统盘空间")
        default: L10n.text("确认创建")
        }
    }

    @ViewBuilder private var entries: some View {
        ForEach(tool.files ?? []) { file in
            VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                Text(verbatim: file.url.path).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                let size = ByteCountFormatter.string(fromByteCount: file.bytes, countStyle: .file)
                let date = file.modified.formatted(date: .abbreviated, time: .shortened)
                Text(verbatim: "\(file.id) · \(file.kind) · \(size) · \(date)" + (file.complete ? "" : L10n.text(" · 部分统计")))
                    .font(ContentFont.caption).foregroundStyle(Palette.muted)
                    .textSelection(.enabled)
            }
        }
    }

    @ViewBuilder private var editor: some View {
        switch tool.action {
        case .task:
            RecallTextField(L10n.text("待办内容"), text: $title, axis: .vertical).lineLimit(1...5)
            RecallCheckbox(L10n.text("安排日期"), isOn: $scheduled)
            if scheduled { RecallDatePicker(title: L10n.text("计划日期"), selection: $date, displayedComponents: .date) }
        case .note:
            RecallTextField(L10n.text("标题（可选）"), text: $title)
            RecallTextArea(title: L10n.text("笔记正文"), text: $content).frame(height: 140)
        case .reminder:
            RecallTextField(L10n.text("提醒内容"), text: $content, axis: .vertical).lineLimit(1...4)
            RecallDatePicker(title: L10n.text("提醒时间"), selection: $date)
            Text(desk.snapshot.book.settings.desktop ? L10n.text("到时通过 macOS 通知") : L10n.text("到时在助手消息中提醒"))
                .font(ContentFont.caption).foregroundStyle(Palette.muted)
        case .disk:
            Text(L10n.text("读取这台 Mac 的可用空间和总容量。")).foregroundStyle(Palette.secondary)
        case .observation, .search, .clock, .command, .inspect, .plan, .file, .process, .trash: EmptyView()
        }
    }

    private var edited: BotAction {
        switch tool.action {
        case .task: .task(title: title, day: scheduled ? LocalDay.key(date) : "")
        case .note: .note(title: title, body: content)
        case .reminder: .reminder(message: content, date: date)
        default: tool.action
        }
    }

    @ViewBuilder private var receipt: some View {
        switch tool.action {
        case let .search(query):
            Text(L10n.text("关键词 · %@", "\(query)")).foregroundStyle(Palette.secondary)
            ForEach(tool.matches) { match in
                HStack {
                    RecallButton { open(match.id) } label: {
                        Text(verbatim: match.title).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(FlatButton(.row))
                    RecallButton(L10n.text("加入对话")) { attach(match.id) }.buttonStyle(Pill())
                        .disabled(desk.input.materials.contains { $0.record == match.id })
                }
            }
        case .inspect: entries
        case .observation, .file, .command, .process:
            entries
            if case let .process(_, arguments) = tool.action, let argv = arguments["argv"] {
                Text(verbatim: argv).font(ContentFont.caption).foregroundStyle(Palette.secondary).textSelection(.enabled)
            }
            ScrollView {
                Text(verbatim: tool.receipt).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 240)
        case .plan, .trash: EmptyView()
        case .disk: EmptyView()
        case let .task(_, day):
            Text(day.isEmpty ? L10n.text("未安排日期") : L10n.text("计划日期 · %@", "\(day)"))
        case let .reminder(message, _): Text(verbatim: message).textSelection(.enabled)
        case let .note(_, body): Text(verbatim: body).lineLimit(3).textSelection(.enabled)
        case .clock: EmptyView()
        }
    }

    private func attach(_ id: RecordID) {
        guard !busy else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                guard let source = try await desk.workspace.assistantSource(id) else { throw WorkspaceError.unavailable }
                guard desk.selected == run.job else { return }
                desk.input.append(BotMaterial(title: source.title, text: source.text, record: id))
                desk.page = .chat
                desk.query = ""
                await desk.load()
            } catch { issue = L10n.text("找不到这条资料，请重新检索。") }
        }
    }

    private func decide(_ action: BotAction?) {
        guard !busy else { return }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                try await desk.service.perform(.resolveTool(run: run.id, tool: tool.id, accepting: action))
                desk.handled?(run)
                await desk.reload()
                if action != nil { refresh() }
            } catch {
                issue = (error as? WorkspaceError)?.errorDescription ?? L10n.text("执行失败，已保留输入，请重试。")
                if error as? WorkspaceError == .conflict { await desk.reload() }
            }
        }
    }
}
