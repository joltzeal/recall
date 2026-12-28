import SwiftUI
import RecallContracts

struct DashboardHeading: View {
    let symbol: String
    let title: String
    var compact = false

    var body: some View {
        HStack(spacing: ControlMetrics.inset) {
            Glyph.mark(symbol)
            Text(verbatim: title).font(compact ? ContentFont.heading : ContentFont.title).lineLimit(1)
        }
    }
}

private struct EntryDraft: Identifiable {
    let id: UUID
    var title: String
    var date: Date?
    let editing: Bool
}

private struct EntryEditor: View {
    let tools: DashboardTools
    @State var draft: EntryDraft
    @State private var deleting = false
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var countdown: Bool { draft.date != nil }
    private var name: String { countdown ? L10n.text("倒数日") : L10n.text("习惯") }
    private var valid: Bool { !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        RecallPopover(symbol: countdown ? "calendar" : "checkmark.circle",
                      title: (draft.editing ? L10n.text("编辑") : L10n.text("添加")) + name) {
            IconButton("X", L10n.text("取消"), size: 13, box: .compact) { dismiss() }
        } content: {
            RecallTextField(countdown ? L10n.text("事件名称") : L10n.text("习惯名称"), text: $draft.title)
                .focused($focused).onSubmit { save() }
            if let date = Binding($draft.date) {
                RecallCalendar(title: L10n.text("目标日期"), selection: date)
            }
            if let failure = tools.failure {
                Text(failure).foregroundStyle(Palette.warning)
            }
            HStack {
                if draft.editing {
                    RecallButton(L10n.text("删除…"), role: .destructive) { deleting = true }
                        .foregroundStyle(Palette.warning)
                }
                Spacer()
                RecallButton(L10n.text("取消")) { dismiss() }.buttonStyle(Pill())
                RecallButton(L10n.text("保存")) { save() }.buttonStyle(PrimaryButton()).disabled(!valid)
            }
        }
        .onAppear { focused = true }
        .recallConfirmation(L10n.text("删除这项%@？", name), isPresented: $deleting) {
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(L10n.text("删除"), role: .destructive) {
                if countdown { tools.removeCountdown(draft.id) }
                else { tools.removeHabit(draft.id) }
                if tools.failure == nil { dismiss() }
            }
        } message: {
            Text(countdown ? L10n.text("删除后无法恢复。") : L10n.text("该习惯的打卡记录也会删除。"))
        }
    }

    private func save() {
        guard valid, !isComposingText() else { return }
        if let date = draft.date {
            tools.save(Countdown(id: draft.id, title: draft.title, day: LocalDay.key(date)))
        } else {
            tools.saveHabit(id: draft.id, title: draft.title)
        }
        if tools.failure == nil { dismiss() }
    }
}

struct DashboardCountdowns: View {
    let tools: DashboardTools
    let today: String
    let tall: Bool
    @State private var draft: EntryDraft?

    var body: some View {
        let items = tools.countdowns(on: today)
        VStack(spacing: ControlMetrics.popoverInset) {
            HStack {
                DashboardHeading(symbol: "calendar", title: L10n.text("倒数日"))
                Spacer()
                IconButton("Plus", L10n.text("添加倒数日"), size: 14, action: add)
            }
            if items.isEmpty {
                AddAction(title: L10n.text("添加倒数日"), action: add).frame(maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    LazyVStack(spacing: ControlMetrics.inset) {
                        ForEach(items) { item in
                            entry(item, first: items.first?.id == item.id)
                        }
                    }
                }
                .dashboardScrollEdge()
            }
        }
        .padding(DashboardTheme.inset)
        .recallPopover(item: $draft) { EntryEditor(tools: tools, draft: $0) }
    }

    private func add() {
        draft = EntryDraft(id: UUID(), title: "", date: .now, editing: false)
    }

