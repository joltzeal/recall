import SwiftUI
import RecallContracts
import UniformTypeIdentifiers

extension BotMaterial {
    var symbol: String {
        if record != nil { return "doc.text" }
        switch kind ?? (title as NSString).pathExtension.lowercased() {
        case "web": return "globe"
        case "pdf": return "doc.richtext"
        case "png", "jpg", "jpeg", "heic", "gif", "webp", "tiff": return "photo"
        case "json": return "curlybraces"
        default: return "doc.plaintext"
        }
    }
}

struct BotComposer: View {
    let desk: AssistantDesk
    @Bindable var input: BotInput
    let job: BotJob
    let compact: Bool
    let completion: () -> Void
    @State private var picking = false
    @State private var importing = false
    @State private var preview: BotMaterial?
    @FocusState private var focused: Bool
    @State private var advanced: BotJob?
    @State private var permissions = false
    @State private var choosingModel = false

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            if let draft = Binding($input.proposed) {
                planCard(draft)
            } else {
                RecallAIComposer(text: $input.text, focus: $focused, placeholder: input.mode == .chat ? L10n.text("发消息或拖入资料…") : L10n.text("交办一件事，或拖入资料…"),
                                 compact: compact || desk.isFresh(job.id), canSend: input.valid && !job.paused, sending: input.busy,
                                 submitTitle: compact ? L10n.text("后台处理") : L10n.text("发送"), send: send) {
                    if let folder = input.folder {
                        RecallAIAttachment(title: folder.path, symbol: "folder", preview: chooseFolder) {
                            input.selectFolder(nil)
                        }
                    }
                    if !input.materials.isEmpty {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(input.materials) { item in
                                    RecallAIAttachment(title: item.title, symbol: item.symbol, preview: { preview = item }) {
                                        input.materials.removeAll { $0.id == item.id }
                                    }
                                }
                            }
                        }.frame(height: AssistantTheme.attachmentHeight)
                    }
                } tools: {
                    tools
                }
                .onAppear { if compact || desk.isFresh(job.id) { focused = true } }
            }
            if let error = input.error {
                Text(error).font(ContentFont.caption).foregroundStyle(Palette.warning).lineLimit(2)
            }
        }
            .disabled(input.busy)
            .dropDestination(for: URL.self) { urls, _ in
                guard !input.busy, input.proposed == nil else { return false }
                let files = urls.filter(\.isFileURL)
                for url in urls where !url.isFileURL { input.text += "\n" + url.absoluteString }
                if !files.isEmpty { input.importFiles(files, workspace: desk.workspace) }
                return true
            }
            .recallFileImporter(isPresented: $importing, types: [.plainText, .json, .image, .pdf, .text, .data],
                                multiple: true) { result in
                if case .success(let urls) = result { input.importFiles(urls, workspace: desk.workspace) }
            }
            .recallSheet(item: $advanced) { item in
                AssistantSheet(desk: desk, panel: .job(item), refresh: {}, onJobSaved: {
                    finishPlan()
                })
            }
            .recallPopover(item: $preview) { item in
                ScrollView { Text(item.text).textSelection(.enabled).padding() }.frame(width: 390, height: 275)
            }
    }

    @ViewBuilder private var tools: some View {
        RecallIconMenu(title: L10n.text("资料"), symbol: "plus") {
            RecallButton(L10n.text("添加文件或图片")) { importing = true }
            RecallButton(L10n.text("选择工作台资料")) { picking = true }
            if input.mode != .chat {
                RecallButton(L10n.text("选择本次工作目录")) { chooseFolder() }
            }
            if let link = CapturedLink(input.text), desk.workspace.provider(for: link.address) != nil {
                RecallButton(L10n.text("读取网页")) { input.readLink(link, workspace: desk.workspace) }
            }
            if input.materials.isEmpty, input.folder == nil, input.valid {
                RecallButton(L10n.text("预览计划")) { previewPlan() }
            }
        }
        .recallDropdown(isPresented: $picking) {
            BotPicker(workspace: desk.workspace) { source in
                input.append(BotMaterial(title: source.title, text: source.text, record: source.id))
                picking = false
            }
        }
        RecallSegmentedControl(title: L10n.text("执行方式"), selection: Binding(
            get: { input.mode != .chat },
            set: { agent in
                if !agent { input.mode = .chat }
                else if input.mode == .chat { input.mode = .assist }
            }
        ), options: [(false, L10n.text("对话")), (true, "Agent")]).fixedSize()
        if input.mode != .chat {
            RecallButton(input.mode.localizedLabel) { permissions = true }
                .buttonStyle(Pill(compact: true))
                .recallPopover(isPresented: $permissions) { permissionPanel }
        }
        if let setting = desk.workspace.ai?.modelSetting,
           desk.workspace.ai is any ConversationModelRouting, let load = setting.models {
            let current = input.modelID ?? setting.currentValue
            DropdownButton(title: current, presented: $choosingModel, compact: true)
                .recallHelp(current)
                .frame(maxWidth: ControlMetrics.popoverWidth / 2)
                .recallDropdown(isPresented: $choosingModel) {
                    VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                        RecallButton(L10n.text("恢复默认")) {
                            input.modelID = nil
                            choosingModel = false
                        }
                        ModelList(load: load, current: current) { id in
                            input.modelID = id
                            choosingModel = false
                        }
                    }
                }
        }
        if job.paused {
            Text(L10n.text("任务已暂停")).foregroundStyle(Palette.muted)
        }
    }

    private func previewPlan() {
        input.error = nil
        if let plan = BotJob.suggested(input.text, bot: job.bot) {
            input.proposed = plan
        } else {
            var draft = BotJob(bot: job.bot, name: String(input.text.prefix(26)))
            draft.goal = input.text
            advanced = draft
        }
    }

    private var permissionPanel: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            Text(L10n.text("本次交办权限")).bold()
            let modes = BotMode.allCases.filter { $0 != .chat && ($0 != .create || input.folder != nil) }
            RecallSelect(title: L10n.text("执行方式"), selection: $input.mode, options: modes.map { ($0, $0.localizedLabel) })
            Group {
                switch input.mode {
                case .chat: Text(L10n.text("仅发送消息和已添加的资料。"))
                case .investigate: Text(L10n.text("允许只读系统命令、目录统计和检索。"))
                case .assist: Text(L10n.text("助手可自主调查，修改和删除前由你确认。"))
                case .create: Text(L10n.text("可在所选目录直接新建文本和文件夹。修改、移动和删除仍需确认。"))
                }
            }.font(ContentFont.caption).foregroundStyle(Palette.secondary).fixedSize(horizontal: false, vertical: true)
            if input.mode != .chat {
                if let folder = input.folder {
                    Text(verbatim: folder.path).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    RecallCheckbox(L10n.text("允许向模型发送文件名"), isOn: $input.shareNames)
                    RecallCheckbox(L10n.text("允许向模型发送文本片段"), isOn: $input.shareText)
                    Text(L10n.text("默认仅发送编号、类型、占用和修改时间。")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                } else {
                    RecallButton(L10n.text("选择目录以授权文件操作")) { chooseFolder() }
                }
            }
            HStack {
                Spacer()
                RecallButton(L10n.text("完成")) { permissions = false }.buttonStyle(PrimaryButton())
            }
        }.padding(ControlMetrics.panelInset).frame(width: 318)
    }

    private func chooseFolder() {
        permissions = false
        if let folder = RecallFilePanel.open(.directory, title: L10n.text("选择本次工作目录"), prompt: L10n.text("选取"),
                                             message: L10n.text("默认只分析文件信息，可单独授权文件名、正文或新建权限。")).first {
            input.selectFolder(folder.resolvingSymlinksInPath())
            permissions = true
        }
    }

    private func planCard(_ draft: Binding<BotJob>) -> some View {
        let job = draft.wrappedValue
        let frequency = job.schedule == .interval ? L10n.text("每 %@ 分钟", "\(job.minutes)") : job.schedule.localizedLabel
        let next = job.next(after: .now)?.formatted(date: .abbreviated, time: .shortened) ?? L10n.text("请调整执行时间")
        return RecallAIArtifact(title: job.reminder ? L10n.text("确认提醒") : L10n.text("确认后台任务"), detail: frequency + " · " + next) {
            RecallButton(L10n.text("高级设置")) {
                var edited = job
                edited.name = String(job.goal.prefix(26))
                advanced = edited
            }
        } content: {
            RecallTextField(L10n.text("任务目标"), text: draft.goal, axis: .vertical).lineLimit(1...3)
            if job.requiresConsent {
                RecallCheckbox(L10n.text("允许按计划向模型发送任务上下文和助手记忆"), isOn: draft.authorized)
            } else {
                Text(desk.snapshot.book.settings.desktop ? L10n.text("到时通过 macOS 通知") : L10n.text("到时在助手消息中提醒，可在高级设置开启桌面通知"))
                    .font(ContentFont.caption).foregroundStyle(Palette.muted)
            }
            HStack {
                RecallButton(L10n.text("取消")) {
                    input.proposed = nil
                    input.error = nil
                    focused = true
                }
                Spacer()
                RecallSubmitButton(title: L10n.text("确认创建")) { confirm(job) }
                    .disabled((job.requiresConsent && !job.authorized) || job.next(after: .now) == nil)
            }
        }
    }

    private func confirm(_ draft: BotJob) {
        guard !input.busy else { return }
        var job = draft
        job.name = String(job.goal.prefix(26))
        let book = desk.snapshot.book
        input.busy = true
        Task {
            defer { input.busy = false }
            do {
                try await desk.saveJob(job, in: book)
                finishPlan()
            } catch { input.error = error.localizedDescription }
        }
    }

    private func finishPlan() {
        input.proposed = nil
        input.text = ""
        input.error = nil
        completion()
    }

    private func send() {
        guard !job.paused, !input.busy else { return }
        input.send(to: desk, job: job.id, completion: completion)
    }
}

