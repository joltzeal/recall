import SwiftUI
import RecallContracts

struct AssistantSheet: View {
    let desk: AssistantDesk
    let panel: AssistantDesk.Panel
    let refresh: () -> Void
    let onJobSaved: () -> Void
    @State private var book: BotBook
    @State private var profile = BotProfile()
    @State private var job = BotJob()
    @State private var title = ""
    @State private var text = ""
    @State private var destination = AssistantDesk.Destination.note
    @State private var attached = [RecordID: String]()
    @State private var target: WorkspaceRecord?
    @State private var picking = false
    @State private var telegram = false
    @State private var chat = ""
    @State private var token = ""
    @State private var issue: String?
    @State private var busy = false
    @Environment(\.dismiss) private var dismiss

    init(desk: AssistantDesk, panel: AssistantDesk.Panel, refresh: @escaping () -> Void,
         onJobSaved: @escaping () -> Void = {}) {
        self.onJobSaved = onJobSaved
        self.desk = desk
        self.panel = panel
        self.refresh = refresh
        let book = desk.snapshot.book
        _book = State(initialValue: book)
        _telegram = State(initialValue: book.settings.telegramChat != nil)
        _chat = State(initialValue: book.settings.telegramChat.map(String.init) ?? "")
        switch panel {
        case .job(let item): _job = State(initialValue: item)
        case .profile(let item): _profile = State(initialValue: item)
        case .use(let run):
            _title = State(initialValue: desk.job.name)
            _text = State(initialValue: run.result)
        case .skill(let run):
            _title = State(initialValue: String(run.text.prefix(18)))
            _text = State(initialValue: run.text)
        default: break
        }
    }

    private var heading: String {
        switch panel {
        case .job: book.jobs.contains(where: { $0.id == job.id }) ? L10n.text("任务设置") : L10n.text("新建任务")
        case .profile: L10n.text("助手与独立记忆")
        case .preferences: L10n.text("主动通知与渠道")
        case .use: L10n.text("采用成果")
        case .skill: L10n.text("提取为可复用技能")
        case .source(let item): item.title
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(heading).font(ContentFont.title).lineLimit(1)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch panel {
                    case .job: jobFields
                    case .profile:
                        RecallTextField(L10n.text("助手名称"), text: $profile.name)
                        field(L10n.text("角色与指令"), $profile.instructions)
                        field(L10n.text("独立记忆 · 该助手的各项工作都会带入这些内容"), $profile.memory)
                    case .preferences: preferences
                    case .use: adoption
                    case .skill:
                        RecallTextField(L10n.text("技能名称"), text: $title)
                        field(L10n.text("编辑通用处理步骤，保存后可在任务设置中选用"), $text)
                    case .source(let item): Text(item.text).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(3)
            }
            if let issue { Text(issue).foregroundStyle(Palette.warning).font(ContentFont.caption) }
            HStack {
                Spacer()
                RecallButton(L10n.text("关闭")) { dismiss() }.recallShortcut(.cancel)
                if case .source = panel { EmptyView() }
                else {
                    RecallButton(L10n.text("确认保存")) { save() }.buttonStyle(PrimaryButton()).recallShortcut(.submit)
                }
            }
        }.padding(20).frame(width: 510, height: 464).background(Palette.modal)
            .disabled(busy).interactiveDismissDisabled(busy)
    }

