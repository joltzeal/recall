import SwiftUI
import RecallContracts

struct CredentialEditor: View {
    let desk: VaultDesk
    @State var item: Credential

    var body: some View {
        CredentialForm(item: $item, original: desk.editing, projects: desk.orderedProjects.map {
            ($0, desk.projects[$0] ?? L10n.text("项目不可用"))
        }, existing: desk.items.contains { $0.id == item.id }, cancel: {
            desk.editing = nil
            desk.message = nil
        }, save: desk.edit)
    }
}

/// The library and the global editor share the same credential draft, never a workspace Draft.
struct CredentialForm: View {
    @Environment(\.isEnabled) private var enabled
    @Binding var item: Credential
    let original: Credential?
    let projects: [(UUID, String)]
    var existing = false
    var quick = false
    var locked = false
    var failure: String?
    let cancel: () -> Void
    let save: (Credential) -> Void
    @State private var expanded = false
    @State private var pending: CredentialKind?
    @State private var discard = false
    @State private var error: String?
    @FocusState private var focus: Field?

    private enum Field { case key, name }

    private var primaryID: UUID? {
        item.fields.first(where: \.hidden)?.id ?? item.fields.first?.id
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !quick {
                        HStack {
                            Text(existing ? L10n.text("编辑凭据") : L10n.text("新建凭据")).font(ContentFont.section)
                            Spacer()
                            templatePicker
                        }
                    }
                    ForEach($item.fields) { $field in
                        if field.id == primaryID {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(field.name.isEmpty ? L10n.text("密钥") : field.displayName).font(ContentFont.heading)
                                CredentialValue(field: $field)
                                    .focused($focus, equals: .key)
                                    .onSubmit { focus = .name }
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.text("名称")).font(ContentFont.heading)
                        RecallTextField(L10n.text("例如，模型网关"), text: $item.name)
                            .focused($focus, equals: .name).onSubmit(submit)
                    }
                    if item.kind == .login, let user = item.fields.firstIndex(where: \.isUsername) {
                        RecallTextField(L10n.text("用户名，可选"), text: $item.fields[user].value)
                    }
                    if item.kind == .environment, !item.fields.isEmpty {
                        RecallTextField(L10n.text("变量名"), text: $item.fields[0].variable)
                    }
                    HStack {
                        RecallMultiSelect(title: L10n.text("关联项目"), selection: $item.projects, options: projects,
                                          clearTitle: L10n.text("取消全部关联")).frame(maxWidth: 200, alignment: .leading)
                        Spacer(minLength: 0)
                        if quick { templatePicker }
                        RecallButton { expanded.toggle() } label: {
                            HStack(spacing: 4) {
                                DisclosureGlyph(open: expanded)
                                Text(expanded ? L10n.text("收起选填项") : L10n.text("更多选项"))
                            }
                        }.buttonStyle(FlatButton(.compact))
                    }
                    if expanded { options }
                }
                .padding(.horizontal, quick ? 20 : 24).padding(.vertical, quick ? 14 : 24)
            }
            .frame(height: quick ? (expanded ? 345 : (item.kind == .login || item.kind == .environment ? 285 : 232)) : nil)
            if let message = error ?? failure {
                Text(message).foregroundStyle(Palette.warning).padding(.horizontal, 16).padding(.vertical, 5)
            }
            Palette.divider.frame(height: 1)
            HStack {
                if quick && locked {
                    Glyph("lock", 13)
                    Text(L10n.text("保存后凭据库仍锁定")).font(ContentFont.caption)
                }
                Spacer()
                RecallButton(L10n.text("取消")) {
                    if let original, original != item { discard = true }
                    else { cancel() }
                }.recallShortcut(.cancel)
                RecallSubmitButton(title: quick ? L10n.text("保存凭据") : L10n.text("保存"), action: submit)
            }.padding(.horizontal, 20).frame(height: 55).foregroundStyle(Palette.secondary)
        }
        .onChange(of: enabled, initial: true) {
            if enabled && focus == nil { focus = existing ? .name : .key }
        }
        .onChange(of: item) { error = nil }
        .recallConfirmation(L10n.text("更换模板会重置当前字段"), isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            RecallButton(L10n.text("保留当前字段"), role: .cancel) {}
            RecallButton(L10n.text("重置字段"), role: .destructive) { if let pending { template(pending) } }
        }
        .recallConfirmation(L10n.text("放弃未保存的编辑？"), isPresented: $discard) {
            RecallButton(L10n.text("继续编辑"), role: .cancel) {}
            RecallButton(L10n.text("放弃"), role: .destructive, action: cancel)
        }
    }

    private var templatePicker: some View {
        RecallSelect(title: L10n.text("类型"), selection: Binding(get: { item.kind }, set: { next in
            guard next != item.kind else { return }
            if item.fields.contains(where: { !$0.value.isEmpty || !$0.variable.isEmpty }) { pending = next }
            else { template(next) }
        }), options: CredentialKind.allCases.map { ($0, $0.localizedLabel) }).fixedSize()
    }

    @ViewBuilder private var options: some View {
        HStack {
            RecallTextField(L10n.text("环境，可选"), text: $item.environment)
            RecallMenu(L10n.text("常用环境")) {
                ForEach([L10n.text("开发"), L10n.text("测试"), L10n.text("预发布"), L10n.text("生产")], id: \.self) { label in
                    RecallButton(label) { item.environment = label }
                }
                RecallButton(L10n.text("清空")) { item.environment = "" }
            }.fixedSize()
            RecallCheckbox(L10n.text("星标"), isOn: $item.favorite)
        }
        ForEach($item.fields) { $field in
            CredentialFieldEditor(field: $field, environment: item.kind == .environment,
                                  primary: field.id == primaryID,
                                  remove: { item.fields.removeAll { $0.id == field.id } })
        }
        AddAction(title: L10n.text("添加字段")) { item.fields.append(CredentialField("")) }
        RecallTagField(title: L10n.text("标签，用空格分隔"), text: $item.tags)
        HStack {
            RecallCheckbox(L10n.text("设置到期日"), isOn: Binding(get: { item.expires != nil }, set: {
                item.expires = $0 ? Date() : nil
            }))
            if item.expires != nil {
                RecallDatePicker(title: L10n.text("到期日"), selection: Binding(get: { item.expires ?? Date() },
                    set: { item.expires = $0 }), displayedComponents: .date, showsLabel: false)
                    .recallHelp(L10n.text("提前 7 天、1 天及当天提醒"))
            }
        }
        RecallTextField(L10n.text("备注"), text: $item.note, axis: .vertical).lineLimit(2...8)
    }

    private func submit() {
        guard !isComposingText() else { return }
        var value = item
        value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.environment = value.environment.trimmingCharacters(in: .whitespacesAndNewlines)
        if !existing, value.kind == .api, !value.fields.contains(where: {
            $0.hidden && !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) {
            error = L10n.text("请输入 API Key。")
            focus = .key
            return
        }
        guard !value.name.isEmpty else { error = L10n.text("请填写名称。"); focus = .name; return }
        do { try value.validate() }
        catch { self.error = error.localizedDescription; return }
        save(value)
    }

    private func template(_ next: CredentialKind) {
        item.kind = next
        item.fields = next.fields
        focus = .key
    }
}

