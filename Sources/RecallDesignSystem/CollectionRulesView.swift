import SwiftUI
import RecallContracts

struct CollectionRulesView: View {
    typealias Entry = CollectionRuleRegistry.Entry
    let model: Workbench
    let sample: WorkspaceRecord?
    let close: () -> Void

    @State private var entries = [Entry]()
    @State private var selected: Entry?
    @State private var enabled = true
    @State private var source = ""
    @State private var intent = ""
    @State private var failure: String?
    @State private var notice: RecallToast?
    @State private var removing = false
    @State private var sending: (values: Values, request: WritingRequest)?
    @State private var generation: Task<Void, Never>?
    @State private var applying = false
    @State private var previousSource: String?
    @State private var advanced = false
    @State private var form = CollectionRule.template(for: nil)

    private var registry: CollectionRuleRegistry { model.workspace.collectionRules }
    private var allowAI: Bool { model.workspace.collectionAI.enabled && model.workspace.ai != nil }
    private var rule: CollectionRule? { try? CollectionRule.parse(source) }
    private var result: Values? { sample.flatMap { rule?.preview($0.values) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.text("收藏规则")).font(ContentFont.panelTitle)
                Spacer()
                if sending == nil {
                    saveActions.disabled(applying || generation != nil)
                }
                if generation != nil || applying { RecallLoading(applying ? L10n.text("正在应用规则") : L10n.text("正在生成规则")) }
                IconButton("X", L10n.text("关闭")) { generation?.cancel(); close() }
                    .recallShortcut(.cancel).disabled(applying)
            }
            if let sending {
                confirmation(sending.values, request: sending.request)
            } else {
                editor.disabled(applying || generation != nil)
            }
            if let failure {
                Text(verbatim: failure).font(ContentFont.caption)
                    .foregroundStyle(Palette.warning)
                    .lineLimit(2).recallHelp(failure)
            }
        }
        .padding(18).frame(width: 700, height: 460, alignment: .topLeading)
        .background(Palette.modal)
        .recallToast($notice)
        .interactiveDismissDisabled(applying)
        .onAppear {
            do {
                entries = try registry.entries()
                let id = sample?.values["providerID"]
                let current = entries.first { $0.id.uuidString == id }
                load(current ?? (sample == nil ? entries.first : nil))
            } catch { report(error) }
        }
        .onDisappear { generation?.cancel() }
        .recallConfirmation(L10n.text("删除规则和它的历史版本？"), isPresented: $removing) {
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("删除"), role: .destructive) {
                guard let selected else { return }
                do {
                    try registry.remove(selected)
                    entries = try registry.entries()
                    load(entries.first)
                } catch { report(error) }
            }
        }
    }

    @ViewBuilder private var saveActions: some View {
        if let previousSource {
            RecallButton(L10n.text("撤销替换")) {
                if let restored = try? CollectionRule.parse(previousSource) { form = restored }
                else { advanced = true }
                source = previousSource
                self.previousSource = nil
            }.buttonStyle(FlatButton())
        }
        RecallButton(L10n.text("保存规则")) { save(apply: false) }
            .buttonStyle(Pill()).keyboardShortcut("s")
                .recallHelp(L10n.text("新保存的规则优先，收藏写入时匹配第一条启用的规则。"))
        if sample != nil {
            RecallButton(L10n.text("保存并应用到这条")) { save(apply: true) }
                .buttonStyle(PrimaryButton()).disabled(result == nil || !enabled)
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                RecallMenu {
                    RecallButton(L10n.text("新建规则")) { load(nil) }
                    Divider()
                    ForEach(entries) { entry in
                        RecallButton("\(entry.rule.name) · v\(entry.version)\(entry.enabled ? "" : L10n.text(" · 已停用"))") {
                            load(entry)
                        }
                    }
                } label: {
                    MenuTitle(title: selected?.rule.name ?? L10n.text("新建规则"))
                }.frame(width: 175)
                if let selected {
                    RecallMenu(L10n.text("v%@ · 回退", "\(selected.version)")) {
                        ForEach(selected.history.indices, id: \.self) { index in
                            let old = selected.history[index]
                            RecallButton(L10n.text("载入 v%@ · %@", "\(selected.version - index - 1)", "\(old.name)")) { replace(with: old) }
                        }
                    }.frame(width: 108).disabled(selected.history.isEmpty)
                    IconButton("trash", L10n.text("删除规则")) { removing = true }
                }
                Spacer()
                RecallButton(advanced ? L10n.text("表单") : L10n.text("高级")) {
                    if advanced {
                        do { form = try CollectionRule.parse(source) }
                        catch { report(error); return }
                    }
                    advanced.toggle()
                }.buttonStyle(FlatButton())
                RecallButton(L10n.text("载入模板")) { replace(with: .template(for: sample)) }.buttonStyle(FlatButton())
                RecallToggle(L10n.text("启用"), isOn: $enabled)
            }
            HStack {
                if allowAI {
                    RecallTextField(L10n.text("描述规则，例如按作者和栏目筛选文章"), text: $intent)
                    RecallButton(L10n.text("预览 AI 请求")) { prepare() }.buttonStyle(Pill())
                } else {
                    Text(L10n.text("在「收藏与智能处理」中开启收藏 AI 后，可以用一句话生成规则。"))
                        .font(ContentFont.caption).foregroundStyle(Palette.muted)
                }
            }
            HStack(alignment: .top, spacing: 16) {
                if advanced {
                    RecallTextArea(title: L10n.text("规则源码"), text: $source, code: true)
                } else {
                    RuleForm(rule: $form)
                        .onChange(of: form) { _, updated in
                            do { source = try updated.json() }
                            catch { report(error) }
                        }
                }
                ScrollView {
                    preview.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(width: 245)
            }
            .onChange(of: source) { _, _ in failure = nil; notice = nil }
        }
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(sample == nil ? L10n.text("本地校验") : L10n.text("本地试跑")).font(ContentFont.heading)
            if let sample { Text(verbatim: sample.title).lineLimit(2).foregroundStyle(Palette.muted) }
            if let rule {
                if let result {
                    Text(verbatim: result["providerTitle"] ?? sample?.title ?? rule.name)
                        .font(ContentFont.body.weight(.medium)).lineLimit(3)
                    if let subtitle = result["providerSubtitle"] { Text(verbatim: subtitle).lineLimit(4) }
                    ForEach(["providerName", "providerCategory", "providerTags", "providerAttributes"], id: \.self) { key in
                        if let value = result[key] {
                            Text(verbatim: value).foregroundStyle(Palette.tones[0])
                        }
                    }
                } else {
                    Text(sample == nil ? L10n.text("格式通过。可从收藏卡片打开规则试跑。") : L10n.text("当前规则未匹配这条收藏。"))
                        .foregroundStyle(Palette.secondary)
                }
            } else {
                Text(validationMessage).foregroundStyle(Palette.warning)
            }
            Divider()
            if advanced {
                Text(L10n.text("可用字段")).font(ContentFont.heading)
                Text(CollectionRule.selectors.joined(separator: " · ")).foregroundStyle(Palette.secondary)
                Text(L10n.text("fields 将属性名映射到字段，tagSources 提取标签。网页资料在授权读取后可用。"))
                    .foregroundStyle(Palette.muted)
            } else if let rule {
                if let fields = rule.fields, !fields.isEmpty {
                    Text(L10n.text("可筛选属性")).font(ContentFont.heading)
                    Text(fields.keys.sorted().joined(separator: " · ")).foregroundStyle(Palette.secondary)
                }
                Text(L10n.text("填写的条件需同时满足。点「高级」可修改卡片内容和属性映射。")).foregroundStyle(Palette.muted)
            }
        }.font(ContentFont.caption).textSelection(.enabled)
    }

    private func confirmation(_ values: Values, request: WritingRequest) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Spacer()
                RecallButton(L10n.text("返回编辑")) { sending = nil }.buttonStyle(Pill())
                RecallButton(L10n.text("确认发送并生成草稿")) { generate(values) }.buttonStyle(PrimaryButton())
            }
            Text(L10n.text("将发送给模型的内容"))
            ScrollView {
                Text(verbatim: request.text).textSelection(.enabled).lineSpacing(4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.padding(12).background(Palette.input, in: RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
        }
    }

    private var validationMessage: String {
        do { _ = try CollectionRule.parse(source); return "" }
        catch { return (error as? WorkspaceError)?.errorDescription ?? L10n.text("请检查规则内容。") }
    }

    private func load(_ entry: Entry?) {
        selected = entry
        enabled = entry?.enabled ?? true
        replace(with: entry?.rule ?? .template(for: sample))
        previousSource = nil
        intent = ""
        failure = nil
        notice = nil
    }

    private func replace(with rule: CollectionRule) {
        do {
            let json = try rule.json()
            previousSource = source
            form = rule
            source = json
        } catch { report(error) }
    }

    private func save(apply: Bool) {
        do {
            let draft = try CollectionRule.parse(source)
            let saved = try registry.save(draft, replacing: selected, enabled: enabled)
            selected = saved
            entries = try registry.entries()
            previousSource = nil
            failure = nil
            guard apply, let sample else {
                notice = RecallToast(L10n.text("已保存 v%@ · %@", "\(saved.version)", "\(enabled ? L10n.text("启用") : L10n.text("停用"))"))
                return
            }
            notice = nil
            applying = true
            Task {
                defer { applying = false }
                do {
                    let record = try await model.workspace.save(Draft(editing: sample))
                    if model.current?.id == record.id { model.current = record }
                    model.refresh()
                    model.notice = L10n.text("已应用收藏规则")
                    close()
                } catch {
                    failure = L10n.text("规则已保存，样本未更新。请重新打开最新收藏后再试。")
                }
            }
        } catch { report(error) }
    }

    private func prepare() {
        generation = Task {
            defer { generation = nil }
            do {
                let values = try CollectionRule.generationInput(sample: sample, intent: intent)
                let request = try await CollectionRule.generate.prepare(values: values, includeReference: false)
                try Task.checkCancellation()
                failure = nil
                notice = nil
                sending = (values, request)
            } catch { report(error) }
        }
    }

    private func generate(_ values: Values) {
        guard let ai = model.workspace.ai else { return }
        sending = nil
        generation = Task {
            defer { generation = nil }
            do {
                let response = try await model.workspace.collectionAI.generate(action: CollectionRule.generate,
                                                                               values: values, using: ai)
                try Task.checkCancellation()
                let candidate = try CollectionRule.parse(response)
                if let sample, candidate.preview(sample.values) == nil {
                    throw WorkspaceError.invalid(L10n.text("生成的规则与样本不匹配，请调整需求后重试。"))
                }
                replace(with: candidate)
            } catch { report(error) }
        }
    }

    private func report(_ error: Error) {
        notice = nil
        failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("操作失败，请重试。")
    }
}

