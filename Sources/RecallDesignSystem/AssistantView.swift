import SwiftUI
import RecallContracts

struct AssistantMenu: View {
    @Bindable var desk: AssistantDesk
    let metrics: Metrics

    var body: some View {
        VStack(spacing: 4) {
            HStack {
                Text(L10n.text("助手")).font(ContentFont.title)
                Spacer()
                IconButton("gearshape", L10n.text("主动通知与渠道"), tint: Palette.glassInk) { desk.sheet = .preferences }
            }.padding(.leading, 9).frame(height: metrics.navHeading)
            RecallSearchField(L10n.text("搜索任务"), text: $desk.filter, size: .compact)
            ScrollView {
                VStack(alignment: .leading, spacing: metrics.navSpacing) {
                    row(L10n.text("新对话"), "square.and.pencil", selected: desk.composingNew && desk.page == .chat) { desk.newChat() }
                    row(L10n.text("新建持续任务"), "plus") { desk.sheet = .job(BotJob(bot: desk.job.bot)) }
                    row(L10n.text("快捷交办"), "bolt") { desk.quick?() }
                    row(L10n.text("需要你"), "bell", count: desk.notifications.filter(\.needsMe).count, selected: desk.page == .inbox && desk.needsFilter == true) {
                        desk.showInbox(needsMe: true)
                    }
                    row(L10n.text("新成果"), "tray", count: desk.notifications.filter { !$0.needsMe }.count,
                        selected: desk.page == .inbox && desk.needsFilter == false) {
                        desk.showInbox(needsMe: false)
                    }
                    group(L10n.text("最近对话"), "text.bubble") { $0.schedule == .manual && $0.temporary }
                    HStack {
                        heading(L10n.text("常用助手"))
                        Spacer()
                        IconButton("plus", L10n.text("创建专用助手"), size: 13) { desk.sheet = .profile(BotProfile()) }
                    }
                    ForEach(desk.snapshot.book.bots) { profile in
                        if let job = desk.jobs.first(where: { $0.id == profile.id }) {
                            taskRow(job, symbol: "sparkles")
                        }
                    }
                    group(L10n.text("持续工作"), "repeat") { $0.schedule == .manual && !$0.temporary }
                    group(L10n.text("例行工作"), "clock") { $0.schedule != .manual }
                }
            }
            Divider()
            row(L10n.text("后台任务"), "clock.arrow.circlepath", count: desk.running.count, selected: desk.page == .running) {
                desk.page = .running
            }
        }.padding(.horizontal, metrics.navInset).padding(.bottom, 10)
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(ContentFont.caption).foregroundStyle(Palette.glassLabel)
            .padding(.leading, 9).padding(.top, 10)
    }

    @ViewBuilder private func group(_ title: String, _ symbol: String, include: (BotJob) -> Bool) -> some View {
        let tasks = desk.jobs.filter { $0.id != $0.bot && include($0) }
        if !tasks.isEmpty {
            heading(title)
            ForEach(tasks.reversed()) { task in taskRow(task, symbol: symbol) }
        }
    }

    @ViewBuilder private func taskRow(_ job: BotJob, symbol: String) -> some View {
        if desk.filter.isEmpty || job.name.localizedStandardContains(desk.filter) {
            let selected = desk.selected == job.id && desk.page != .inbox && desk.page != .running
            let icon = job.paused ? "pause.circle" : desk.running.contains { $0.job == job.id } ? "circle.dashed" : symbol
            row(job.name, icon, count: desk.notifications.filter { $0.job == job.id }.count, selected: selected) {
                desk.select(job.id)
            }.recallContextMenu {
                RecallButton(L10n.text("任务设置")) { desk.sheet = .job(job) }
                RecallButton(job.paused ? L10n.text("恢复") : L10n.text("暂停")) { desk.setPaused(job) }
                if job.id == job.bot, job.bot != BotProfile.primary,
                   let profile = desk.snapshot.book.bots.first(where: { $0.id == job.bot }) {
                    RecallButton(L10n.text("删除助手…"), role: .destructive) {
                        desk.pendingDeletion = (profile, desk.snapshot.book)
                    }
                }
            }
        }
    }

    @Namespace private var selection