struct VaultGrouping: View {
    let desk: VaultDesk
    @Binding var projects: Set<UUID>
    @Binding var environment: String

    var body: some View {
        HStack(spacing: 10) {
            RecallMultiSelect(title: L10n.text("关联项目"), selection: $projects,
                              options: desk.orderedProjects.map { ($0, desk.projects[$0] ?? L10n.text("项目不可用")) },
                              clearTitle: L10n.text("取消全部关联")).frame(maxWidth: 280)
            RecallTextField(L10n.text("环境，可选"), text: $environment)
            RecallMenu(L10n.text("常用环境")) {
                ForEach([L10n.text("开发"), L10n.text("测试"), L10n.text("预发布"), L10n.text("生产")] + desk.environments.filter {
                    ![L10n.text("开发"), L10n.text("测试"), L10n.text("预发布"), L10n.text("生产")].contains($0)
                }, id: \.self) { label in
                    RecallButton(label) { environment = label }
                }
                RecallButton(L10n.text("清空")) { environment = "" }
            }.fixedSize()
        }
    }
}

private struct CredentialFieldEditor: View {
    @Binding var field: CredentialField
    let environment: Bool
    let primary: Bool
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if environment {
                    RecallTextField(L10n.text("变量名"), text: $field.variable)
                        .onChange(of: field.variable) { field.name = field.variable }
                } else {
                    RecallTextField(L10n.text("字段名称"), text: $field.name)
                    RecallTextField(L10n.text("ENV 变量名"), text: $field.variable)
                }
                RecallSelect(title: L10n.text("格式"), selection: $field.kind,
                             options: CredentialField.Kind.allCases.map { ($0, $0.localizedLabel) }).fixedSize()
                IconButton("minus.circle", L10n.text("移除字段"), size: 14, action: remove)
            }
            if !primary { CredentialValue(field: $field) }
        }
    }
}

private struct CredentialValue: View {
    @Binding var field: CredentialField
    @State private var showing = false

    var body: some View {
        HStack(spacing: 6) {
            if field.hidden && !showing {
                Glyph("key", 15).foregroundStyle(Palette.muted)
                RecallSecureField(L10n.text("粘贴或输入%@", field.displayName), text: $field.value, embedded: true)
                IconButton("doc.on.clipboard", L10n.text("按原样粘贴，支持多行值"), size: 14) {
                    if let value = NSPasteboard.general.string(forType: .string) { field.value = value }
                }
                if let parsed = try? VaultEnvironment.parse(field.value), parsed.count == 1,
                   let first = parsed.first, !first.value.isEmpty, field.value.hasPrefix(first.variable + "=") {
                    RecallButton(L10n.text("拆分为 ENV")) { field.variable = first.variable; field.value = first.value }
                }
            } else {
                RecallTextField(field.kind == .date ? "YYYY-MM-DD" : L10n.text("输入%@", field.displayName),
                                text: $field.value, axis: .vertical, embedded: true).lineLimit(1...7)
            }
            if field.hidden {
                IconButton(showing ? "eye.slash" : "eye", showing ? L10n.text("隐藏") : L10n.text("显示 10 秒"), size: 15) {
                    showing.toggle()
                }
            }
        }
        .padding(.leading, ControlMetrics.fieldInset).padding(.trailing, 5)
        .frame(minHeight: ControlMetrics.fieldHeight).recallInputGroup()
        .task(id: showing) {
            guard showing else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { showing = false }
        }
    }
}
