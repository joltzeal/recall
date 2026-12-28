import SwiftUI
import RecallContracts

struct ProjectInput: Equatable {
    var text = ""
    var kind: FeatureLayout = .tasks
}

extension Workbench {
    func proposeTask(_ text: String, project: UUID?) {
        guard let owner = workspace.feature(.tasks) else { return }
        sheet = .edit(owner.draft(text: text, project: project))
    }

    func saveProjectInput(for id: RecordID) async {
        guard let input = projectInputs[id], !input.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              savingProjectInputs.insert(id).inserted else { return }
        defer { savingProjectInputs.remove(id) }
        do {
            guard let owner = workspace.feature(input.kind) else { throw WorkspaceError.unavailable }
            let saved = try await workspace.save(owner.draft(text: input.text, project: id.key))
            if projectInputs[id] == input { projectInputs[id] = nil }
            showSavedProjectTask(saved)
            notice = input.kind == .tasks ? L10n.text("已添加到项目待办") : L10n.text("已保存到项目笔记")
            refresh()
        } catch {
            self.error = (error as? WorkspaceError)?.errorDescription ?? L10n.text("保存失败，输入已保留。")
        }
    }
}

struct TaskHandoffButton: View {
    let model: Workbench
    let row: WorkspaceRecord
    var inMenu = false

    var body: some View {
        if row.stage != .completed, let service = model.workspace.handoff {
            if inMenu {
                RecallSubmenu(L10n.text("工具回写")) { commands(service) }
            } else {
                RecallMenu(L10n.text("工具回写")) { commands(service) }
            }
        }
    }

    @ViewBuilder private func commands(_ service: any TaskHandoff) -> some View {
        RecallButton(L10n.text("授权完成此项并复制交接")) {
            Task {
                do {
                    let url = try await service.authorizeCompletion(of: row)
                    model.copy(L10n.text("待办　%@\n仅在完成且验收通过后打开以下一次性链接，向 Recall 回写完成。否则请说明进展和问题。\n%@",
                                         row.title, url.absoluteString))
                } catch { model.error = L10n.text("授权失败，请刷新待办后重试。") }
            }
        }
        RecallButton(L10n.text("撤销此项回写授权")) {
            Task {
                do {
                    try await service.revokeCompletion(of: row)
                    model.notice = L10n.text("此任务的回写授权已取消")
                } catch { model.error = L10n.text("撤销失败，请重试。") }
            }
        }
    }
}

struct ProjectCapture: View {
    let model: Workbench
    let project: WorkspaceRecord
    @FocusState private var focused: Bool
    @State private var speech: (any SpeechCapture)?
    @State private var finishing = false
    @State private var started = false

