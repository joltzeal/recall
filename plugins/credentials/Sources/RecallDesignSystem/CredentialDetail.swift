import SwiftUI
import RecallContracts

struct CredentialDetail: View {
    let desk: VaultDesk
    let item: Credential
    @State private var revealed: UUID?
    @State private var deleting = false
    @State private var replacing: UUID?
    @State private var replacement = ""
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 10) {
                        CredentialIcon(kind: item.kind, size: 48)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name).font(ContentFont.display).lineLimit(2).recallHelp(item.name)
                            Text(item.kind.localizedLabel).font(ContentFont.caption).foregroundStyle(Palette.muted)
                        }
                        Spacer(minLength: 0)
                        IconButton(item.favorite ? "star.fill" : "Star", item.favorite ? L10n.text("取消星标") : L10n.text("星标"),
                                   tint: item.favorite ? Palette.gold : Palette.nav) {
                            var updated = item
                            updated.favorite.toggle()
                            desk.save([updated]) {}
                        }
                        IconButton("Pencil", L10n.text("编辑凭据")) { desk.editing = item }.keyboardShortcut("e")
                        IconButton("trash", L10n.text("删除凭据")) { deleting = true }
                    }
                    if let primary = item.primary { row(primary, primary: true) }
                    if let expiry = item.expires {
                        Text(L10n.text("到期日  ") + LocalDay.key(expiry))
                            .foregroundStyle(item.due(within: 7) ? Palette.gold : Palette.secondary)
                    }
                    ForEach(item.fields.filter { $0.id != item.primary?.id && (!$0.value.isEmpty || !$0.variable.isEmpty) }) { field in
                        row(field, primary: false)
                        Palette.divider.frame(height: 1)
                    }
                    if !item.projects.isEmpty {
                        HStack(alignment: .top, spacing: 10) {
                            Text(L10n.text("关联项目")).foregroundStyle(Palette.muted)
                                .frame(width: 76, height: ControlMetrics.height, alignment: .leading)
                            Flow(spacing: 5, vertical: 4) {
                                ForEach(item.projects.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                                    if let name = desk.projects[id] {
                                        RecallButton { desk.openProject(id) } label: {
                                            HStack(spacing: 5) {
                                                Glyph("Folder", 14)
                                                Text(name).lineLimit(1)
                                                Glyph("ChevronRight", 11)
                                            }
                                        }.buttonStyle(FlatButton(.compact))
                                    } else { Text(L10n.text("项目不可用")).foregroundStyle(Palette.muted) }
                                }
                            }
                        }
                    }
                    if !item.environment.isEmpty { metadata(L10n.text("环境"), item.environment) }
                    if !item.tags.isEmpty { metadata(L10n.text("标签"), item.tags) }
                    if !item.note.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.text("备注")).font(ContentFont.heading).foregroundStyle(Palette.muted)
                            Text(item.note).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    let variables = item.fields.filter { !$0.variable.isEmpty }
                    if !variables.isEmpty {
                        RecallButton(L10n.text("复制为 ENV")) {
                            do { desk.copy(try VaultEnvironment.block(variables), from: [item]) }
                            catch { desk.message = error.localizedDescription }
                        }.buttonStyle(Pill())
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(L10n.text("创建于 ") + item.created.formatted(date: .numeric, time: .shortened))
                        if let used = item.lastUsed { Text(L10n.text("上次使用 ") + used.formatted(date: .numeric, time: .shortened)) }
                    }.font(ContentFont.caption).foregroundStyle(Palette.muted)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
            }
            Palette.divider.frame(height: 1)
            HStack {
                Text(L10n.text("更新于 ") + item.modified.formatted(date: .numeric, time: .shortened))
                    .lineLimit(1).recallHelp(L10n.text("闲置 5 分钟自动锁定"))
                Spacer()
                RecallButton(L10n.text("↵ 复制主要字段")) {
                    if let field = item.primary { desk.copy(field.value, from: [item]) }
                }.disabled(item.primary == nil).keyboardShortcut(.defaultAction)
            }.padding(.horizontal, 16).frame(height: 42).font(ContentFont.caption).foregroundStyle(Palette.muted)
        }
        .task(id: revealed) {
            guard revealed != nil else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { revealed = nil }
        }
        .recallConfirmation(L10n.text("永久删除这条凭据？"), isPresented: $deleting) {
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("删除"), role: .destructive) {
                desk.save([], deleting: item.id) { desk.selected = nil; desk.notice = L10n.text("已删除") }
            }
        } message: { Text(L10n.text("所有关联项目都会失去这条凭据。")) }
    }

    private func metadata(_ label: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).foregroundStyle(Palette.muted).frame(width: 76, alignment: .leading)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ field: CredentialField, primary: Bool) -> some View {
        let masked = field.hidden && revealed != field.id
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(field.displayName).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    Text(masked ? "••••••••••••" : (field.value.isEmpty ? L10n.text("空值") : field.value))
                        .font(ContentFont.code).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                if let url = field.website {
                    IconButton("arrow.up.right", L10n.text("打开网站"), size: 13) { openURL(url) }
                }
                if field.hidden {
                    IconButton(masked ? "eye" : "eye.slash", masked ? L10n.text("显示 10 秒") : L10n.text("隐藏"), size: 14) {
                        revealed = masked ? field.id : nil
                    }
                }
                if primary {
                    RecallButton { desk.copy(field.value, from: [item]) } label: {
                        RecallLabel(L10n.text("复制"), symbol: "Copy")
                    }.buttonStyle(Pill()).fixedSize()
                } else {
                    IconButton("Copy", L10n.text("复制%@", field.displayName), size: 14) {
                        desk.copy(field.value, from: [item])
                    }.disabled(field.value.isEmpty)
                }
                RecallIconMenu(title: L10n.text("更多操作")) {
                    if field.hidden {
                        RecallButton(L10n.text("更换%@…", field.displayName)) {
                            replacement = ""
                            replacing = field.id
                        }
                    }
                    if !field.variable.isEmpty {
                        RecallButton(L10n.text("复制变量名")) { desk.copy(field.variable, from: [item]) }
                        RecallButton(L10n.text("复制为 ENV")) { desk.copy(VaultEnvironment.line(field), from: [item]) }
                    }
                    RecallButton(L10n.text("复制为 JSON")) {
                        let name = field.variable.isEmpty ? field.displayName : field.variable
                        if let data = try? JSONEncoder().encode([name: field.value]) {
                            desk.copy(String(decoding: data, as: UTF8.self), from: [item])
                        }
                    }
                    if field.hidden && !field.value.contains(where: \.isNewline) {
                        RecallButton(L10n.text("复制为 Bearer 请求头")) { desk.copy("Authorization: Bearer " + field.value, from: [item]) }
                    }
                }
            }
            if !field.variable.isEmpty && field.name != field.variable {
                Text(field.variable).font(ContentFont.caption).foregroundStyle(Palette.secondary)
            }
            if replacing == field.id {
                RecallSecureField(L10n.text("输入新值"), text: $replacement)
                HStack {
                    if item.projects.count > 1 {
                        Text(L10n.text("将同步更新 %@ 个项目", "\(item.projects.count)")).font(ContentFont.caption).foregroundStyle(Palette.gold)
                    }
                    Spacer()
                    RecallButton(L10n.text("取消")) { replacing = nil; replacement = "" }
                    RecallButton(L10n.text("确认更换")) {
                        guard let index = item.fields.firstIndex(where: { $0.id == field.id }) else { return }
                        var updated = item
                        updated.fields[index].value = replacement
                        updated.modified = Date()
                        desk.save([updated]) {
                            replacement = ""
                            replacing = nil
                            revealed = nil
                            desk.notice = L10n.text("已更换本地凭据")
                        }
                    }.buttonStyle(PrimaryButton()).disabled(replacement.isEmpty)
                }
            }
        }.padding(primary ? 13 : 0).background(primary ? Palette.input : .clear, in: RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
    }
}