    private func row(_ title: String, _ symbol: String, count: Int = 0, selected: Bool = false,
                     action: @escaping () -> Void) -> some View {
        RecallButton(action: action) {
            HStack(spacing: 9) {
                Glyph(symbol)
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
                if count > 0 { Text("\(count)").font(ContentFont.caption) }
            }.padding(.horizontal, 9).frame(height: metrics.navRow)
                .modifier(SidebarSurface(active: selected, selection: selection))
        }.buttonStyle(FlatButton(.quiet, selected: selected, radius: ControlMetrics.navRadius)).recallHelp(title)
    }
}

struct AssistantView: View {
    @Bindable var desk: AssistantDesk
    let metrics: Metrics
    let open: (RecordID) -> Void
    let refresh: () -> Void
    @State private var comparison: BotRun?
    @State private var version: UUID?
    @State private var searching = false
    private var overview: Bool { desk.page == .inbox || desk.page == .running }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let issue = desk.issue {
                HStack {
                    Text(issue).foregroundStyle(Palette.warning)
                    IconButton("xmark", L10n.text("关闭")) { desk.issue = nil }
                }.padding(6)
            }
            if overview {
                summary
            } else if desk.composingNew && desk.page == .chat {
                VStack(alignment: .leading, spacing: ControlMetrics.panelInset) {
                    Text(L10n.text("想让我做什么？")).font(ContentFont.display).foregroundStyle(Palette.ink)
                    BotComposer(desk: desk, input: desk.input, job: desk.job, compact: false) {
                        desk.focusRun = nil
                        clearSearch()
                    }.id(desk.job.id)
                }
                .frame(maxWidth: AssistantTheme.conversationWidth)
                .padding(.horizontal, metrics.inset)
                .frame(maxHeight: .infinity)
            } else {
                thread.frame(maxWidth: desk.page == .chat ? AssistantTheme.conversationWidth + 2 * metrics.inset : .infinity)
                if desk.page == .chat {
                    BotComposer(desk: desk, input: desk.input, job: desk.job, compact: false) {
                        desk.focusRun = nil
                        clearSearch()
                    }.id(desk.job.id).frame(maxWidth: AssistantTheme.conversationWidth)
                        .padding(.horizontal, metrics.inset).padding(.vertical, metrics.short ? 9 : 18)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: desk.selected) { searching = false }
        .task { await desk.reload() }
        .recallConfirmation(L10n.text("删除助手？"), isPresented: Binding(
            get: { desk.pendingDeletion != nil },
            set: { if !$0 { desk.pendingDeletion = nil } }
        ), presenting: desk.pendingDeletion) { target in
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("删除助手"), role: .destructive) {
                Task {
                    do { try await desk.deleteProfile(target.profile, from: target.book) }
                    catch { desk.issue = error.localizedDescription }
                }
            }
        } message: { target in
            Text(L10n.text("将删除「%@」的指令、记忆和所属任务，停止运行与通知。历史记录保留在本机。", target.profile.name))
        }
        .recallSheet(item: $desk.sheet) { panel in
            AssistantSheet(desk: desk, panel: panel, refresh: refresh)
        }
        .recallSheet(item: $comparison) { run in
            AssistantComparison(desk: desk, current: run)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            let name = overview ? desk.page.localizedLabel : desk.job.name
            RecallLabel(name, symbol: "bubble.left.and.bubble.right", size: 16)
                .font(ContentFont.title).recallHelp(name)
            if !metrics.narrow && !overview && !desk.composingNew && !desk.job.temporary {
                Text(desk.job.paused ? L10n.text("已暂停") : desk.job.schedule.localizedLabel)
                    .font(ContentFont.caption).foregroundStyle(Palette.muted).fixedSize()
            }
            Spacer(minLength: ControlMetrics.inset).frame(height: ControlMetrics.titleBar).background(WindowDragArea())
            if overview {
                RecallButton(L10n.text("返回对话")) { desk.page = .chat }.buttonStyle(Pill())
            } else if !desk.composingNew {
                if !metrics.narrow && desk.page == .chat {
                    IconButton("magnifyingglass", L10n.text("搜索对话")) { toggleSearch() }
                }
                ForEach([AssistantDesk.Page.chat, .results, .materials], id: \.rawValue) { tab in
                    RecallTab(title: tab.localizedLabel, selected: desk.page == tab) { desk.page = tab }.fixedSize()
                }
                Palette.divider.frame(width: ControlMetrics.hairline, height: ControlMetrics.checkSize)
                    .padding(.horizontal, ControlMetrics.labelSpacing)
                IconButton("rectangle.on.rectangle", L10n.text("快捷交办")) { desk.quick?() }
                IconButton("slider.horizontal.3", L10n.text("任务设置")) { desk.sheet = .job(desk.job) }
            }
            RecallIconMenu(title: L10n.text("更多操作")) {
                if desk.page == .chat && !desk.composingNew { RecallButton(L10n.text("搜索对话")) { toggleSearch() } }
                RecallButton(L10n.text("任务列表")) { desk.page = .running }
                RecallButton(L10n.text("新对话")) { desk.newChat() }
                RecallButton(L10n.text("新建持续任务")) { desk.sheet = .job(BotJob(bot: desk.job.bot)) }
                RecallButton(L10n.text("助手与记忆")) { desk.sheet = .profile(desk.bot) }
                if !overview && desk.bot.id != BotProfile.primary {
                    RecallButton(L10n.text("删除助手…"), role: .destructive) {
                        desk.pendingDeletion = (desk.bot, desk.snapshot.book)
                    }
                }
                if !desk.composingNew {
                    RecallButton(desk.job.paused ? L10n.text("恢复任务") : L10n.text("暂停任务")) { desk.setPaused(desk.job) }
                }
                if desk.job.schedule != .manual && !desk.job.reminder {
                    RecallButton(L10n.text("立即运行")) { desk.perform(.runNow(desk.job.id)) }.disabled(desk.job.paused)
                }
                RecallButton(L10n.text("主动通知与渠道")) { desk.sheet = .preferences }
                RecallButton(L10n.text("立即巡检")) { desk.perform(.inspect) }
                RecallButton(L10n.text("返回工作台")) { desk.visible = false }
            }
        }.workspaceHeader(metrics)
    }

    private var summary: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if desk.page == .inbox {
                    ForEach(desk.needsFilter.map { [$0] } ?? [true, false], id: \.self) { needed in
                        Text(needed ? L10n.text("需要你") : L10n.text("新成果")).font(ContentFont.title)
                        let list = desk.notifications.filter { $0.needsMe == needed }
                        if list.isEmpty { Text(L10n.text("暂无消息")).foregroundStyle(Palette.muted) }
                        ForEach(list) { run in
                            HStack {
                                RecallButton {
                                    desk.show(run)
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(desk.jobs.first { $0.id == run.job }?.name ?? "Recall").bold()
                                        Text(run.result).lineLimit(2).foregroundStyle(Palette.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(FlatButton(.row))
                                IconButton("clock", L10n.text("15 分钟后提醒")) { desk.perform(.snooze(run.id, .now.addingTimeInterval(900))) }
                                IconButton("checkmark", L10n.text("标为已读")) { desk.perform(.read(run.id)) }
                            }
                        }
                    }
                } else {
                    ForEach(desk.jobs) { job in
                        HStack {
                            RecallButton(job.name) { desk.select(job.id) }
                            Spacer()
                            if job.paused { Text(L10n.text("已暂停")) }
                            else if let date = desk.snapshot.next[job.id] { Text(date, style: .date); Text(date, style: .time) }
                            else { Text(job.schedule.localizedLabel) }
                            IconButton("slider.horizontal.3", L10n.text("编辑")) { desk.sheet = .job(job) }
                        }
                        ForEach(desk.running.filter { $0.job == job.id }) { run in
                            HStack {
                                Text(run.status.localizedLabel).foregroundStyle(Palette.focus)
                                Text(run.text).lineLimit(1)
                                Spacer()
                                RecallButton(L10n.text("取消")) { desk.perform(.cancel(run.id)) }
                            }.padding(.leading, 16)
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, metrics.inset).padding(.vertical, metrics.inset)
        }
    }

    private var thread: some View {
        VStack(spacing: 0) {
            if desk.page != .chat || searching || !desk.query.isEmpty {
                RecallSearchField(L10n.text("搜索消息、成果或资料"), text: $desk.query)
                    .padding(.horizontal, metrics.inset).padding(.top, 10)
                    .task(id: desk.query) { await desk.load() }
            }
            if desk.page == .results {
                artifacts
            } else if desk.page == .materials || !desk.query.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if desk.displayed.isEmpty { empty }
                        ForEach(desk.history) { run in
                            if desk.page == .chat || !run.materials.isEmpty {
                                turn(run)
                                RecallButton(L10n.text("定位到对话")) {
                                    searching = false
                                    desk.selectNotification(job: run.job, run: run.id)
                                }
                            }
                        }
                        more
                    }.padding(metrics.inset)
                }
            } else if desk.displayed.isEmpty {
                empty
                Spacer(minLength: 0)
            } else {
                RecallAIConversation(count: desk.history.count, length: tailLength, target: desk.focusRun,
                                     latest: { desk.focusRun = nil }) {
                    more
                    ForEach(desk.displayed) { run in turn(run).id(run.id) }
                }.id(desk.selected)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, metrics.inset)
            }
        }
    }

    private var tailLength: Int {
        guard let id = desk.history.first(where: { $0.status == .running })?.id else { return 0 }
        let activity = desk.activities[id]
        return (desk.progress[id]?.text.utf8.count ?? 0) + (activity?.recent.count ?? 0) + (activity?.output.utf8.count ?? 0)
    }

    private func toggleSearch() {
        if searching || !desk.query.isEmpty { clearSearch() }
        else { searching = true }
    }

    private func clearSearch() {
        searching = false
        guard !desk.query.isEmpty else { return }
        desk.query = ""
        Task { await desk.load() }
    }

    private var artifacts: some View {
        let versions = desk.displayed
        let current = versions.first(where: { $0.id == version }) ?? versions.first
        return VStack(alignment: .leading, spacing: ControlMetrics.popoverInset) {
            if let current {
                HStack {
                    RecallSelect(title: L10n.text("成果版本"), selection: Binding(get: { current.id }, set: { version = $0 }),
                                 options: versions.enumerated().map { index, run in
                        (run.id, "\(index == 0 ? L10n.text("最新") : L10n.text("此前第 %@ 版", "\(index)")) · \(run.date.formatted()) · \(run.text.prefix(18))")
                    })
                    more
                }
                ScrollView {
                    RecallAIArtifact(title: current.text.isEmpty ? desk.job.name : String(current.text.prefix(48)),
                                     detail: current.date.formatted()) {
                        if !current.advisory {
                            IconButton("rectangle.split.2x1", L10n.text("对比历史")) { comparison = current }
                        }
                        IconButton("bubble.left", L10n.text("定位到对话")) {
                            desk.selectNotification(job: current.job, run: current.id)
                        }
                    } content: {
                        MarkdownView(text: current.result, assistant: true)
                        Divider()
                        actions(current)
                    }.id(current.id)
                }
            } else {
                empty
                more
                Spacer()
            }
        }.padding(metrics.inset).frame(maxWidth: .infinity)
    }

    @ViewBuilder private var more: some View {
        if desk.canLoadMore { RecallButton(L10n.text("加载更早记录")) { Task { await desk.load(more: true) } } }
    }

    private var empty: some View {
        let goal = desk.job.goal.isEmpty ? L10n.text("随时交办一件事，或把资料拖到输入框。") : desk.job.goal
        return EmptyState("sparkles", desk.page == .chat ? desk.bot.name : L10n.text("暂无匹配内容"),
                          hint: desk.page == .chat ? goal : nil) {
            if desk.page == .chat {
                HStack {
                    RecallButton(L10n.text("新建持续工作")) { desk.sheet = .job(BotJob(bot: desk.job.bot)) }.buttonStyle(Pill())
                    RecallButton(L10n.text("安排提醒")) {
                        var job = BotJob(bot: desk.job.bot)
                        job.schedule = .once
                        job.reminder = true
                        desk.sheet = .job(job)
                    }.buttonStyle(Pill())
                }
            }
        }.frame(maxWidth: .infinity).padding(.top, metrics.top)
    }

    private func turn(_ run: BotRun) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if desk.page == .chat {
                if !run.text.isEmpty {
                    RecallAIQuestion(text: run.text)
                }
            }
            if desk.page != .results {
                ForEach(run.materials) { source in
                    RecallAIAttachment(title: source.title, symbol: source.symbol, preview: {
                        if run.advisory, let id = source.record { open(id) }
                        else { desk.sheet = .source(source) }
                    })
                    .recallContextMenu {
                        if !run.advisory {
                            RecallButton(L10n.text("再次加入对话")) {
                                desk.input.append(source)
                                desk.page = .chat
                                clearSearch()
                            }
                        }
                        if let id = source.record { RecallButton(L10n.text("打开原记录")) { open(id) } }
                    }
                }
            }
            if desk.page != .materials {
                HStack(spacing: ControlMetrics.inset) {
                    Glyph("sparkles", 15).foregroundStyle(Palette.focus)
                    Text(desk.bot.name).font(ContentFont.heading).foregroundStyle(Palette.ink).lineLimit(1)
                    if run.interruption == nil && run.status != .done && run.status != .running {
                        Text(run.status.localizedLabel).foregroundStyle(Palette.secondary)
                    }
                    if run.continuationContext != nil { Text(L10n.text("接续执行")).foregroundStyle(Palette.muted) }
                    if run.deliveryFailed {
                        RecallButton(L10n.text("重新投递 Telegram")) { desk.perform(.redeliver(run.id)) }
                            .foregroundStyle(Palette.warning)
                    }
                    Spacer(minLength: 0)
                    Text(run.date, format: .dateTime.month().day().hour().minute()).foregroundStyle(Palette.muted)
                    if run.active {
                        RecallButton(L10n.text("停止"), systemImage: "stop.fill") { desk.perform(.cancel(run.id)) }
                            .buttonStyle(Pill(compact: true))
                    }
                    if run.retried != true && (run.status == .failed || run.status == .cancelled) {
                        RecallButton(L10n.text("重试")) { desk.perform(.retry(run.id)) }.buttonStyle(Pill())
                    }
                }.font(ContentFont.caption).padding(.top, ControlMetrics.inset)
                response(run)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func response(_ run: BotRun) -> some View {
        let live = run.active ? desk.progress[run.id] : nil
        let steps = live?.steps ?? run.steps ?? []
        let activity = run.active ? desk.activities[run.id] : nil
        AssistantExecution(run: run, live: activity, desk: desk, open: open, refresh: refresh)
        if let last = steps.last, run.active, run.toolCards.isEmpty, activity == nil {
            let activity = last == .tools ? last.title : (live?.text.isEmpty == false ? L10n.text("正在生成回答") : last.title)
            RecallAIActivity(title: activity, steps: steps.map(\.title))
        }
        if !run.toolCards.isEmpty && !run.active {
            if !run.result.isEmpty && (run.hasToolAnswer == true || run.toolCards.allSatisfy({ $0.action == .clock })) {
                RecallAIResponse(text: run.result) {
                    MarkdownView(text: run.result, textColor: Palette.ink, assistant: true)
                } actions: {
                    actions(run)
                }
            }
            if let reason = run.interruption {
                interrupted(run, reason: reason)
            }
            AssistantFileReview(run: run, desk: desk, refresh: refresh)
            ForEach(run.toolCards.filter { !$0.isObservation && !$0.isFileChange && !$0.isPlan }) { tool in
                AssistantToolCard(desk: desk, run: run, tool: tool, open: open, refresh: refresh)
            }
        } else if let text = live?.text, !text.isEmpty {
            MarkdownView(text: text, textColor: Palette.ink, assistant: true, streaming: true)
        } else if run.status == .done || run.status == .question {
            RecallAIResponse(text: run.result) {
                MarkdownView(text: run.result, textColor: Palette.ink, assistant: true)
            } actions: {
                actions(run)
            }
        } else if !run.result.isEmpty {
            Text(verbatim: run.result).textSelection(.enabled)
        }
    }

    private func interrupted(_ run: BotRun, reason: String) -> some View {
        HStack(alignment: .center, spacing: ControlMetrics.popoverInset) {
            if run.retried == true {
                RecallLabel(L10n.text("已接续执行"), symbol: "arrow.turn.down.right")
                    .foregroundStyle(Palette.muted)
            } else {
                Glyph("pause.circle", 18).foregroundStyle(Palette.gold)
                VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                    Text(L10n.text("执行暂停")).font(ContentFont.heading).foregroundStyle(Palette.ink)
                    Text(verbatim: reason).font(ContentFont.record).foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if run.sharesNames || run.sharesText {
                        Text(L10n.text("继续时沿用上次的目录和读取权限。")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    }
                }
                Spacer(minLength: 0)
                RecallButton(L10n.text("继续执行"), systemImage: "play.fill") {
                    desk.focusRun = nil
                    clearSearch()
                    desk.perform(.retry(run.id))
                }.buttonStyle(PrimaryButton()).fixedSize().disabled(desk.job.paused)
            }
        }
        .font(ContentFont.record)
        .padding(ControlMetrics.popoverInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.section, in: RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
    }

    private func actions(_ run: BotRun) -> some View {
        HStack(spacing: ControlMetrics.labelSpacing) {
            IconButton("square.and.arrow.down", L10n.text("采用成果")) { desk.sheet = .use(run) }
            if run.unread { IconButton("checkmark", L10n.text("标为已读")) { desk.perform(.read(run.id)) } }
            RecallIconMenu(title: L10n.text("更多回答操作")) {
                if !run.advisory { RecallButton(L10n.text("对比历史")) { comparison = run } }
                RecallButton(L10n.text("提取技能")) { desk.sheet = .skill(run) }
                RecallButton(L10n.text("继续跟进")) {
                    var job = BotJob(bot: desk.job.bot, name: String(run.text.prefix(24)))
                    job.goal = run.text
                    job.instruction = ContextManager.fit(run.result, bytes: 8000)
                    desk.sheet = .job(job)
                }
            }
        }
    }
}

private extension BotStep {
    var title: String {
        switch self {
        case .sources: L10n.text("读取与核对资料")
        case .context: L10n.text("整理任务上下文")
        case .generation: L10n.text("请求模型生成回答")
        case .storage: L10n.text("检查系统盘空间")
        case .tools: L10n.text("调用工具")
        }
    }
}

private struct AssistantComparison: View {
    let desk: AssistantDesk
    let current: BotRun
    @State private var earlier = [BotRun]()
    @State private var selected: UUID?
    @State private var cursor: UUID?
    @State private var loading = true
    @State private var more = true
    @State private var issue: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Text(L10n.text("成果对比")).font(ContentFont.title)
                if !earlier.isEmpty {
                    RecallSelect(title: L10n.text("历史成果"), selection: $selected, options: earlier.map { row in
                        (Optional(row.id), row.date.formatted() + "  " + row.text.prefix(18))
                    }).frame(maxWidth: 330)
                }
                Spacer()
                if loading { RecallLoading(L10n.text("正在读取")) }
                else if more { RecallButton(L10n.text("加载更早记录")) { loading = true } }
                RecallButton(L10n.text("关闭")) { dismiss() }.recallShortcut(.cancel)
            }
            if let issue { Text(issue).foregroundStyle(Palette.warning) }
            if let prior = earlier.first(where: { $0.id == selected }) {
                DocumentComparison(current: prior.result, candidate: current.result,
                                   label: L10n.text("本次成果"), currentLabel: L10n.text("历史成果"))
            } else if !loading && issue == nil {
                Text(L10n.text("还没有更早的成果")).foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
        }.padding(20).frame(width: 710, height: 440).background(Palette.modal)
            .task(id: loading) {
                guard loading else { return }
                defer { loading = false }
                do {
                    issue = nil
                    repeat {
                        let rows = try await desk.service.history(job: current.job, query: "", before: cursor ?? current.id)
                        try Task.checkCancellation()
                        cursor = rows.last?.id
                        more = rows.count == 40
                        earlier += rows.filter { !$0.advisory && ($0.toolCards.isEmpty || $0.hasToolAnswer == true) && ($0.status == .done || $0.status == .question) }
                    } while earlier.isEmpty && more
                    if selected == nil { selected = earlier.first?.id }
                } catch { issue = L10n.text("无法读取历史成果。") }
            }
    }
}
