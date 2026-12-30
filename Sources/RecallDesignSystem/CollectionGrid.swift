import AppKit
import SwiftUI
import RecallContracts

struct CollectionCardDrag {
    let space: UUID
    let track: (CGPoint, RecallDragArea.Event) -> Void
}

struct CollectionCardFrames: PreferenceKey {
    static let defaultValue = [RecordID: CGRect]()
    static func reduce(value: inout [RecordID: CGRect], nextValue: () -> [RecordID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension CollectionLayout {
    func columns(availableWidth: CGFloat, cardSize: CollectionCardSize = .standard) -> (count: Int, width: CGFloat) {
        let width = max(1, availableWidth)
        let gap = ControlMetrics.collectionCardGap
        let fit = (width + gap) / (cardSize.minimum + gap)
        let count = self == .list ? 1 : max(1, Int(fit))
        return (count, (width - CGFloat(count - 1) * gap) / CGFloat(count))
    }
}

enum ShelfTarget: Hashable {
    case path(String)
    case album(String)
    case draft
    case parent
}

struct ShelfFrames: PreferenceKey {
    static let defaultValue = [ShelfTarget: CGRect]()
    static func reduce(value: inout Value, nextValue: () -> Value) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private extension CollectionGroup {
    var shelfKey: ShelfTarget {
        if let folder { return .path(folder) }
        return .album(stackID ?? cover.id.key.uuidString)
    }
}

struct CollectionGrid: View {
    static let pageSize = 24

    private struct Scope: Hashable {
        let filters: CollectionFilters
        let query: String
        let smartFolder: String?
        let sort: CollectionSort
    }

    let model: Workbench
    let groups: [CollectionGroup]
    let layout: CollectionLayout
    let inset: CGFloat
    var folderParent: String? = ""
    var cardSize: CollectionCardSize = .standard
    var sort: CollectionSort = .added
    @State private var limit: Int?
    @State private var library = UUID()
    @State private var cardFrames = [RecordID: CGRect]()
    private struct LiftedCard {
        let group: CollectionGroup
        let frame: CGRect
        let grip: UnitPoint
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var moving: LiftedCard?
    @State private var target: RecordID?
    @State private var foldersExpanded = false
    @State private var shelfBottom: CGFloat = 0
    @State private var shelfFrames = ShelfFrames.Value()
    @State private var shelfTarget: ShelfTarget?
    @State private var draftMembers: [WorkspaceRecord]?
    @State private var folderPhase = CollectionFolderDraft.Phase.idle
    @State private var folderName = ""
    @State private var selected = Set<RecordID>()
    @State private var anchor: RecordID?
    @State private var box: CGRect?
    @State private var base = Set<RecordID>()
    @State private var openStack: String?
    @FocusState private var focused: Bool

    var body: some View {
        let scope = Scope(filters: model.route.collectionFilters, query: model.route.collectionQuery,
                          smartFolder: model.route.smartFolderID, sort: sort)
        let folders = groups.filter { isOnShelf($0) }
        let cards = groups.filter { !isOnShelf($0) }
        let restore = limit == nil ? model.route.scroll.flatMap { id in
            cards.firstIndex { $0.members.contains { $0.id == id } }
        } : nil
        let count = min(cards.count, limit ?? Self.pageSize * (1 + (restore ?? 0) / Self.pageSize))
        let hasMore = count < cards.count
        let ids = cards.map(\.id)
        let chosen = selected.isEmpty ? [] : cards.filter { selected.contains($0.id) }
        let rows = chosen.flatMap(\.members)
        let stack = openStack.flatMap { id in groups.first { $0.stackID == id } }
        ZStack {
            GeometryReader { viewport in
                ScrollViewReader { proxy in
                    ScrollView {
                        let available = viewport.size.width - 2 * inset
                        VStack(alignment: .leading, spacing: 0) {
                            if folderParent != nil {
                                shelf(folders, cardCount: cards.count, chosen: rows, available: available)
                                    .onGeometryChange(for: CGFloat.self) { [library] proxy in
                                        proxy.frame(in: .named(library)).maxY
                                    } action: { shelfBottom = $0 }
                            }
                            columns(cards.prefix(count), chosen: rows, availableWidth: available)
                        }
                            .padding(.horizontal, inset).padding(.vertical, 5).padding(.bottom, 20)
                            .coordinateSpace(name: library)
                            .onPreferenceChange(CollectionCardFrames.self) { cardFrames = $0 }
                            .onPreferenceChange(ShelfFrames.self) { shelfFrames = $0 }
                            .overlay {
                                CollectionMarquee(frames: cardFrames, top: folderParent == nil ? 0 : shelfBottom) { area, extending in
                                    updateSelection(area, extending: extending, frames: cardFrames, ids: ids)
                                }
                            }
                            .overlay(alignment: .topLeading) {
                                if let box {
                                    Rectangle().fill(Palette.focus.opacity(0.12))
                                        .overlay(Rectangle().stroke(Palette.focus))
                                        .frame(width: box.width, height: box.height)
                                        .offset(x: box.minX, y: box.minY).allowsHitTesting(false)
                                }
                            }
                            .overlay(alignment: .topLeading) {
                                if let moving {
                                    liftedCard(moving, overFolder: shelfTarget != nil)
                                }
                            }
                            .recallAnimation(Motion.press, value: moving?.group.id)
                            .onGeometryChange(for: Int.self) { geometry in
                                let bottom = geometry.frame(in: .scrollView).maxY
                                let height = geometry.bounds(of: .scrollView)?.height ?? 0
                                return hasMore && height > 0 && bottom <= height + ControlMetrics.collectionCardGap ? count : 0
                            } action: { boundary in
                                guard boundary > 0, boundary == count else { return }
                                limit = boundary + Self.pageSize
                            }
                    }
                    .id(scope)
                    .onAppear {
                        if let restore {
                            limit = count
                            proxy.scrollTo(cards[restore].id, anchor: .center)
                        }
                    }
                }
            }
            .opacity(stack == nil ? 1 : 0)
            .allowsHitTesting(stack == nil)
            .accessibilityHidden(stack != nil)
            .background {
                Color.clear.frame(width: 1, height: 1).focusable().focusEffectDisabled().focused($focused)
                    .onAppear { focused = true }
            }
            .onKeyPress(.space) {
                guard focused, !rows.isEmpty else { return .ignored }
                preview(rows)
                return .handled
            }
            .onKeyPress(.escape) {
                guard focused else { return .ignored }
                selected.removeAll()
                return .handled
            }
            .onKeyPress("a", phases: .down) { key in
                guard focused, key.modifiers.contains(.command) else { return .ignored }
                selected = Set(ids)
                return .handled
            }
            .onKeyPress(.delete, phases: .down) { key in
                guard focused, !rows.isEmpty else { return .ignored }
                if key.modifiers.isEmpty, let folder = model.activeSmartFolder {
                    model.removeFromSmartFolder(Set(rows.map(\.id.key)), folder: folder)
                    return .handled
                }
                guard key.modifiers.contains(.command) else { return .ignored }
                model.moveToTrash(rows)
                return .handled
            }
            if let stack {
                CollectionStackBrowser(model: model, group: stack) { openStack = nil }
                    .id(stack.stackID)
                    .transition(.opacity)
            }
        }
        .recallAnimation(Motion.hover, value: openStack)
        .onChange(of: stack?.stackID) { _, id in
            if id == nil { openStack = nil; focused = true }
        }
        .onChange(of: ids) { selected.formIntersection(ids) }
        .onChange(of: scope) {
            limit = Self.pageSize
            library = UUID()
            moving = nil
            target = nil
            shelfTarget = nil
            foldersExpanded = false
            clearDraft()
            clearSelection()
        }
    }

    private func clearSelection() {
        openStack = nil
        selected.removeAll()
        anchor = nil
    }

    private func updateSelection(_ area: CGRect?, extending: Bool, frames: [RecordID: CGRect], ids: [RecordID]) {
        guard let area else { box = nil; base.removeAll(); return }
        if box == nil {
            focused = true
            base = extending ? selected : []
        }
        box = area
        let hits = frames.compactMap { area.intersects($0.value) ? $0.key : nil }
        selected = base.union(hits).intersection(ids)
    }

    private func columns(_ displayed: ArraySlice<CollectionGroup>, chosen: [WorkspaceRecord],
                         availableWidth: CGFloat) -> some View {
        let chosenTags = chosen.isEmpty ? nil : CollectionTagSelection(chosen)
        let gap = ControlMetrics.collectionCardGap
        let (count, size) = layout.columns(availableWidth: availableWidth, cardSize: cardSize)
        var columns = Array(repeating: [CollectionGroup](), count: count)
        var heights = Array(repeating: CGFloat.zero, count: count)
        for (index, group) in displayed.enumerated() {
            let column: Int
            if layout == .waterfall {
                column = heights.indices.min { heights[$0] < heights[$1] } ?? 0
                if !group.stacked, group.cover.hasXCard {
                    heights[column] += group.cover.postCardHeight(size)
                } else {
                    heights[column] += group.coverHeight(size)
                    let excerpt = group.cover.awaitingExcerpt || !group.cover.cardExcerpt.isEmpty
                    heights[column] += group.stacked || !excerpt ? 100 : 160
                }
                if !group.cover.value("annotation").isEmpty { heights[column] += 30 }
            } else {
                column = index % count
            }
            columns[column].append(group)
        }
        return HStack(alignment: .top, spacing: gap) {
            ForEach(columns.indices, id: \.self) { index in
                LazyVStack(spacing: gap) {
                    ForEach(columns[index]) { group in
                        card(group, size: size, chosen: chosen, tags: chosenTags)
                            .opacity(moving?.group.id == group.id ? 0.22 : 1)
                            .modifier(CollectionFolderDrop(targeted: group.id == target))
                            .background(frameReader(group.id))
                            .id(group.id)
                    }
                }.frame(width: size)
            }
        }
    }

    private func isOnShelf(_ group: CollectionGroup) -> Bool {
        group.folder != nil || (folderParent == "" && group.isImageAlbum)
    }

    private func shelfReader(_ key: ShelfTarget) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(key: ShelfFrames.self, value: [key: proxy.frame(in: .named(library))])
        }
    }

    private func frameReader(_ id: RecordID) -> some View {
        GeometryReader { proxy in
            Color.clear.preference(key: CollectionCardFrames.self, value: [id: proxy.frame(in: .named(library))])
        }
    }

    private func card(_ group: CollectionGroup, size: CGFloat, chosen: [WorkspaceRecord],
                      tags: CollectionTagSelection?) -> some View {
        let active = selected.contains(group.id)
        let selection = active ? tags : nil
        return CollectionCard(model: model, group: group, width: size, layout: layout, selected: active,
                              selection: selection ?? CollectionTagSelection(group.members),
                              activate: { activate(group, flags: $0) },
                              preview: { preview(group.members) }, browse: { openStack = group.stackID },
                              drag: CollectionCardDrag(space: library) { origin, event in
                                  track(event, origin: origin, source: group, chosen: chosen)
                              })
            .modifier(CollectionCommands(model: model, row: group.cover,
                                         rows: active ? chosen : group.members,
                                         canMerge: active && selected.count > 1,
                                         browse: group.stacked ? { openStack = group.stackID } : nil))
    }

    private func shelf(_ folders: [CollectionGroup], cardCount: Int, chosen: [WorkspaceRecord],
                       available: CGFloat) -> some View {
        let layout = CollectionFolderLayout(available: available)
        let gap = ControlMetrics.collectionCardGap
        let showTiles = !folders.isEmpty || folderPhase != .idle
        let capacity = max(1, layout.columns - 1)
        let tiles = Array(folders.prefix(foldersExpanded ? folders.count : capacity))
        return VStack(alignment: .leading, spacing: 0) {
            if let folderParent, !folderParent.isEmpty {
                RecallLabel(L10n.text("拖到这里移至上一级"), symbol: "arrow.up.left")
                    .font(ContentFont.caption)
                    .foregroundStyle(shelfTarget == .parent ? Palette.focus : Palette.muted)
                    .frame(maxWidth: .infinity, minHeight: ControlMetrics.compactHeight, alignment: .leading)
                    .background(shelfReader(.parent))
            }
            if showTiles {
                HStack(spacing: 6) {
                    sectionTitle(L10n.text("文件夹"), count: folders.count)
                    Spacer()
                    if folders.count > capacity {
                        RecallButton(foldersExpanded ? L10n.text("收起") : L10n.text("展开")) {
                            foldersExpanded.toggle()
                        }.buttonStyle(FlatButton(.compact))
                    }
                }
                .padding(.bottom, 10)
                // Measure all visible destinations in one pass, including the draft's stable outer box.
                VStack(alignment: .leading, spacing: gap) {
                    ForEach(0..<(tiles.count / layout.columns + 1), id: \.self) { index in
                        let start = index * layout.columns
                        let slice = tiles.dropFirst(start).prefix(layout.columns)
                        HStack(spacing: gap) {
                            ForEach(slice, id: \.shelfKey) { folder in
                                shelfTile(folder, width: layout.width)
                                    .background(frameReader(folder.id))
                                    .background(shelfReader(folder.shelfKey))
                            }
                            if slice.count < layout.columns {
                                CollectionFolderDraft(width: layout.width, targeted: shelfTarget == .draft,
                                                      phase: $folderPhase, name: $folderName,
                                                      save: { saveFolder(draftMembers ?? chosen) }, cancel: clearDraft)
                                    .frame(width: layout.width, height: layout.width / ControlMetrics.collectionFolderAspect)
                                    .background(shelfReader(.draft))
                            }
                        }
                    }
                }
                .padding(.bottom, 20)
            }
            if cardCount > 0 {
                HStack(spacing: 6) {
                    sectionTitle(folderParent == "" ? L10n.text("未归类收藏") : L10n.text("收藏卡片"), count: cardCount)
                    Spacer()
                    if !showTiles {
                        AddAction(title: L10n.text("新建文件夹")) { folderPhase = .naming }
                    }
                    let pending = draftMembers ?? chosen
                    if folderPhase == .naming && !pending.isEmpty {
                        Text(L10n.text("已选 %@ 项", "\(pending.count)")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    }
                }
                .padding(.bottom, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func shelfTile(_ group: CollectionGroup, width: CGFloat) -> some View {
        let targeted = shelfTarget == group.shelfKey
        if group.folder != nil {
            CollectionFolderCard(model: model, group: group, width: width, targeted: targeted)
        } else {
            CollectionAlbumCard(model: model, group: group, width: width, targeted: targeted,
                                browse: { openStack = group.stackID }, drag: CollectionCardDrag(space: library) { origin, event in
                track(event, origin: origin, source: group, chosen: group.members)
            })
            .opacity(moving?.group.id == group.id ? 0.22 : 1)
        }
    }

    private func sectionTitle(_ title: String, count: Int) -> some View {
        HStack(spacing: 7) {
            Text(verbatim: title).font(ContentFont.heading)
            Text(verbatim: String(count)).font(ContentFont.caption).monospacedDigit().foregroundStyle(Palette.muted)
        }.frame(minHeight: ControlMetrics.compactHeight)
    }

    private func clearDraft() {
        folderPhase = .idle
        draftMembers = nil
        folderName = ""
    }

    private func saveFolder(_ rows: [WorkspaceRecord]) {
        guard let folderParent, !model.busy else { return }
        do {
            let path = try CollectionFolder.newPath(parent: folderParent, name: folderName, all: model.rows)
            // A folder is a path on its members. Keep an empty destination local until the first drop.
            if rows.isEmpty {
                folderName = folderName.trimmingCharacters(in: .whitespacesAndNewlines)
                folderPhase = .awaitingDrop
                return
            }
            let drafts = CollectionChange.folder(path).drafts(rows)
            model.editCollection {
                try await model.applyCollectionEdits(drafts)
                clearDraft()
                clearSelection()
                foldersExpanded = true
                model.notice = L10n.text("已创建「%@」", "\(path)")
            }
        } catch {
            model.notice = error.localizedDescription
        }
    }

    private func activate(_ group: CollectionGroup, flags: EventModifiers = []) {
        focused = true
        if flags.contains(.shift), let anchor,
           let a = groups.firstIndex(where: { $0.id == anchor }),
           let b = groups.firstIndex(where: { $0.id == group.id }) {
            selected = Set(groups[min(a,b)...max(a,b)].compactMap { isOnShelf($0) ? nil : $0.id })
        } else {
            anchor = group.id
            if flags.contains(.command) {
                if !selected.insert(group.id).inserted { selected.remove(group.id) }
            } else {
                selected = [group.id]
            }
        }
    }

    private func preview(_ rows: [WorkspaceRecord]) {
        if let first = rows.first { model.collectionPanel = .viewer(rows, first.id) }
    }

    private func liftedCard(_ card: LiftedCard, overFolder: Bool) -> some View {
        let shadow = ControlMetrics.liftShadow
        let size = max(card.frame.width, card.frame.height)
        let scale = overFolder ? min(1, ControlMetrics.collectionFolderDragSize / size) : Motion.liftedCardScale
        return CollectionCard(model: model, group: card.group, width: card.frame.width, layout: layout,
                              selected: selected.contains(card.group.id), selection: CollectionTagSelection(card.group.members),
                              activate: { _ in }, preview: {}, browse: {})
            .compositingGroup()
            .shadow(color: .black.opacity(0.34), radius: shadow, y: shadow / 2)
            .scaleEffect(reduceMotion ? 1 : scale, anchor: card.grip)
            .opacity(target == nil && shelfTarget == nil ? 0.96 : 0.68)
            .recallAnimation(Motion.reveal, value: overFolder)
            .offset(x: card.frame.minX, y: card.frame.minY)
            .allowsHitTesting(false).accessibilityHidden(true)
            .transition(.scale(scale: 1 / Motion.liftedCardScale, anchor: card.grip).combined(with: .opacity))
    }

    // Resolve the pointer against the same document frames as marquee selection.
    private func track(_ event: RecallDragArea.Event, origin: CGPoint, source: CollectionGroup,
                       chosen: [WorkspaceRecord]) {
        switch event {
        case .cancelled:
            moving = nil
            target = nil
            shelfTarget = nil
        case .changed(let anchor, let offset), .ended(let anchor, let offset):
            let point = CGPoint(x: origin.x + anchor.x + offset.width, y: origin.y + anchor.y + offset.height)
            let zone = shelfFrames.first { $0.key != source.shelfKey && $0.value.contains(point) }?.key
            let hit = zone == nil ? cardFrames.first { $0.key != source.id && $0.value.contains(point) }?.key : nil
            if case .changed = event {
                if let frame = cardFrames[source.id], !frame.isEmpty {
                    let translated = frame.offsetBy(dx: offset.width, dy: offset.height)
                    let grip = UnitPoint(x: (point.x - translated.minX) / frame.width,
                                         y: (point.y - translated.minY) / frame.height)
                    moving = LiftedCard(group: source, frame: translated, grip: grip)
                }
                if target != hit { target = hit }
                shelfTarget = zone
                return
            }
            moving = nil
            target = nil
            shelfTarget = nil
            guard !model.busy else {
                model.notice = L10n.text("正在保存上一项操作，请稍后再拖入。")
                return
            }
            let incoming = selected.contains(source.id) && !chosen.isEmpty ? chosen : source.members
            switch zone {
            case .draft:
                draftMembers = incoming
                if folderPhase == .awaitingDrop { saveFolder(incoming) }
                else { folderPhase = .naming }
            case .parent:
                if let folderParent { model.changeCollection(incoming, .folder(CollectionFolder.parent(of: folderParent))) }
            case .path, .album:
                if let destination = groups.first(where: { $0.shelfKey == zone }) { drop(incoming, on: destination) }
            case nil:
                if let hit, let destination = groups.first(where: { $0.id == hit && !isOnShelf($0) }) {
                    drop(incoming, on: destination)
                }
            }
        }
    }

    private func drop(_ moving: [WorkspaceRecord], on target: CollectionGroup) {
        let path = CollectionFolder.destination(for: target, all: model.rows)
        let drafts = CollectionFolder.drop(moving, onto: target, path: path)
        guard !drafts.isEmpty else { return }
        model.editCollection {
            try await model.applyCollectionEdits(drafts)
            clearSelection()
            if target.folder == nil { foldersExpanded = true }
            model.notice = target.folder == nil ? L10n.text("已创建「%@」", "\(path)") : L10n.text("已移入「%@」", "\(path)")
        }
    }
}

/// Only empty space starts a marquee. Cards handle their own clicks and drags.
private struct CollectionMarquee: NSViewRepresentable {
    let frames: [RecordID: CGRect]
    let top: CGFloat
    let changed: (CGRect?, Bool) -> Void

    final class Surface: NSView {
        var frames = [RecordID: CGRect]()
        var top: CGFloat = 0
        var changed: ((CGRect?, Bool) -> Void)?
        private var origin: NSPoint?
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            guard bounds.contains(local) else { return nil }
            if let thumb = ScrollStyle.thumb(in: enclosingScrollView, at: convert(local, to: nil)) { return thumb }
            guard local.y >= top, !frames.isEmpty, !frames.values.contains(where: { $0.contains(local) }) else { return nil }
            return self
        }

        override func mouseDown(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            origin = point
            changed?(CGRect(origin: point, size: .zero), event.modifierFlags.contains(.command))
        }

        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            let end = convert(event.locationInWindow, from: nil)
            let rect = CGRect(x: origin.x, y: origin.y, width: end.x - origin.x, height: end.y - origin.y)
            changed?(rect.standardized, false)
        }

        override func mouseUp(with event: NSEvent) {
            origin = nil
            changed?(nil, false)
        }
    }

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.frames = frames
        view.top = top
        view.changed = changed
    }
}
