import SwiftUI
import AppKit
import RecallContracts

struct CollectionEditor: View {
    @Binding var draft: Draft
    @Binding var selection: CollectionInput?
    let workspace: Workspace
    let projects: [WorkspaceRecord]
    let failure: String?
    let submit: () -> Void
    @State private var targeted = false
    @State private var issue: String?
    @State private var loading = false
    @FocusState private var focus: String?

    private var editing: Bool { draft.expectedRevision != nil }
    private var textItem: Bool { draft.values["collectionKind"] == CollectionKind.text.rawValue }
    private var textKey: String { textItem ? "body" : "url" }

    private func value(_ key: String) -> Binding<String> {
        Binding(get: { draft.values[key] ?? "" }, set: { draft.values[key] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: ControlMetrics.fieldInset) {
                Glyph("number", 14).foregroundStyle(Palette.muted)
                RecallTagField(title: L10n.text("添加标签（可选）"), text: value("tags")).focused($focus, equals: "tags")
                if !projects.isEmpty || draft.values["projectID"] != nil {
                    RecallSelect(title: L10n.text("项目"), selection: value("projectID"),
                                 options: [("", L10n.text("未归类"))] + projects.map { ($0.id.key.uuidString, $0.title) },
                                 placeholder: L10n.text("项目不可用")).frame(maxWidth: ControlMetrics.choiceWidth)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if loading { RecallLoading(L10n.text("正在读取文件")) }
                RecallSubmitButton(title: editing ? L10n.text("保存") : L10n.text("收藏"), action: submit).fixedSize()
            }.padding(.horizontal, ControlMetrics.fieldGroupInset).padding(.vertical, ControlMetrics.fieldInset)
            fields.padding(.horizontal, ControlMetrics.fieldGroupInset)
                .scrollableFields(failure: issue ?? failure)
        }
        .disabled(loading)
        .onAppear { focus = editing ? "title" : textKey }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.contentTop) {
            if !editing, draft.values["captureBrowserURL"] == draft.values["url"], let title = draft.values["browserTitle"] {
                Text(verbatim: title).font(ContentFont.heading).lineLimit(2).recallHelp(title)
                if let excerpt = draft.values["excerpt"] {
                    HStack {
                        Text(verbatim: excerpt).foregroundStyle(Palette.secondary).lineLimit(2)
                        IconButton("X", L10n.text("移除摘录")) { draft.values["excerpt"] = nil }
                    }
                }
            }
            if editing {
                field("title", hint: draft.values["assetName"] ?? L10n.text("收藏标题"))
                if textItem || draft.values["url"] != nil {
                    field(textKey, hint: textItem ? L10n.text("文字") : L10n.text("链接"))
                    if draft.addressChanged && canAnalyze { analysisToggle }
                }
            } else {
                dropArea
                if draft.values["title"] != nil {
                    field("title", hint: L10n.text("收藏标题"))
                }
            }
            if editing || selection != nil || draft.values["thought"] != nil {
                field("thought", hint: L10n.text("添加备注…"))
            }
        }
    }

    private func field(_ key: String, hint: String) -> some View {
        RecallTextField(hint, text: value(key), axis: .vertical).lineLimit(1...4).focused($focus, equals: key)
    }

    private var canAnalyze: Bool {
        guard selection == nil, let link = CapturedLink(draft.values["url"] ?? "") else { return false }
        return workspace.provider(for: link.address) != nil && workspace.collectionAI.webEnabled && workspace.ai != nil
    }

    private var analysisToggle: some View {
        RecallCheckbox(L10n.text("AI 分析"), isOn: $draft.analyzeWebPage)
            .recallHelp(L10n.text("分析公开资料，生成摘要和标签。开启智能文件夹时，决策模型会对照已有摘要判断共同主题。"))
    }

    private var dropArea: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let selection {
                HStack {
                    Glyph("paperclip", 18).foregroundStyle(Palette.focus)
                    switch selection {
                    case .file(let url): Text(url.lastPathComponent)
                    case .data(_, let name): Text(name)
                    case .text(let text): Text(text)
                    }
                    Spacer()
                    IconButton("X", L10n.text("移除附件")) { self.selection = nil }
                }.lineLimit(1).frame(minHeight: 60)
            } else {
                RecallTextField(L10n.text("粘贴链接或写下要收藏的文字…"), text: value("url"), axis: .vertical, embedded: true)
                    .font(ContentFont.title).lineLimit(1...5)
                    .focused($focus, equals: "url").frame(minHeight: 60, alignment: .top)
            }
            HStack {
                RecallButton(L10n.text("选择文件")) {
                    if let input = CollectionIntake.files(multiple: false).first { use(input) }
                }
                RecallButton(L10n.text("粘贴")) {
                    let items = CollectionIntake.clipboard()
                    guard items.count == 1, let item = items.first else {
                        issue = items.isEmpty ? L10n.text("剪贴板中没有可收藏的内容。") : L10n.text("请在收藏页批量粘贴。")
                        return
                    }
                    use(item)
                }
                Spacer()
                if canAnalyze {
                    analysisToggle
                } else {
                    Text(L10n.text("也可以拖到这里")).foregroundStyle(Palette.muted)
                }
            }.buttonStyle(FlatButton(.compact)).foregroundStyle(Palette.secondary)
        }
        .padding(ControlMetrics.popoverInset).recallInputGroup(highlighted: targeted)
        .collectionDrop($targeted) { providers in
            guard providers.count == 1, let provider = providers.first else {
                issue = L10n.text("请在收藏页批量拖入。")
                return false
            }
            loading = true
            let receive = CollectionIntake.receive(provider)
            Task {
                defer { loading = false }
                do { use(try await receive()) }
                catch { issue = L10n.text("无法读取拖入的内容。") }
            }
            return true
        }
    }

    private func use(_ input: CollectionInput) {
        issue = nil
        if case .text(let text) = input {
            let key = selection == nil ? "url" : "thought"
            let previous = draft.values[key] ?? ""
            draft.values[key] = previous.isEmpty ? text : previous + "\n" + text
        } else {
            if let text = draft.values["url"], !text.isEmpty {
                draft.values["thought"] = [text, draft.values["thought"]].compactMap { $0 }.joined(separator: "\n")
                draft.values["url"] = nil
            }
            selection = input
            focus = "thought"
        }
    }
}
