import SwiftUI
import RecallContracts

struct ProjectProfileEditor: View {
    let projects: [WorkspaceRecord]
    @Binding var values: Values
    let action: WritingAction?
    let provider: (any TextGeneration)?
    @Binding var generating: Bool
    @State private var analyzing = false
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.fieldInset) {
            HStack(spacing: ControlMetrics.inset) {
                Text(L10n.text("项目资料")).font(ContentFont.heading)
                Spacer()
                if action != nil {
                    RecallButton {
                        analyzing.toggle()
                    } label: {
                        RecallLabel(analyzing ? L10n.text("收起分析") : L10n.text("AI 智能填写"), symbol: "sparkles")
                    }.buttonStyle(Pill(compact: true)).disabled(generating)
                }
            }
            if analyzing, let action {
                ProjectAnalysisEditor(action: action, provider: provider, values: $values, generating: $generating) {
                    analyzing = false
                    expanded = true
                }
            }
            RecallDisclosure(L10n.text("摘要、标签和属性 · %@", "\(values.projectProperties.count)"), isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                    field("summary", L10n.text("一句话摘要"), multiline: true)
                    HStack(spacing: ControlMetrics.inset) {
                        field("projectKind", L10n.text("项目类型"))
                        field("aliases", L10n.text("别名"))
                    }
                    field("tags", L10n.text("项目标签，空格分隔"))
                    ForEach(values.projectProperties) { property in
                        propertyRow(property)
                    }
                    RecallButton { values.projectProperties.append(ProjectProperty()) } label: {
                        RecallLabel(L10n.text("添加属性"), symbol: "Plus")
                    }.buttonStyle(FlatButton(.compact))
                }.padding(.top, ControlMetrics.inset)
            }
            ForEach(values.additionalRoots, id: \.self) { path in
                HStack {
                    Glyph("Folder", 14)
                    Text(verbatim: path).lineLimit(1).truncationMode(.middle).recallHelp(path)
                    Spacer()
                    IconButton("X", L10n.text("移除附加目录"), size: 13, box: .compact) {
                        values.additionalRoots.removeAll { $0 == path }
                    }
                }.foregroundStyle(Palette.secondary)
            }
            RecallButton {
                if let url = chooseDirectory(), !values.projectRoots.contains(url.path) {
                    values.additionalRoots.append(url.path)
                    values["projectAccess"] = nil
                }
            } label: {
                RecallLabel(L10n.text("添加工作或素材目录"), symbol: "FolderPlus")
            }.buttonStyle(FlatButton(.compact))
            if !values.projectRoots.isEmpty {
                RecallCheckbox(L10n.text("允许本机工具按目录读取资料、文档和待办，回写进度、属性与看板"), isOn: Binding(
                    get: { values["projectAccess"] == "1" },
                    set: { values["projectAccess"] = $0 ? "1" : nil }
                )).font(ContentFont.caption)
            }
        }
        .onChange(of: values["path"]) { values["projectAccess"] = nil }
        .onChange(of: values.additionalRoots) {
            if values.projectRoots.isEmpty { values["projectAccess"] = nil }
        }
    }

    private func field(_ key: String, _ title: String, multiline: Bool = false) -> some View {
        HStack(spacing: ControlMetrics.labelSpacing) {
            RecallTextField(title, text: Binding(get: { values[key] ?? "" }, set: { value in
                values[key] = value
                values.projectSources[key] = nil
            }), axis: multiline ? .vertical : .horizontal).lineLimit(1...4)
            if let source = values.projectSources[key] {
                Text("AI").font(ContentFont.caption).foregroundStyle(Palette.focus).recallHelp(source)
            }
        }
    }

    private func binding<T>(_ property: ProjectProperty, _ key: WritableKeyPath<ProjectProperty, T>) -> Binding<T> {
        Binding(get: {
            let item = values.projectProperties.first { $0.id == property.id } ?? property
            return item[keyPath: key]
        }, set: { value in
            var items = values.projectProperties
            guard let index = items.firstIndex(where: { $0.id == property.id }) else { return }
            items[index][keyPath: key] = value
            items[index].source = ProjectProperty.manualSource
            values.projectProperties = items
        })
    }

    private func selectionField(_ property: ProjectProperty, value: Binding<String>) -> some View {
        let options = binding(property, \.options)
        let names = ProjectProperty.selections(property.options ?? property.value)
        return VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
            RecallTextField(L10n.text("选项，用顿号分隔"), text: Binding(
                get: { options.wrappedValue ?? value.wrappedValue },
                set: { options.wrappedValue = $0 }
            ))
            if property.kind == .option {
                RecallSelect(title: L10n.text("选择属性值"), selection: value,
                             options: names.map { ($0, $0) }, compact: true)
            } else {
                RecallMultiSelect(title: L10n.text("选择多个值"), selection: Binding(
                    get: { Set(ProjectProperty.selections(value.wrappedValue)) },
                    set: { selected in
                        if options.wrappedValue == nil { options.wrappedValue = value.wrappedValue }
                        value.wrappedValue = names.filter(selected.contains).joined(separator: "、")
                    }
                ), options: names.map { ($0, $0) })
            }
        }
    }

    private func propertyRow(_ property: ProjectProperty) -> some View {
        let value = binding(property, \.value)
        return HStack(spacing: ControlMetrics.labelSpacing) {
            RecallTextField(L10n.text("属性名"), text: binding(property, \.name)).frame(width: ControlMetrics.choiceWidth)
            RecallSelect(title: L10n.text("属性类型"), selection: binding(property, \.kind),
                         options: ProjectProperty.Kind.allCases.map { ($0, $0.localizedLabel) }, compact: true)
            switch property.kind {
            case .flag:
                RecallSelect(title: L10n.text("值"), selection: value, options: [("", L10n.text("请选择")), ("是", L10n.text("是")), ("否", L10n.text("否"))])
            case .project:
                RecallSelect(title: L10n.text("项目"), selection: value,
                             options: [("", L10n.text("选择项目"))] + projects.map { ($0.id.key.uuidString, $0.title) })
            case .file:
                RecallTextField(L10n.text("文件或目录"), text: value)
                IconButton("Folder", L10n.text("选取文件或目录")) {
                    if let url = RecallFilePanel.open(.filesAndDirectories).first { value.wrappedValue = url.path }
                }
            case .date:
                DayField(text: value, title: L10n.text("属性日期"), emptyLabel: L10n.text("选择日期"))
            case .option, .choices:
                selectionField(property, value: value)
            default:
                RecallTextField(L10n.text("属性值"), text: value)
            }
            Text(L10n.text(property.source)).font(ContentFont.caption).foregroundStyle(Palette.muted)
                .lineLimit(1).recallHelp(L10n.text(property.source))
            IconButton("X", L10n.text("移除属性"), size: 13, box: .compact) {
                values.projectProperties.removeAll { $0.id == property.id }
            }
        }
    }
}