struct BotPicker: View {
    let workspace: Workspace
    let choose: (CollaborationSource) -> Void
    @State private var query = ""
    @State private var rows = [CollaborationSource]()
    @State private var issue: String?
    @State private var loading = true
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RecallSearchField(L10n.text("搜索笔记、待办、项目或收藏"), text: $query, size: .compact, focus: $focused)
                .onAppear { focused = true }
            if loading {
                RecallLoading(L10n.text("正在查找资料"), showsLabel: true)
            } else if let issue {
                PopoverEmpty(symbol: "exclamationmark.triangle", message: issue)
            } else if rows.isEmpty {
                PopoverEmpty(symbol: "Search", message: L10n.text("没有匹配的资料"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { row in
                            PopoverChoice(title: row.title, selected: false, detail: row.text) { choose(row) }
                        }
                    }
                }.frame(height: 264)
            }
        }
        .padding(ControlMetrics.popoverInset).frame(width: ControlMetrics.listPopoverWidth)
        .task(id: query) {
            loading = true
            issue = nil
            do {
                let found = try await workspace.collaborationSources(matching: query)
                try Task.checkCancellation()
                rows = found
            } catch {
                guard !Task.isCancelled else { return }
                issue = L10n.text("无法读取资料")
            }
            loading = false
        }
    }
}

