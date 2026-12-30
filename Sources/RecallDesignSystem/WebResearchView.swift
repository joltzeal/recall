import SwiftUI
import RecallContracts

struct WebResearchView: View {
    let model: Workbench
    let row: WorkspaceRecord
    @State private var name: String
    @State private var goal: String
    @State private var project: WorkspaceRecord?
    @State private var includeCode = true
    @State private var facts = true
    @State private var busy = false
    @State private var error: String?
    @State private var proposed: Draft?
    @State private var snapshot: WorkspaceRecord

    init(model: Workbench, row: WorkspaceRecord) {
        self.model = model
        self.row = row
        _snapshot = State(initialValue: row)
        _name = State(initialValue: row.values["webPendingName"] ?? row.webTitle + L10n.text(" 调研"))
        let suggestedGoal = row.researchReason ?? row.values["webUses"] ?? row.values["insight"] ?? row.value("sourceDescription")
        _goal = State(initialValue: row.values["webPendingGoal"] ?? suggestedGoal)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text(proposed == nil ? L10n.text("从 GitHub 创建项目") : L10n.text("确认调研文档")).font(ContentFont.heading)
                Spacer()
                IconButton("X", L10n.text("关闭")) { model.collectionPanel = nil }.recallShortcut(.cancel)
            }
            Text(verbatim: row.value("url")).lineLimit(1).truncationMode(.middle).foregroundStyle(Palette.muted)
            if let proposed {
                ScrollView {
                    Text(verbatim: proposed.values["document"] ?? "").textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack {
                    RecallButton(L10n.text("返回")) { self.proposed = nil }.buttonStyle(Pill())
                    Spacer()
                    RecallButton(L10n.text("保存到项目文档")) { commit(proposed) }.buttonStyle(PrimaryButton())
                }
            } else {
                if let project {
                    Text(L10n.text("已关联「%@」", "\(project.title)")).foregroundStyle(Palette.nav)
                } else if snapshot.values["webResearch"] == "creating" {
                    Text(L10n.text("上次创建「%@」时中断，继续后将恢复项目和资料关联。", "\(name)"))
                } else {
                    RecallTextField(L10n.text("项目名称"), text: $name)
                    RecallTextArea(title: L10n.text("项目目标"), text: $goal).frame(height: 88)
                    Text(L10n.text("新项目将标记为准备中，保留这条收藏作为项目资料。")).foregroundStyle(Palette.muted)
                }
                if model.workspace.collectionAI.webEnabled && row.canAnalyze {
                    Text(L10n.text("调研会向生成模型发送仓库名、简介及所选资料，合计最多 8 KB。"))
                    RecallCheckbox(L10n.text("技术栈、许可证、维护时间与仓库统计"), isOn: $facts)
                    RecallCheckbox(L10n.text("公开代码片段"), isOn: $includeCode)
                } else {
                    Text(L10n.text("读取仓库资料并开启收藏 AI 后，可从详情发起调研。")).foregroundStyle(Palette.muted)
                }
                Spacer()
                HStack {
                    if busy { RecallLoading(L10n.text("正在处理"), showsLabel: true) }
                    Spacer()
                    RecallButton(project == nil ? (snapshot.researchProject == nil ? L10n.text("创建项目") : L10n.text("继续建项")) : L10n.text("打开项目")) { create(research: false) }.buttonStyle(Pill())
                    if model.workspace.collectionAI.webEnabled && row.canAnalyze {
                        RecallButton(project == nil ? L10n.text("创建并调研") : L10n.text("发送并调研")) { create(research: true) }.buttonStyle(PrimaryButton())
                    }
                }
            }
            if let error { Text(error).foregroundStyle(Palette.warning).textSelection(.enabled) }
        }
        .padding(22).frame(width: 566, height: 420).disabled(busy).interactiveDismissDisabled(busy)
        .task {
            if let id = row.researchProject, row.values["webResearch"] == "created" {
                do { project = try await model.workspace.webProject(id) }
                catch { self.error = L10n.text("原项目不可用，请检查废纸篓。") }
            }
        }
    }

    private func finish(_ item: WorkspaceRecord) {
        model.collectionPanel = nil
        model.refresh()
        model.open(item)
    }

    private func create(research: Bool) {
        busy = true
        error = nil
        Task {
            defer { busy = false; model.refresh() }
            do {
                if project == nil {
                    project = try await model.workspace.createWebProject(snapshot, name: name, goal: goal)
                }
                guard let project else { return }
                if research {
                    proposed = try await model.workspace.researchWeb(snapshot, project: project, includeCode: includeCode, includeFacts: facts)
                } else { finish(project) }
            } catch {
                self.error = (error as? WorkspaceError)?.errorDescription ?? L10n.text("操作失败，可保留项目并重试。")
                if let latest = try? await model.workspace.collectionReader?.records(keys: [row.id.key]).first,
                   latest.values["url"] == row.values["url"] { snapshot = latest }
            }
        }
    }

    private func commit(_ draft: Draft) {
        busy = true
        Task {
            defer { busy = false }
            do { finish(try await model.workspace.save(draft)) }
            catch { self.error = (error as? WorkspaceError)?.errorDescription ?? L10n.text("写入失败，调研稿已保留。") }
        }
    }
}

public enum WebDestination: Equatable, Sendable {
    case suggestions
    case failures
    case research(UUID)
}

@MainActor package protocol WebNoticePresenting: AnyObject {
    var current: WebNotice? { get }
    func setVisible(_ visible: Bool)
}

extension EnvironmentValues {
    @Entry package var webNotices: (any WebNoticePresenting)?
}

public struct WebNotice: View, Identifiable {
    public let id: UUID
    private let message: String
    private let context: String?
    private let detail: String?
    private let open: (() -> Void)?
    private let openTitle: String
    private let dismiss: () -> Void
    private let undo: (() -> Void)?
    private let ignore: (() -> Void)?
    private let ignoreTitle: String
    private let expire: () -> Void
    let duration: RecallToastDuration

    public init(id: UUID = UUID(), message: String, context: String? = nil, detail: String? = nil,
                open: (() -> Void)? = nil, openTitle: String? = nil, dismiss: @escaping () -> Void,
                undo: (() -> Void)? = nil, ignore: (() -> Void)? = nil, ignoreTitle: String? = nil,
                transient: Bool = false, expire: (() -> Void)? = nil) {
        self.id = id
        self.message = message
        self.context = context
        self.detail = detail
        self.open = open
        self.openTitle = openTitle ?? L10n.text("查看建议")
        self.dismiss = dismiss
        self.undo = undo
        self.ignore = ignore
        self.ignoreTitle = ignoreTitle ?? L10n.text("忽略")
        self.expire = expire ?? dismiss
        if open != nil && !transient { duration = .persistent }
        else { duration = open == nil && undo == nil ? .brief : .actionable }
    }

    public var body: some View {
        RecallActionToast(symbol: undo != nil ? "CircleCheck" : context != nil ? "Folder" : "bookmark",
                           context: context, detail: detail, message: message, duration: duration, dismiss: dismiss, expire: expire) {
            if open != nil || undo != nil {
                HStack {
                    if let open { RecallButton(openTitle, action: open).buttonStyle(PrimaryButton()) }
                    if let undo { RecallButton(L10n.text("撤销关联"), action: undo).buttonStyle(Pill()) }
                    if let ignore { RecallButton(ignoreTitle, action: ignore).buttonStyle(Pill()) }
                    if open != nil { RecallButton(L10n.text("稍后"), action: dismiss).buttonStyle(FlatButton()) }
                }
            }
        }
    }
}
