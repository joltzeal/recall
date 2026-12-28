import AppKit
import SwiftUI
import RecallContracts

/// Counts and edits cover only the matching members of the current selection.
struct CollectionTagSelection {
    let rows: [WorkspaceRecord]
    let names: [String]
    let counts: [String: Int]

    init(_ rows: [WorkspaceRecord]) {
        self.rows = rows
        var names = [String]()
        var counts = [String: Int]()
        for row in rows {
            for tag in row.collectionTags {
                let key = tag.lowercased()
                if counts[key] == nil { names.append(tag) }
                counts[key, default: 0] += 1
            }
        }
        self.names = names
        self.counts = counts
    }

    func drafts(input: String, removing: Set<String>) -> [Draft] {
        let additions = NoteTags.parse(input)
        let added = Set(additions.map { $0.lowercased() })
        let removed = removing.subtracting(added)
        return CollectionChange.editTags(add: additions, remove: removed).drafts(rows)
    }
}

/// Both strips use ContentFont.caption. Measure only the visible prefix, even for large selections.
enum CollectionStrip {
    static func labelWidth(_ text: String) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: ContentFont.captionMeasurement]).width) + 1
    }

    static let gap: CGFloat = 4
    static let disclosureWidth: CGFloat = 20

    static func visibleTags(_ names: [String], width: CGFloat) -> ArraySlice<String> {
        let available = width - disclosureWidth
        var used: CGFloat = 0
        var visible = 0
        for name in names {
            used += ControlMetrics.chipInset + labelWidth(name) + ControlMetrics.chipRemoveWidth + gap
            if used > available { break }
            let remaining = names.count - visible - 1
            let counter = remaining == 0 ? 0 : labelWidth("+\(remaining)") + 2 * gap
            if used + counter > available { break }
            visible += 1
        }
        return names.prefix(visible)
    }
}

struct CollectionTagEditor: View {
    let model: Workbench
    let selection: CollectionTagSelection
    var limitHeight = false
    var filter: ((String) -> Void)?
    @State private var expanded = false
    @State private var input = ""
    @State private var saving = false
    @State private var failure: String?
    @FocusState private var focused: Bool

    private var placeholder: String {
        selection.rows.count == 1 ? L10n.text("添加标签") : L10n.text("给 %@ 项添加标签", "\(selection.rows.count)")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if expanded || selection.names.isEmpty {
                HStack(spacing: 4) {
                    RecallTagField(title: placeholder, text: $input, size: .inline).focused($focused)
                        .recallHelp(L10n.text("回车添加，多个标签用空格或逗号分隔"))
                        .onSubmit { save() }
                        .onExitCommand {
                            input = ""
                            collapse()
                        }
                    if saving { RecallLoading(L10n.text("正在保存标签")).controlSize(.mini) }
                    if expanded {
                        IconButton("chevron.up", L10n.text("收起标签"), size: 11, box: .inline, action: collapse)
                    }
                }
                if expanded && !selection.names.isEmpty {
                    if limitHeight {
                        ViewThatFits(in: .vertical) {
                            allTags.fixedSize(horizontal: false, vertical: true)
                            ScrollView { allTags }
                        }
                        .frame(maxHeight: 144, alignment: .top)
                    } else {
                        allTags
                    }
                }
            } else {
                GeometryReader { bounds in
                    summary(width: bounds.size.width)
                }
                .frame(height: ControlMetrics.compactHeight)
            }
            if let failure { Text(failure).foregroundStyle(Palette.warning) }
        }
        .font(ContentFont.caption)
        .onChange(of: expanded) { _, open in focused = open }
        .recallAnimation(Motion.hover, value: expanded)
    }

    private func summary(width: CGFloat) -> some View {
        let names = selection.names
        let visible = CollectionStrip.visibleTags(names, width: width)
        let clipped = visible.isEmpty ? names.first : nil
        let remaining = names.count - visible.count - (clipped == nil ? 0 : 1)
        return HStack(spacing: CollectionStrip.gap) {
            ForEach(visible, id: \.self) { tag in
                chip(tag, compact: true).fixedSize()
            }
            RecallButton { expanded = true } label: {
                HStack(spacing: CollectionStrip.gap) {
                    if let clipped {
                        RecallTagChip(title: clipped)
                    }
                    if remaining > 0 {
                        Text("+\(remaining)").fixedSize()
                    }
                    Spacer(minLength: 0)
                    DisclosureGlyph(open: true).frame(width: CollectionStrip.disclosureWidth)
                }
                .foregroundStyle(Palette.secondary)
                .frame(maxWidth: .infinity, minHeight: ControlMetrics.compactHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(FlatButton(.inline))
            .accessibilityLabel(L10n.text("展开全部 %@ 个标签", "\(names.count)"))
            .recallHelp(L10n.text("展开并编辑全部标签"))
        }
    }

    private var allTags: some View {
        Flow(spacing: CollectionStrip.gap, vertical: 2) {
            ForEach(selection.names, id: \.self) { tag in
                chip(tag, compact: false)
            }
        }
    }

    private func chip(_ tag: String, compact: Bool) -> some View {
        let count = selection.counts[tag.lowercased()] ?? 0
        let total = selection.rows.count
        let open: (() -> Void)?
        if let filter { open = { filter(tag) } }
        else { open = compact ? { expanded = true } : nil }
        return RecallTagChip(title: tag, note: !compact && count < total ? "\(count)/\(total)" : nil,
                             openTitle: (filter == nil ? L10n.text("展开标签 ") : L10n.text("按标签筛选 ")) + tag, open: open,
                             removeTitle: L10n.text("从 %@ 项移除「%@」", "\(count)", "\(tag)"), canRemove: !saving) {
            save(removing: tag)
        }
    }

    private func collapse() {
        focused = false
        expanded = false
    }

    private func save(removing tag: String? = nil) {
        guard !saving, !model.busy else { return }
        let submitted = input
        let removing: Set<String> = tag.map { [$0.lowercased()] } ?? []
        let drafts = selection.drafts(input: tag == nil ? submitted : "", removing: removing)
        failure = nil
        guard !drafts.isEmpty else {
            if tag == nil { input = "" }
            return
        }
        if tag == nil { expanded = true }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await model.applyCollectionEdits(drafts)
                if tag == nil && input == submitted { input = "" }
            } catch {
                failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("标签保存失败，请重试。")
            }
        }
    }
}