    private func entry(_ item: Countdown, first: Bool) -> some View {
        let days = item.distance(from: today) ?? 0
        let expanded = first && tall
        let details = expanded ? AnyLayout(VStackLayout(alignment: .leading, spacing: ControlMetrics.inset))
                               : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
        let color = days < 0 ? Palette.muted : days == 0 ? DashboardTheme.mint : DashboardTheme.rose
        return RecallButton {
            draft = EntryDraft(id: item.id, title: item.title, date: LocalDay.date(item.day), editing: true)
        } label: {
            VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                HStack {
                    Text(verbatim: item.title).font(first ? ContentFont.title : ContentFont.record)
                    Spacer(minLength: 0)
                    Glyph("Pencil", 12).foregroundStyle(Palette.muted)
                }
                details {
                    Text(item.day).font(ContentFont.codeCaption).foregroundStyle(Palette.muted)
                    if !expanded { Spacer(minLength: 0) }
                    if days == 0 {
                        Text(L10n.text("今天")).font(expanded ? ContentFont.display : ContentFont.panelTitle).foregroundStyle(color)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(days < 0 ? L10n.text("已过") : L10n.text("还有")).font(ContentFont.small)
                            Text(String(abs(days)))
                                .font(expanded ? DashboardTheme.countdownNumber : first ? DashboardTheme.number : ContentFont.panelTitle)
                            Text(L10n.text("天")).font(ContentFont.small)
                        }.foregroundStyle(color).minimumScaleFactor(0.75)
                    }
                }
                if first && days > 0 {
                    // The strip shows the next 30 calendar days.
                    HStack(spacing: 3) {
                        ForEach(0..<30, id: \.self) { day in
                            Capsule().fill(day < days ? color : Palette.selected)
                        }
                    }.frame(height: ControlMetrics.inset).recallHelp(L10n.text("未来 30 天 · 每格代表一天"))
                }
            }
            .lineLimit(1).padding(ControlMetrics.fieldInset)
            .background(Palette.section, in: RoundedRectangle(cornerRadius: ControlMetrics.dropdownRadius))
        }
        .buttonStyle(FlatButton(.fitted)).recallHelp(L10n.text("编辑倒数日 · ") + item.title)
    }
}

struct DashboardHabits: View {
    let tools: DashboardTools
    let today: String
    let tall: Bool
    @State private var draft: EntryDraft?

    var body: some View {
        let habits = tools.habits
        let days = Habit.recentDays(ending: today, count: tall ? 14 : 7)
        VStack(spacing: ControlMetrics.popoverInset) {
            HStack {
                DashboardHeading(symbol: "checkmark.circle", title: L10n.text("打卡"))
                Spacer(minLength: 0)
                if !habits.isEmpty {
                    Text(L10n.text("今日 %@/%@", "\(habits.count { $0.days.contains(today) })", "\(habits.count)"))
                        .font(ContentFont.caption).foregroundStyle(Palette.muted).monospacedDigit()
                }
                IconButton("Plus", L10n.text("添加习惯"), size: 14, action: add)
            }
            if habits.isEmpty {
                AddAction(title: L10n.text("添加习惯"), action: add)
                HStack(spacing: ControlMetrics.labelSpacing) {
                    ForEach([L10n.text("阅读"), L10n.text("运动"), L10n.text("早睡")], id: \.self) { name in
                        RecallButton(name) { tools.saveHabit(id: UUID(), title: name) }
                            .buttonStyle(Pill(compact: true)).recallHelp(L10n.text("添加习惯 · ") + name)
                    }
                }
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: tall ? DashboardTheme.inset : ControlMetrics.inset) {
                        ForEach(Array(habits.enumerated()), id: \.element.id) { index, habit in
                            row(habit, days: days, color: DashboardTheme.series[index % DashboardTheme.series.count])
                        }
                    }
                }
                .dashboardScrollEdge()
            }
        }
        .padding(DashboardTheme.inset)
        .recallPopover(item: $draft) { EntryEditor(tools: tools, draft: $0) }
    }

    private func add() {
        draft = EntryDraft(id: UUID(), title: "", editing: false)
    }

    private func row(_ habit: Habit, days: [String], color: ThemeColor) -> some View {
        let done = habit.days.contains(today)
        return VStack(spacing: ControlMetrics.labelSpacing) {
            HStack(spacing: ControlMetrics.labelSpacing) {
                RecallCheckbox(L10n.text("%@今日打卡", habit.title), isOn: Binding(
                    get: { done }, set: { tools.check(habit.id, on: today, done: $0) }
                ), showsLabel: false)
                RecallButton {
                    draft = EntryDraft(id: habit.id, title: habit.title, editing: true)
                } label: {
                    HStack {
                        Text(verbatim: habit.title).lineLimit(1)
                        Glyph("Pencil", 11).foregroundStyle(Palette.dim)
                    }
                }.buttonStyle(FlatButton(.fitted)).recallHelp(L10n.text("编辑习惯 · ") + habit.title)
                Spacer(minLength: 0)
                Text(L10n.text("连续 %@ 天", "\(habit.streak(on: today))")).font(ContentFont.small)
                    .foregroundStyle(done ? color : Palette.muted).fixedSize()
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(days, id: \.self) { day in
                    let checked = habit.days.contains(day)
                    let label = day + (checked ? L10n.text(" 已打卡，点击撤销") : L10n.text(" 点击打卡"))
                    RecallButton {
                        tools.check(habit.id, on: day, done: !checked)
                    } label: {
                        Text(day == today ? L10n.text("今") : String(day.suffix(2)))
                            .font(ContentFont.small).monospacedDigit()
                            .foregroundStyle(checked ? Palette.glassSelectedInk : Palette.secondary)
                            .frame(maxWidth: .infinity, minHeight: tall ? ControlMetrics.height : ControlMetrics.compactHeight)
                            .background(checked ? color : Palette.action, in: RoundedRectangle(cornerRadius: ControlMetrics.radius))
                            .overlay {
                                if day == today {
                                    RoundedRectangle(cornerRadius: ControlMetrics.radius).strokeBorder(color)
                                }
                            }
                    }
                    .buttonStyle(FlatButton(.fitted)).accessibilityLabel(label).recallHelp(label)
                    .recallAnimation(Motion.selection, value: checked)
                }
            }
        }
    }
}