    private func field(_ label: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(ContentFont.caption).foregroundStyle(Palette.secondary)
            RecallTextArea(title: label, text: value).frame(minHeight: 84)
        }
    }

    @ViewBuilder private var jobFields: some View {
        RecallTextField(L10n.text("任务名"), text: $job.name)
        RecallSelect(title: L10n.text("所属助手"), selection: $job.bot, options: book.bots.map { ($0.id, $0.name) }, showsLabel: true)
            .disabled(book.jobs.contains { $0.id == job.id })
        field(L10n.text("目标或提醒内容"), $job.goal)
        if job.id != job.bot {
            RecallSelect(title: L10n.text("触发"), selection: $job.schedule,
                         options: BotSchedule.allCases.map { ($0, $0.localizedLabel) }, showsLabel: true)
                .onChange(of: job.schedule) {
                    if job.schedule == .watch { job.reminder = false }
                    if job.schedule != .manual { job.temporary = false }
                }
        }
        if job.schedule != .manual {
            if job.schedule == .interval || job.schedule == .watch {
                RecallStepper(L10n.text("每 %@ 分钟", "\(job.minutes)"), value: $job.minutes, in: 1...525600)
            }
            if job.schedule == .once || job.schedule == .weekly || job.schedule == .interval || job.schedule == .watch {
                RecallDatePicker(title: job.schedule == .weekly ? L10n.text("选择星期与时刻") : L10n.text("首次执行"), selection: $job.first)
            } else { RecallDatePicker(title: L10n.text("执行时间"), selection: $job.first, displayedComponents: .hourAndMinute) }
            if job.schedule != .watch {
                RecallCheckbox(L10n.text("仅本地提醒，跳过模型"), isOn: $job.reminder)
            }
            if job.reminder {
                RecallCheckbox(L10n.text("开启 macOS 通知中心"), isOn: $book.settings.desktop)
                if !book.settings.desktop {
                    Text(L10n.text("桌面通知已关闭，到点后可在助手消息中查看。")).font(ContentFont.caption)
                }
            } else {
                RecallTextField(L10n.text("关注的公开 HTTPS 网页（可选）"), text: $job.address)
                ForEach(job.sources, id: \.self) { id in
                    HStack {
                        Text(attached[id] ?? L10n.text("资料已失效")).lineLimit(1)
                        Spacer()
                        IconButton("xmark", L10n.text("移除")) { job.sources.removeAll { $0 == id } }
                    }
                }
                DropdownButton(title: L10n.text("选择定期读取的工作台记录"), presented: $picking)
                    .recallDropdown(isPresented: $picking) {
                        BotPicker(workspace: desk.workspace) { source in
                            if !job.sources.contains(source.id) { job.sources.append(source.id) }
                            attached[source.id] = source.title
                            picking = false
                        }
                    }
                RecallTextField(L10n.text("满足什么条件后暂停（可选）"), text: $job.stopWhen)
                RecallCheckbox(L10n.text("允许按计划向模型发送所选记录的最新内容、网页摘录、任务上下文和助手记忆"), isOn: $job.authorized)
            }
            if let next = job.next(after: .now) {
                Text(L10n.text("下次执行 %@", "\(next.formatted())")).font(ContentFont.caption).foregroundStyle(Palette.muted)
            }
        } else if job.id != job.bot {
            RecallCheckbox(L10n.text("临时对话"), isOn: $job.temporary)
        }
        if !book.skills.isEmpty {
            RecallMenu(L10n.text("套用技能")) {
                ForEach(book.skills.keys.sorted(), id: \.self) { name in
                    RecallButton(name) { job.instruction = book.skills[name] ?? "" }
                }
            }
        }
        field(L10n.text("处理要求"), $job.instruction)
        RecallSelect(title: L10n.text("通知"), selection: $job.delivery,
                     options: BotDelivery.allCases.map { ($0, $0.localizedLabel) }, showsLabel: true)
        if book.settings.telegramChat != nil {
            RecallCheckbox(L10n.text("通过已连接的 Telegram 私聊收发这项工作的内容"), isOn: $job.telegram)
        }
        RecallCheckbox(L10n.text("暂停任务"), isOn: $job.paused)
            .onChange(of: job) { previous, current in
                if previous.authorized && (previous.sources != current.sources ||
                    previous.address != current.address || previous.schedule != current.schedule ||
                    previous.goal != current.goal || previous.instruction != current.instruction ||
                    previous.stopWhen != current.stopWhen || previous.bot != current.bot ||
                    previous.reminder != current.reminder) {
                    job.authorized = false
                }
            }
            .task {
                for id in job.sources { attached[id] = try? await desk.workspace.assistantSource(id)?.title }
            }
    }

    @ViewBuilder private var preferences: some View {
        RecallCheckbox(L10n.text("macOS 通知中心"), isOn: $book.settings.desktop)
        RecallSelect(title: L10n.text("主动程度"), selection: $book.settings.initiative,
                     options: Initiative.allCases.map { ($0, $0.localizedLabel) }, showsLabel: true)
        if [.proactive, .active].contains(book.settings.initiative) {
            RecallCheckbox(L10n.text("检查今日和逾期待办"), isOn: $book.settings.inspectTasks)
            RecallCheckbox(L10n.text("检查一周没有进度的项目"), isOn: $book.settings.inspectProjects)
            RecallCheckbox(L10n.text("通过本地检索重新发现与新笔记、收藏有关的记录"), isOn: $book.settings.discover)
            RecallStepper(L10n.text("本地巡检间隔 %@ 分钟", "\(book.settings.interval)"), value: $book.settings.interval, in: 1...1440)
            RecallStepper(L10n.text("每日最多 %@ 条建议", "\(book.settings.dailyLimit)"), value: $book.settings.dailyLimit, in: 0...100)
        }
        RecallStepper(L10n.text("每日定时 AI 预算 %@ 次", "\(book.settings.aiBudget)"), value: $book.settings.aiBudget, in: 0...1000)
        RecallStepper(L10n.text("从 %@ 点开始通知", "\(book.settings.startHour)"), value: $book.settings.startHour, in: 0...23)
        RecallStepper(L10n.text("从 %@ 点静音", "\(book.settings.endHour)"), value: $book.settings.endHour, in: 1...24)
        Divider()
        RecallCheckbox(L10n.text("连接 Telegram 专用 Bot"), isOn: $telegram)
        if telegram {
            RecallTextField(L10n.text("本人私聊数字 ID"), text: $chat)
            RecallSecureField(L10n.text("Bot Token · 存入钥匙串，留空沿用"), text: $token)
            Text(L10n.text("仅接收指定私聊的文字。请在任务设置中允许投递，默认对话也需授权才能接收新消息。回复通知可继续原任务。更换账号或令牌后需重新授权。"))
                .font(ContentFont.caption).foregroundStyle(Palette.muted)
        }
    }

    @ViewBuilder private var adoption: some View {
        RecallSelect(title: L10n.text("保存到"), selection: $destination,
                     options: AssistantDesk.Destination.allCases.map { ($0, $0.localizedLabel) }, showsLabel: true)
            .onChange(of: destination) { target = nil }
        if let expected = destination.target {
            DropdownButton(title: target?.title ?? L10n.text("选择目标记录"), presented: $picking)
                .recallDropdown(isPresented: $picking) {
                    BotPicker(workspace: desk.workspace) { source in
                        picking = false
                        Task {
                            guard let owner = desk.workspace.feature(expected), owner.id == source.id.feature,
                                  let record = try? await owner.reader.list(query: "").first(where: { $0.id == source.id }) else {
                                issue = L10n.text("请选择与目标类型一致的记录。")
                                return
                            }
                            guard expected == destination.target else { return }
                            target = record
                            issue = nil
                        }
                    }
                }
            if let target {
                Text(target.values[destination == .appendNote ? "body" : "document"] ?? "")
                    .font(ContentFont.caption).foregroundStyle(Palette.muted).textSelection(.enabled)
            }
        }
        if destination == .note { RecallTextField(L10n.text("标题"), text: $title) }
        field(destination == .task ? L10n.text("待办内容") : L10n.text("确认要写入的内容"), $text)
    }

    private func save() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                switch panel {
                case .profile:
                    if let i = book.bots.firstIndex(where: { $0.id == profile.id }) {
                        book.bots[i] = profile
                        if let j = book.jobs.firstIndex(where: { $0.id == profile.id }) {
                            book.jobs[j].name = L10n.text("与 %@ 对话", "\(profile.name)")
                        }
                    } else {
                        book.bots.append(profile)
                        book.jobs.append(BotJob(id: profile.id, bot: profile.id, name: L10n.text("与 %@ 对话", "\(profile.name)")))
                    }
                    try await desk.save(book)
                    desk.select(profile.id)
                case .job:
                    try await desk.saveJob(job, in: book)
                    onJobSaved()
                case .preferences:
                    guard !telegram || (Int64(chat) ?? 0) > 0 else { throw WorkspaceError.invalid(L10n.text("请输入私聊数字 ID。")) }
                    book.settings.telegramChat = telegram ? Int64(chat) : nil
                    if !telegram || !token.isEmpty || desk.snapshot.book.settings.telegramChat != book.settings.telegramChat {
                        for i in book.jobs.indices { book.jobs[i].telegram = false }
                    }
                    try await desk.save(book, token: telegram && !token.isEmpty ? token : nil)
                case .use(let run):
                    guard let owner = book.jobs.first(where: { $0.id == run.job }) else { throw WorkspaceError.conflict }
                    try await desk.adopt(text, title: title, to: destination, target: target, botID: owner.bot, book: book)
                    refresh()
                    desk.perform(.read(run.id))
                case .skill:
                    guard !title.isEmpty, !text.isEmpty, book.skills[title] == nil else {
                        throw WorkspaceError.invalid(L10n.text("请填写新的技能名和处理要求。"))
                    }
                    book.skills[title] = text
                    try await desk.save(book)
                case .source: break
                }
                dismiss()
            } catch { issue = error.localizedDescription }
        }
    }
}