    var body: some View {
        let input = Binding(get: { model.projectInputs[project.id] ?? ProjectInput() },
                            set: { model.projectInputs[project.id] = $0 })
        let isTask = input.wrappedValue.kind == .tasks
        HStack(spacing: 8) {
            RecallSegmentedControl(title: L10n.text("记录类型"), selection: input.kind, options: [(.tasks, L10n.text("待办")), (.notes, L10n.text("笔记"))])
                .fixedSize().disabled(speech != nil)
            RecallTextField(isTask ? L10n.text("添加项目待办…") : L10n.text("写下想法、问题或决定…"), text: input.text, axis: .vertical, embedded: true)
                .lineLimit(1...4).focused($focused)
                .onSubmit { save() }
                .disabled(speech != nil)
            if finishing {
                RecallButton(L10n.text("保留转写")) { stop() }.buttonStyle(FlatButton(.compact))
            } else if speech != nil {
                IconButton("stop.circle.fill", started ? L10n.text("停止录音") : L10n.text("取消"), size: 19, tint: Palette.warning) {
                    guard started else { stop(); return }
                    finishing = true
                    speech?.finish()
                }
            } else if let capture = model.workspace.speechCapture {
                IconButton("mic", L10n.text("语音输入（本机识别）"), size: 15) {
                    listen(capture(), prefix: input.wrappedValue.text)
                }
            }
            IconButton("arrow.up.circle.fill", isTask ? L10n.text("添加项目待办") : L10n.text("保存到项目笔记"), size: 19) { save() }
                .disabled(speech != nil || input.wrappedValue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .disabled(model.savingProjectInputs.contains(project.id))
        .padding(.horizontal, ControlMetrics.fieldInset).padding(.vertical, ControlMetrics.fieldVertical)
        .recallInputGroup(highlighted: speech != nil)
        .onDisappear { stop() }
    }

    private func stop() {
        speech?.cancel()
        speech = nil
        started = false
        finishing = false
    }

    private func listen(_ session: any SpeechCapture, prefix: String) {
        speech = session
        Task {
            do {
                try await session.start { text, final in
                    guard speech === session else { return }
                    if !text.isEmpty { model.projectInputs[project.id, default: ProjectInput()].text = prefix + text }
                    if final {
                        if text.isEmpty { model.notice = L10n.text("未收到完整转写，可编辑现有文字或重试") }
                        stop()
                        focused = true
                    }
                }
                if speech === session { started = true }
            } catch {
                guard speech === session else { return }
                stop()
                model.error = (error as? WorkspaceError)?.errorDescription ?? L10n.text("语音转写失败，请重试。")
            }
        }
    }

    private func save() {
        guard speech == nil else { return }
        Task { await model.saveProjectInput(for: project.id) }
    }
}

struct ProjectBrief: View {
    let model: Workbench
    let project: WorkspaceRecord
    let agenda: ProjectAgenda
    @State private var showingAI = false
    @State private var fullProgress = false

    var body: some View {
        let last = project.value("last")
        let next = project.value("next")
        let longProgress = [last, next].contains { $0.prefix(50).count == 50 || $0.contains(where: \.isNewline) }
        let lineLimit: Int? = longProgress && !fullProgress ? 3 : nil
        VStack(alignment: .leading, spacing: ControlMetrics.boardGap) {
            HStack(spacing: ControlMetrics.inset) {
                Text(L10n.text("项目进度")).font(ContentFont.title).accessibilityAddTraits(.isHeader)
                if longProgress {
                    RecallButton(fullProgress ? L10n.text("收起") : L10n.text("展开全文")) { fullProgress.toggle() }
                        .foregroundStyle(Palette.secondary)
                }
                Spacer(minLength: 0)
                if model.workspace.ai != nil {
                    RecallButton { showingAI = true } label: {
                        RecallLabel(L10n.text("AI 下一步"), symbol: "sparkles")
                    }.foregroundStyle(Palette.focus)
                }
                RecallButton { model.sheet = .progress(project) } label: {
                    RecallLabel(L10n.text("记录进度"), symbol: "SquarePen")
                }.buttonStyle(Pill(compact: true))
            }.font(ContentFont.caption)
            if agenda.total > 0 {
                HStack(spacing: ControlMetrics.boardGap) {
                    Text(L10n.text("已完成 %@ / %@", "\(agenda.completed)", "\(agenda.total)")).fixedSize()
                    RecallProgress(value: Double(agenda.completed), total: Double(agenda.total))
                        .controlSize(.small).accessibilityLabel(L10n.text("待办完成进度"))
                    if agenda.scheduled > 0 {
                        Text(L10n.text("今天完成 %@ / %@", "\(agenda.scheduled - agenda.dueToday)", "\(agenda.scheduled)")).fixedSize()
                    }
                    if agenda.review > 0 { Text(L10n.text("%@ 项待检查", "\(agenda.review)")).foregroundStyle(Palette.focus).fixedSize() }
                }.font(ContentFont.caption).monospacedDigit().foregroundStyle(Palette.secondary)
            }
            if !last.isEmpty || !next.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: ControlMetrics.boardGap, verticalSpacing: ControlMetrics.inset) {
                    if !last.isEmpty {
                        GridRow(alignment: .top) {
                            Text(L10n.text("上次进度")).foregroundStyle(Palette.muted).fixedSize()
                            Text(verbatim: last).textSelection(.enabled).lineLimit(lineLimit)
                                .fixedSize(horizontal: false, vertical: true).foregroundStyle(Palette.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if !next.isEmpty {
                        GridRow(alignment: .top) {
                            Text(L10n.text("下一步")).foregroundStyle(Palette.link).fixedSize()
                                .frame(minHeight: ControlMetrics.compactHeight)
                            HStack(alignment: .top, spacing: ControlMetrics.inset) {
                                Text(verbatim: next).font(ContentFont.body.weight(.medium)).textSelection(.enabled)
                                    .lineLimit(lineLimit).fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, minHeight: ControlMetrics.compactHeight, alignment: .leading)
                                nextAction(next)
                            }
                        }
                    }
                }
            } else if agenda.total == 0 && project.projectStage != .completed {
                AddAction(title: L10n.text("安排第一条待办")) { model.create(.tasks) }
            }
        }
        .lineSpacing(3).padding(ControlMetrics.panelInset)
        .background(Palette.section, in: RoundedRectangle(cornerRadius: ControlMetrics.boardRadius))
        .recallSheet(isPresented: $showingAI) {
            ProjectUpdate(workspace: model.workspace, draft: Draft(editing: project), action: .projectBrief,
                          direct: false, saveError: nil, cancel: { showingAI = false }, confirm: { answer in
                showingAI = false
                model.proposeTask(answer, project: project.id.key)
            })
        }
    }

    @ViewBuilder private func nextAction(_ next: String) -> some View {
        if let existing = agenda.pending.first(where: { $0.title == next }) {
            IconButton("ArrowRight", L10n.text("查看待办"), size: 14, box: .compact) { model.open(existing) }
        } else if agenda.groups[.completed]?.contains(where: { $0.title == next }) == true {
            Text(L10n.text("已完成")).foregroundStyle(Palette.muted).fixedSize()
        } else {
            IconButton("Plus", L10n.text("将下一步转为待办"), size: 14, box: .compact) {
                model.proposeTask(next, project: project.id.key)
            }
        }
    }
}