struct DashboardSticky: View {
    let tools: DashboardTools
    @State private var deleting = false
    @State private var focused = false

    var body: some View {
        let notes = tools.notes
        let index = notes.firstIndex { $0.id == tools.selectedNote } ?? 0
        if let note = notes.indices.contains(index) ? notes[index] : nil {
            let text = tools.noteText(note.id)
            VStack(spacing: ControlMetrics.inset) {
                HStack {
                    DashboardHeading(symbol: "note.text", title: L10n.text("便利贴"))
                    Spacer(minLength: 0)
                    IconButton("trash", L10n.text("删除这张便利贴"), size: 14) { deleting = true }
                        .disabled(notes.count == 1 && note.text.isEmpty)
                    IconButton("Plus", L10n.text("添加便利贴"), size: 14) {
                        tools.addNote()
                        focused = true
                    }
                }
                RecallTextArea(title: L10n.text("便利贴内容"), text: Binding(
                    get: { tools.noteText(note.id) },
                    set: { tools.writeNote(note.id, text: $0) }
                ), noteFocus: $focused)
                .id(note.id)
                .overlay(alignment: .topLeading) {
                    if text.isEmpty && !focused {
                        Text(L10n.text("写下想法…")).foregroundStyle(Palette.muted)
                            .padding(.horizontal, DashboardTheme.inset).padding(.vertical, ControlMetrics.fieldVertical)
                            .allowsHitTesting(false)
                    }
                }
                HStack(spacing: ControlMetrics.labelSpacing) {
                    if tools.failure != nil {
                        Text(L10n.text("未保存，请复制内容")).font(ContentFont.small).foregroundStyle(Palette.warning)
                    } else {
                        Text(L10n.text("%@ 字", "\(text.count)")).font(ContentFont.small).foregroundStyle(Palette.muted)
                    }
                    Spacer()
                    IconButton("chevron.left", L10n.text("上一张"), size: 12, box: .compact) {
                        tools.selectNote(notes[index - 1].id)
                    }.disabled(index == 0)
                    Text("\(index + 1) / \(notes.count)").font(ContentFont.codeCaption).foregroundStyle(Palette.secondary)
                    IconButton("chevron.right", L10n.text("下一张"), size: 12, box: .compact) {
                        tools.selectNote(notes[index + 1].id)
                    }.disabled(index + 1 == notes.count)
                }
            }
            .padding(DashboardTheme.inset)
            .recallConfirmation(L10n.text("删除这张便利贴？"), isPresented: $deleting) {
                RecallButton(L10n.text("取消"), role: .cancel) {}
                RecallButton(L10n.text("删除"), role: .destructive) {
                    tools.removeNote(note.id)
                }
            } message: { Text(L10n.text("删除后无法恢复。")) }
        }
    }
}