private struct ProjectAnalysisEditor: View {
    let action: WritingAction
    let provider: (any TextGeneration)?
    @Binding var values: Values
    @Binding var generating: Bool
    let applied: () -> Void
    @State private var readme = false
    @State private var manifest = false
    @State private var listing = false
    @State private var intro = ""
    @State private var brief: URL?
    @State private var token: UUID?
    @State private var preview: WritingRequest?
    @State private var proposals = [ProjectProposal]()
    @State private var selected = Set<String>()
    @State private var error: String?

    private var source: String {
        let materials = [(readme, "README"), (manifest, L10n.text("清单")), (listing, L10n.text("一级目录")),
                         (brief != nil, L10n.text("文本文件")), (!intro.isEmpty, L10n.text("说明"))]
        let included = materials.compactMap { $0.0 ? $0.1 : nil }
        return "AI · " + (included.isEmpty ? L10n.text("名称与目标") : included.joined(separator: "、"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            if !proposals.isEmpty {
                ForEach(proposals) { item in
                    RecallCheckbox(item.title + "　" + item.value, isOn: Binding(
                        get: { selected.contains(item.id) },
                        set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } }
                    )).fixedSize(horizontal: false, vertical: true)
                    if let previous = item.previous, !previous.isEmpty {
                        Text(verbatim: L10n.text("现有值　") + previous).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    }
                }
            } else if let preview {
                ScrollView {
                    Text(verbatim: preview.text).font(ContentFont.caption).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: ControlMetrics.formHeight / 2)
            } else {
                Text(action.sourceHint).font(ContentFont.caption).foregroundStyle(Palette.secondary)
                if values["path"]?.isEmpty == false {
                    HStack {
                        RecallCheckbox("README", isOn: $readme)
                        RecallCheckbox(L10n.text("工程清单"), isOn: $manifest)
                        RecallCheckbox(L10n.text("一级文件和目录名"), isOn: $listing)
                    }.disabled(token != nil)
                }
                HStack(spacing: ControlMetrics.inset) {
                    RecallButton {
                        if let file = RecallFilePanel.open(title: L10n.text("选取说明或字幕"), prompt: L10n.text("选取"),
                            message: L10n.text("支持 TXT、Markdown、SRT、VTT，预览开头最多 48 KiB。")).first {
                            brief = file
                            error = nil
                        }
                    } label: {
                        RecallLabel(brief?.lastPathComponent ?? L10n.text("选取说明或字幕…"), symbol: "FileText")
                            .lineLimit(1).truncationMode(.middle)
                    }.buttonStyle(FlatButton(.compact))
                    if brief != nil {
                        IconButton("X", L10n.text("移除说明文件"), size: 13, box: .compact) { brief = nil }
                    }
                }.disabled(token != nil)
                RecallTextField(L10n.text("补充说明，例如剪辑主题、交付要求"), text: $intro, axis: .vertical)
                    .lineLimit(1...4).disabled(token != nil)
            }
            if let error { Text(error).foregroundStyle(Palette.warning) }
            HStack {
                if token != nil {
                    RecallLoading(preview == nil ? L10n.text("读取材料") : L10n.text("生成建议")).controlSize(.mini)
                    RecallButton(L10n.text("取消")) { stop() }
                } else {
                    if preview != nil { RecallButton(L10n.text("重新选材")) { clear() } }
                    Spacer()
                    if proposals.isEmpty {
                        RecallButton(preview == nil ? L10n.text("预览发送内容") : L10n.text("发送并生成")) {
                            generating = true
                            error = nil
                            token = UUID()
                        }.buttonStyle(Pill()).disabled(generating)
                    } else {
                        RecallButton(L10n.text("填入所选属性")) {
                            var updated = values
                            for item in proposals where selected.contains(item.id) { item.adopt(in: &updated, source: source) }
                            values = updated
                            applied()
                        }.buttonStyle(Pill()).disabled(selected.isEmpty)
                    }
                }
            }.buttonStyle(FlatButton(.compact))
        }
        .onChange(of: values) { clear() }
        .task(id: token) { if let token { await generate(token) } }
    }

    private func stop() {
        if token != nil { generating = false }
        token = nil
    }

    private func clear() {
        stop()
        preview = nil
        proposals = []
        selected = []
        error = nil
    }

    private func generate(_ request: UUID) async {
        let original = values
        defer { if token == request { stop() } }
        do {
            if let preview {
                guard let provider else { throw WorkspaceError.invalid(L10n.text("请先在设置中配置 AI 服务。")) }
                let text = try await preview.generate(using: provider)
                guard !Task.isCancelled, request == token, original == values else { return }
                proposals = try ProjectProposal.decode(text, current: original, source: source)
                selected = Set(proposals.filter { ($0.previous ?? "").isEmpty }.map(\.id))
            } else {
                var inputs = original
                inputs["intro"] = intro
                inputs["briefFile"] = brief?.path
                inputs["listing"] = listing ? "1" : nil
                inputs["manifest"] = manifest ? "1" : nil
                let result = try await action.prepare(values: inputs, includeReference: readme)
                guard !Task.isCancelled, request == token, original == values else { return }
                preview = result
            }
        } catch {
            guard !Task.isCancelled, request == token else { return }
            self.error = (error as? WorkspaceError)?.errorDescription ?? L10n.text("项目分析失败。可修改材料重试或直接保存。")
        }
    }
}
