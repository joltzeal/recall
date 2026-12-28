import SwiftUI
import RecallContracts

struct ProgressEditor: View {
    let model: Workbench
    let record: WorkspaceRecord
    @State private var last: String
    @State private var next: String
    @State private var busy = false
    @State private var failure: String?
    @FocusState private var editingLast: Bool

    init(model: Workbench, record: WorkspaceRecord) {
        self.model = model
        self.record = record
        _last = State(initialValue: record.value("last"))
        _next = State(initialValue: record.value("next"))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Glyph.mark(record.glyph, 16)
                Text(record.title).font(ContentFont.title).lineLimit(1).recallHelp(record.title)
                Spacer()
                if failure != nil {
                    RecallButton(L10n.text("复制草稿")) { model.copy(L10n.text("做到哪了\n") + last + L10n.text("\n下一步\n") + next) }
                        .buttonStyle(FlatButton())
                }
                RecallSubmitButton(title: L10n.text("记录进度"), action: save)
                    .fixedSize()
                    .disabled(unchanged)
                IconButton("X", L10n.text("关闭")) { model.sheet = nil }.recallShortcut(.cancel)
            }.panelHeader()
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.text("做到哪了")).foregroundStyle(Palette.nav)
                RecallTextField(L10n.text("记录这次完成的工作"), text: $last, axis: .vertical)
                    .lineLimit(2...5).focused($editingLast)
                Palette.divider.frame(height: 1)
                Text(L10n.text("下一步")).foregroundStyle(Palette.nav)
                RecallTextField(L10n.text("下次从哪里继续？"), text: $next, axis: .vertical).lineLimit(2...4)
                if let failure {
                    Text(failure).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(ContentFont.record)
            .padding(ControlMetrics.panelInset)
        }.frame(width: 540).disabled(busy).task { editingLast = true }
    }

    private var unchanged: Bool { last == record.value("last") && next == record.value("next") }

    private func save() {
        guard !busy, !unchanged else { return }
        busy = true
        var draft = Draft(editing: record)
        draft.values["last"] = last
        draft.values["next"] = next
        Task {
            do {
                model.didSave(try await model.workspace.save(draft))
            } catch {
                failure = error.localizedDescription
                busy = false
                if error as? WorkspaceError == .conflict { model.refresh() }
            }
        }
    }
}
