import SwiftUI
import RecallContracts

struct MoveToTrashButton: View {
    let model: Workbench
    let row: WorkspaceRecord

    var body: some View {
        if model.workspace[row.id.feature]?.writer?.trash != nil {
            RecallButton(L10n.text("移到废纸篓"), systemImage: "trash", role: .destructive) { model.moveToTrash([row]) }
        }
    }
}

struct TrashView: View {
    let model: Workbench
    @State private var entries = [TrashEntry]()
    @State private var loading = true
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Glyph("trash")
                Text(L10n.text("废纸篓")).font(ContentFont.title)
                Spacer()
                IconButton("X", L10n.text("关闭")) { model.sheet = nil }.recallShortcut(.cancel)
            }.panelHeader()
            if loading {
                RecallLoading(L10n.text("正在读取废纸篓"), delayed: true).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entries.isEmpty && failure == nil {
                EmptyState("trash", L10n.text("废纸篓是空的"), hint: L10n.text("移到废纸篓的记录可以在这里恢复。"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(entries) { entry in
                            HStack(spacing: 10) {
                                let owner = model.workspace[entry.id.feature]
                                Glyph(owner?.glyph ?? "doc").foregroundStyle(Palette.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: entry.title).lineLimit(1).recallHelp(entry.title)
                                    Text((owner?.label ?? "") + " · " + entry.deletedAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(ContentFont.caption).foregroundStyle(Palette.muted)
                                }
                                Spacer()
                                RecallButton(L10n.text("恢复")) { restore(entry) }.buttonStyle(Pill()).fixedSize()
                            }.padding(.vertical, 5)
                        }
                    }.padding(ControlMetrics.panelInset)
                }
            }
            if let failure {
                HStack {
                    Text(failure).foregroundStyle(Palette.warning)
                    Spacer()
                    RecallButton(L10n.text("刷新")) { Task { await load() } }.buttonStyle(FlatButton())
                }.padding(ControlMetrics.panelInset)
            }
        }
        .disabled(model.busy)
        .frame(width: 540, height: 400)
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            entries = try await model.workspace.trashContents()
            failure = nil
        } catch {
            failure = L10n.text("暂时无法读取废纸篓。")
        }
    }

    private func restore(_ entry: TrashEntry) {
        guard !model.busy else { return }
        model.busy = true
        Task {
            defer { model.busy = false }
            do {
                try await model.restore([entry])
                entries.removeAll { $0.id == entry.id }
                failure = nil
            } catch {
                failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("恢复失败，请重试。")
            }
        }
    }
}
