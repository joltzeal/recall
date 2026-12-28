import SwiftUI
import RecallContracts

struct RecordFields: View {
    let feature: Feature
    let projects: [WorkspaceRecord]
    @Binding var values: Values
    let provider: (any TextGeneration)?
    @Binding var generating: Bool
    @Binding var writeOnCreate: Bool
    @Binding var includeReference: Bool
    let editing: Bool
    let failure: String?
    let reviewDocument: () -> Void
    let submit: () -> Void
    @Environment(\.isFloatingPanel) private var floating
    @FocusState private var focused: String?
    @State private var expanded = false
    @State private var customTool = false

    private var project: Bool { feature.layout == .projects }
    private var floatingTask: Bool { floating && feature.layout == .tasks }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if floatingTask {
                taskComposer
                actions.frame(height: ControlMetrics.floatingBar)
            } else {
                actions.padding(.vertical, ControlMetrics.fieldInset)
                fields.scrollableFields(failure: failure)
            }
        }
        .onAppear {
            expanded = editing || !(values["last"] ?? "").isEmpty
            focused = feature.fields.first(where: \.required)?.id ?? feature.fields.first?.id
        }
        .onChange(of: failure) { _, message in
            if message != nil { focused = feature.fields.first(where: \.required)?.id }
        }
    }

    private var actions: some View {
        HStack(spacing: ControlMetrics.labelSpacing) {
            options
            Spacer(minLength: 0)
            RecallSubmitButton(title: editing ? L10n.text("保存") : (project ? L10n.text("创建") : L10n.text("添加")) + feature.label, action: submit)
                .fixedSize().disabled(generating)
        }.padding(.horizontal, floatingTask ? ControlMetrics.panelInset : ControlMetrics.fieldGroupInset)
    }

    private var taskComposer: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.contentTop) {
            capture.padding(.horizontal, ControlMetrics.fieldGroupInset)
            writing
            if let progress = feature.fields.first(where: { $0.kind == .progress }) {
                VStack(spacing: ControlMetrics.contentTop) {
                    Palette.divider.frame(height: ControlMetrics.hairline)
                    taskSchedule(progress)
                }.padding(.horizontal, ControlMetrics.fieldGroupInset)
            }
            if let failure {
                Text(verbatim: failure).foregroundStyle(Palette.warning)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true).recallHelp(failure)
                    .padding(.horizontal, ControlMetrics.fieldGroupInset)
            }
        }
        .padding(.vertical, ControlMetrics.panelInset)
        .recallInputGroup(highlighted: focused == "title", invalid: failure != nil, prominent: true)
        .padding(.horizontal, ControlMetrics.floatingInset)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.contentTop) {
            Group {
                if project { projectFields }
                else { capture }
            }.padding(.horizontal, ControlMetrics.fieldGroupInset)
            if project {
                ProjectProfileEditor(projects: projects, values: $values,
                                     action: feature.templates.first { $0.output == "profile" },
                                     provider: provider, generating: $generating)
                    .padding(.horizontal, ControlMetrics.fieldGroupInset)
            }
            writing
        }
        .recallAnimation(Motion.reveal, value: expanded)
    }

    @ViewBuilder private var writing: some View {
        if let action = feature.writing {
            WritingField(action: action, provider: provider, values: $values, generating: $generating,
                         reference: $includeReference, writeOnCreate: $writeOnCreate, editing: editing,
                         reviewDocument: project && editing ? reviewDocument : nil, groupActions: floatingTask)
        }
    }

    private var projectFields: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Glyph("Box", ControlMetrics.projectIconColumn).foregroundStyle(Palette.nav)
                input("name", hint: L10n.text("项目名称"), font: ContentFont.fieldTitle)
            }.frame(height: ControlMetrics.fieldHeight)
            ForEach(feature.fields) { field in
                if case .directory(let name) = field.kind {
                    HStack(spacing: 8) {
                        Glyph("Folder", 16).foregroundStyle(Palette.muted).frame(width: ControlMetrics.projectIconColumn)
                        input(field.id, hint: L10n.text("粘贴本地目录，或选择文件夹"))
                        RecallButton(L10n.text("选择文件夹")) { chooseFolder(field.id, nameField: name) }
                            .buttonStyle(Pill(compact: true)).fixedSize()
                    }.padding(.top, 13).padding(.bottom, 15)
                }
            }
            Palette.divider.frame(height: 1).padding(.bottom, 10)
            HStack(spacing: 12) {
                label("flag", L10n.text("目标"))
                multiline("goal", hint: L10n.text("想达成什么？"), lines: 1...2)
            }.padding(.bottom, 8)
            HStack(spacing: 12) {
                label("ArrowRight", L10n.text("下一步"))
                multiline("next", hint: L10n.text("下次从哪里继续？"), lines: 1...2)
            }.frame(minHeight: 37)
            if expanded {
                HStack(spacing: 12) {
                    label("History", L10n.text("上次进度"))
                    multiline("last", hint: L10n.text("写下当前进度"), lines: 1...2)
                }.padding(.top, 14)
            } else {
                RecallButton { expanded = true; focused = "last" } label: {
                    RecallLabel(L10n.text("补充上次进度"), symbol: "Plus")
                        .foregroundStyle(Palette.nav).frame(height: ControlMetrics.height)
                }.buttonStyle(FlatButton()).padding(.top, 8)
            }
        }
    }

    private func label(_ glyph: String, _ text: String) -> some View {
        RecallLabel(text, symbol: glyph)
            .foregroundStyle(Palette.muted).frame(width: 100, alignment: .leading)
    }

    private var capture: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(feature.fields) { field in
                switch field.kind {
                case .text, .copyable:
                    let hint = switch feature.layout {
                    case .tasks: L10n.text("接下来要做什么？")
                    case .bookmarks: field.required ? L10n.text("粘贴网址") : L10n.text("收藏名称（可选）")
                    default: field.placeholder.isEmpty ? field.label : field.placeholder
                    }
                    if floatingTask && field.id == "title" {
                        HStack(spacing: ControlMetrics.fieldInset) {
                            Glyph("CircleDashed", ControlMetrics.projectIconColumn)
                                .foregroundStyle(focused == field.id ? Palette.focus : Palette.muted)
                            RecallTextField(hint, text: binding(field.id), embedded: true)
                                .font(ContentFont.fieldTitle).focused($focused, equals: field.id).onSubmit(submit)
                                .accessibilityLabel(field.label)
                        }.frame(minHeight: ControlMetrics.quickHeight)
                    } else {
                        input(field.id, hint: hint, font: field.id == feature.fields.first?.id ? ContentFont.lead : ContentFont.body)
                    }
                case .tags:
                    HStack(spacing: 7) {
                        Glyph("number", 13).foregroundStyle(Palette.muted)
                        RecallTagField(title: field.placeholder.isEmpty ? field.label : field.placeholder, text: binding(field.id))
                            .focused($focused, equals: field.id).onSubmit(submit)
                    }
                case .multiline:
                    multiline(field.id, hint: L10n.text("记下此刻的想法…"), lines: 4...8)
                case .progress:
                    if !floatingTask { taskSchedule(field) }
                case .directory(let name):
                    HStack {
                        input(field.id, hint: field.label)
                        RecallButton(L10n.text("选择文件夹")) { chooseFolder(field.id, nameField: name) }
                    }
                default: EmptyView()
                }
            }
        }
    }

    private func binding(_ id: String) -> Binding<String> {
        Binding(get: { values[id] ?? "" }, set: { newValue in
            values[id] = newValue
            if project && id == "goal" { values.projectSources[id] = nil }
        })
    }

    private func taskSchedule(_ field: Field) -> some View {
        let stage = Stage(rawValue: values["stage"] ?? "") ?? .waiting
        let start = values["startDay"] ?? ""
        let end = values["day"] ?? ""
        return HStack(spacing: ControlMetrics.inset) {
            Text(L10n.text("开始")).foregroundStyle(Palette.muted)
            DayField(text: Binding(get: { values["startDay"] ?? "" }, set: { day in
                values["startDay"] = day
                if (values["day"] ?? "").isEmpty { values["day"] = day }
            }), title: L10n.text("开始日期"), fallback: LocalDay.date(end), emptyLabel: end.isEmpty ? L10n.text("未安排") : L10n.text("同结束日"))
            Text(L10n.text("结束")).foregroundStyle(Palette.muted)
            DayField(text: Binding(get: { values["day"] ?? "" }, set: { day in
                values["day"] = day
                if day.isEmpty { values["startDay"] = nil }
            }), title: L10n.text("计划结束日期"), fallback: LocalDay.date(start))
            Spacer(minLength: 0)
            Text(field.label).foregroundStyle(Palette.muted)
            if stage == .active || stage == .review {
                RecallTextField(L10n.text("可选"), text: binding(field.id))
                    .frame(width: ControlMetrics.progressWidth)
                    .multilineTextAlignment(.trailing).monospacedDigit()
                    .accessibilityLabel(L10n.text("进度百分比")).onSubmit(submit)
                Text("%")
            } else {
                Text(stage == .completed ? "100%" : "0%")
                    .recallHelp(L10n.text("切换到进行中或待检查后可填写进度"))
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func input(_ id: String, hint: String, font: Font = ContentFont.record) -> some View {
        RecallTextField(hint, text: binding(id)).font(font)
            .focused($focused, equals: id).onSubmit(submit)
    }

    private func multiline(_ id: String, hint: String, lines: ClosedRange<Int>) -> some View {
        RecallTextField(hint, text: binding(id), axis: .vertical)
            .lineLimit(lines).font(ContentFont.record).focused($focused, equals: id)
    }

    @ViewBuilder private var options: some View {
        if let field = feature.fields.first(where: { $0.kind == .project }) {
            RecallSelect(title: field.label, selection: binding(field.id),
                         options: [("", L10n.text("未归类"))] + projects.map { ($0.id.key.uuidString, $0.title) },
                         symbol: "Folder", compact: true, placeholder: L10n.text("选择项目"))
                .frame(maxWidth: ControlMetrics.choiceWidth, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
        }
        ForEach(feature.fields) { field in
            switch field.kind {
            case .suggestions(let choices):
                tool(field, choices)
            case .projectStage:
                let stage = ProjectStage(values: values)
                stagePicker(field, current: stage.rawValue, choices: ProjectStage.allCases.map(\.rawValue))
            case .toggle:
                let enabled = values[field.id] == "1"
                let label = field.id == "active" && !enabled ? L10n.text("已暂停") : field.label
                RecallCheckbox(label, isOn: Binding(
                    get: { values[field.id] == "1" },
                    set: { values[field.id] = $0 ? "1" : "0" }
                )).fixedSize().recallHelp(field.label)
            case .day:
                if feature.layout != .tasks { DayField(text: binding(field.id), title: field.label) }
            case .stage:
                let stage = Stage(rawValue: values[field.id] ?? "") ?? .waiting
                stagePicker(field, current: stage.rawValue, choices: Stage.allCases.map(\.rawValue))
            default: EmptyView()
            }
        }
    }

    private func stagePicker(_ field: Field, current: String, choices: [String]) -> some View {
        let selection = Binding(get: { current }, set: { value in
            if field.kind == .projectStage {
                values["active"] = value == ProjectStage.active.rawValue ? "1" : "0"
            }
            if values[field.id] != value { values["boardOrder"] = nil }
            values[field.id] = value
        })
        return RecallSelect(title: field.label, selection: selection, options: choices.map { ($0, L10n.text($0)) },
                            symbol: "CircleDot", compact: true).fixedSize()
    }

    @ViewBuilder private func tool(_ field: Field, _ choices: [String]) -> some View {
        let value = values[field.id] ?? ""
        if customTool {
            input(field.id, hint: L10n.text("输入选项")).frame(width: 120)
            IconButton("X", L10n.text("清除选项"), size: 13, box: .compact) { customTool = false; values[field.id] = "" }
        } else {
            RecallMenu(.chip) {
                RecallMenuOptions(field.label, selection: binding(field.id)) {
                    Text(L10n.text("未关联")).tag("")
                    ForEach(choices, id: \.self) { item in Text(verbatim: item).tag(item) }
                }
                Divider()
                RecallButton(L10n.text("自定义…")) {
                    if choices.contains(value) { values[field.id] = "" }
                    customTool = true
                    focused = field.id
                }
            } label: {
                MenuTitle(title: value.isEmpty ? field.label : value, symbol: "Cpu")
            }
            .frame(maxWidth: ControlMetrics.choiceWidth, alignment: .leading)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel(field.label).accessibilityValue(value)
            .recallHelp(value.isEmpty ? field.label : value)
        }
    }

    private func chooseFolder(_ pathField: String, nameField: String) {
        guard let url = chooseDirectory() else { return }
        values[pathField] = url.path
        if (values[nameField] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            values[nameField] = url.lastPathComponent
        }
    }
}

struct DayField: View {
    @Binding var text: String
    var title: String
    var fallback: Date?
    var emptyLabel = L10n.text("未安排")
    @State private var showing = false

    var body: some View {
        RecallDateButton(title: title, value: text.isEmpty ? emptyLabel : dayLabel(text), presented: $showing, compact: true)
            .recallDropdown(isPresented: $showing) {
                VStack {
                    RecallCalendar(title: title, selection: Binding(
                        get: { LocalDay.date(text) ?? fallback ?? Date() },
                        set: { text = LocalDay.key($0) }
                    ))
                    HStack {
                        RecallButton(L10n.text("清除日期")) {
                            text = ""
                            showing = false
                        }
                        Spacer()
                        RecallButton(L10n.text("今天")) {
                            text = LocalDay.key()
                            showing = false
                        }
                        RecallButton(L10n.text("完成")) { showing = false }
                    }
                }.padding(ControlMetrics.popoverInset).frame(width: ControlMetrics.popoverWidth)
            }
    }
}