public struct QuickAssistant: View {
    @Bindable var desk: AssistantDesk
    let dismiss: () -> Void

    public init(desk: AssistantDesk, dismiss: @escaping () -> Void) {
        self.desk = desk
        self.dismiss = dismiss
    }

    public var body: some View {
        let job = desk.quickTarget
        VStack(spacing: 9) {
            HStack {
                Glyph("sparkles", 18).foregroundStyle(Palette.focus)
                Text(verbatim: job.name).font(ContentFont.title).lineLimit(1)
                Spacer()
                RecallIconMenu(title: L10n.text("追加到已有对话"), symbol: "text.bubble") {
                    RecallButton(L10n.text("新对话")) { desk.quickJob = nil }
                    Divider()
                    ForEach(desk.jobs.reversed()) { target in
                        RecallButton(target.name) { desk.quickJob = target.id }.disabled(target.paused)
                    }
                }
                RecallButton(L10n.text("关闭")) { desk.quickJob = nil; dismiss() }.recallShortcut(.cancel)
            }.padding(.horizontal, 8)
            BotComposer(desk: desk, input: desk.inputFor(job.id, quick: true), job: job, compact: true) {
                desk.quickJob = nil
                dismiss()
            }.id(job.id)
        }.padding(9).frame(width: 620).background(Palette.modal, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Palette.outline)).recallAppearance()
    }
}