private struct RuleForm: View {
    @Binding var rule: CollectionRule

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            field(L10n.text("名称"), hint: L10n.text("规则名称"), text: $rule.name)
            RecallSelect(title: L10n.text("类型"), selection: $rule.kind,
                         options: [(nil, L10n.text("不限"))] + CollectionKind.allCases.map { (Optional($0.rawValue), $0.label) },
                         showsLabel: true)
            field(L10n.text("格式"), hint: L10n.text("扩展名，用空格分隔"), text: words($rule.extensions))
            field(L10n.text("域名"), hint: "example.org", text: optional($rule.domain))
            if rule.domain != nil || rule.path != nil {
                field(L10n.text("路径"), hint: "/articles/*", text: optional($rule.path))
            }
            Divider().padding(.vertical, 3)
            field(L10n.text("分类"), hint: L10n.text("可选"), text: optional($rule.category))
            field(L10n.text("标签"), hint: L10n.text("用空格分隔"), text: words($rule.tags))
            Spacer(minLength: 0)
        }
    }

    private func field(_ label: String, hint: String, text: Binding<String>) -> some View {
        HStack {
            Text(label).foregroundStyle(Palette.secondary)
            RecallTextField(hint, text: text).accessibilityLabel(label)
        }
    }

    private func optional(_ value: Binding<String?>) -> Binding<String> {
        Binding(get: { value.wrappedValue ?? "" }, set: { value.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private func words(_ value: Binding<[String]?>) -> Binding<String> {
        Binding(get: { value.wrappedValue?.joined(separator: " ") ?? "" }, set: { input in
            value.wrappedValue = input.isEmpty ? nil : input.components(separatedBy: " ")
        })
    }
}
