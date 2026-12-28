import SwiftUI
import RecallContracts

/// Browse the matching members without moving the library's scroll position.
struct CollectionStackBrowser: View {
    @Environment(\.recallShortcuts) private var shortcuts
    let model: Workbench
    let group: CollectionGroup
    let close: () -> Void

    @State private var cursor: RecordID?
    @State private var selected = Set<RecordID>()
    @State private var anchor: RecordID?
    @FocusState private var focused: Bool

    private var index: Int { group.members.firstIndex { $0.id == cursor } ?? 0 }

    var body: some View {
        let position = index
        let current = group.members[position]
        let rows = selected.isEmpty ? [current] : group.members.filter { selected.contains($0.id) }
        let selection = CollectionTagSelection(rows)
        VStack(spacing: 10) {
            HStack(spacing: 6) {
                RecallButton(action: close) {
                    RecallLabel(L10n.text("返回"), symbol: "chevron.left", size: 11)
                }
                .buttonStyle(FlatButton()).recallHelp(L10n.text("收起堆叠"), shortcut: shortcuts[.cancel].hint)
                .recallShortcut(.cancel, enabled: focused)
                Text(verbatim: group.title).font(ContentFont.heading).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if rows.count > 1 {
                    Text(L10n.text("已选 %@ 项", "\(rows.count)")).foregroundStyle(Palette.focus)
                } else if group.partial {
                    Text(group.countLabel).foregroundStyle(Palette.muted)
                }
                Text("\(position + 1) / \(group.members.count)").monospacedDigit().fixedSize()
                IconButton("chevron.left", L10n.text("上一项"), size: 13, shortcut: "←") { move(-1) }
                IconButton("chevron.right", L10n.text("下一项"), size: 13, shortcut: "→") { move(1) }
                IconButton("arrow.up.left.and.arrow.down.right", L10n.text("预览堆叠"), size: 14, shortcut: L10n.text("空格")) {
                    preview(current)
                }
            }.font(ContentFont.caption)
            strip(current, rows: rows)
            CollectionViewerPreview(model: model, row: current, selection: selection, ready: {})
                .id(current.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.canvas)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .modifier(CollectionCommands(model: model, row: current, rows: rows, canMerge: false))
            if current.collectionKind.usesReader {
                HStack {
                    CollectionTime(row: current)
                    Spacer()
                    CollectionDetailToolbar(model: model, row: current).id(current.id)
                }.font(ContentFont.caption)
            } else {
                HStack {
                    Text(verbatim: current.displayCollectionTitle)
                        .font(ContentFont.caption).foregroundStyle(Palette.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .recallHelp(current.displayCollectionTitle)
                    Spacer()
                    CollectionTime(row: current)
                }
                CollectionItemEditor(model: model, row: current, selection: selection, limitTagHeight: true)
                    .id(current.id)
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 12)
        .background {
            Color.clear.frame(width: 1, height: 1).focusable().focusEffectDisabled().focused($focused)
                .onAppear { focused = true }
        }
        .onKeyPress(.escape) {
            guard focused else { return .ignored }
            close()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard focused else { return .ignored }
            move(-1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard focused else { return .ignored }
            move(1)
            return .handled
        }
        .onKeyPress(.space) {
            guard focused else { return .ignored }
            preview(current)
            return .handled
        }
        .onKeyPress("a", phases: .down) { key in
            guard focused, key.modifiers.contains(.command) else { return .ignored }
            selected = Set(group.members.map(\.id))
            return .handled
        }
        .onKeyPress(.delete, phases: .down) { key in
            guard focused else { return .ignored }
            if key.modifiers.isEmpty, let folder = model.activeSmartFolder {
                model.removeFromSmartFolder(Set(rows.map(\.id.key)), folder: folder)
                return .handled
            }
            guard key.modifiers.contains(.command) else { return .ignored }
            model.moveToTrash(rows)
            return .handled
        }
        .onChange(of: group.members.map(\.id)) { _, ids in
            selected.formIntersection(ids)
            if let cursor, !ids.contains(cursor) { self.cursor = nil; selected.removeAll() }
        }
    }

    private func strip(_ current: WorkspaceRecord, rows: [WorkspaceRecord]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 7) {
                    ForEach(group.members) { row in
                        let active = selected.isEmpty ? row.id == current.id : selected.contains(row.id)
                        RecallButton { select(row.id) } label: {
                            CollectionCover(model: model, row: row)
                                .frame(width: 68, height: 50)
                                .clipShape(RoundedRectangle(cornerRadius: 7))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 7)
                                        .strokeBorder(active ? Palette.focus : Palette.outline, lineWidth: active ? 2 : 1)
                                }
                                .opacity(active ? 1 : 0.75)
                        }
                        .buttonStyle(FlatButton(.fitted))
                        .recallHelp(row.displayCollectionTitle).accessibilityLabel(row.displayCollectionTitle)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .highPriorityGesture(TapGesture().modifiers(.command).onEnded { toggle(row.id, current: current.id) })
                        .highPriorityGesture(TapGesture().modifiers(.shift).onEnded { extend(to: row.id, current: current.id) })
                        .simultaneousGesture(TapGesture(count: 2).onEnded { preview(row) })
                        .modifier(CollectionCommands(model: model, row: row, rows: active ? rows : [row], canMerge: false,
                                                     showsButton: false))
                        .id(row.id)
                    }
                }
            }
            .frame(height: 54)
            .onChange(of: current.id) { _, id in proxy.scrollTo(id, anchor: .center) }
        }
    }

    private func preview(_ row: WorkspaceRecord) {
        model.collectionPanel = .viewer(group.members, row.id)
    }

    private func move(_ offset: Int) {
        let count = group.members.count
        select(group.members[(index + offset + count) % count].id)
    }

    private func select(_ id: RecordID) {
        focused = true
        anchor = id
        cursor = id
        selected.removeAll()
    }

    private func toggle(_ id: RecordID, current: RecordID) {
        focused = true
        if selected.isEmpty { selected.insert(current) }
        if selected.insert(id).inserted {
            cursor = id
        } else if selected.count > 1 {
            selected.remove(id)
            if current == id { cursor = group.members.first { selected.contains($0.id) }?.id }
        }
        anchor = cursor
    }

    private func extend(to id: RecordID, current: RecordID) {
        focused = true
        if anchor == nil { anchor = current }
        guard let start = group.members.firstIndex(where: { $0.id == anchor }),
              let end = group.members.firstIndex(where: { $0.id == id }) else { return }
        selected = Set(group.members[min(start, end)...max(start, end)].map(\.id))
        cursor = id
    }
}
