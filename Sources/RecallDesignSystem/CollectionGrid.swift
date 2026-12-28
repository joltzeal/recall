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
    @State private var selected = Set<RecordID>()
    @State private var anchor: RecordID?
    @State private var box: CGRect?
    @State private var base = Set<RecordID>()
    @State private var openStack: String?
    @FocusState private var focused: Bool

    var body: some View {
        let scope = Scope(filters: model.route.collectionFilters, query: model.route.collectionQuery,
                          smartFolder: model.route.smartFolderID, sort: sort)
        let restore = limit == nil ? model.route.scroll.flatMap { id in
            groups.firstIndex { $0.members.contains { $0.id == id } }
        } : nil
        let count = min(groups.count, limit ?? Self.pageSize * (1 + (restore ?? 0) / Self.pageSize))
        let hasMore = count < groups.count
        let ids = groups.compactMap { $0.folder == nil ? $0.id : nil }
        let chosen = selected.isEmpty ? [] : groups.filter { $0.folder == nil && selected.contains($0.id) }
        let rows = chosen.flatMap(\.members)
        let stack = openStack.flatMap { id in groups.first { $0.stackID == id } }
        ZStack {
            GeometryReader { viewport in
                ScrollViewReader { proxy in
                    ScrollView {
                        columns(groups.prefix(count), chosen: rows, availableWidth: viewport.size.width - 2 * inset)
                            .padding(.horizontal, inset).padding(.vertical, 5).padding(.bottom, 20)
                            .coordinateSpace(name: library)
                            .onPreferenceChange(CollectionCardFrames.self) { cardFrames = $0 }
                            .overlay {
                                CollectionMarquee(frames: cardFrames) { area, extending in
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
                                    liftedCard(moving)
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
                            proxy.scrollTo(groups[restore].id, anchor: .center)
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
                if group.folder != nil {
                    heights[column] += group.coverHeight(size) + 60
                } else if !group.stacked, group.cover.hasXCard {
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
                            .modifier(CollectionFolderDrop(existing: group.folder != nil,
                                targeted: group.id == target))
                            .background {
                                GeometryReader { proxy in
                                    Color.clear.preference(key: CollectionCardFrames.self,
                                                           value: [group.id: proxy.frame(in: .named(library))])
                                }
                            }
                            .id(group.id)
                    }
                }.frame(width: size)
            }
        }
    }

    @ViewBuilder private func card(_ group: CollectionGroup, size: CGFloat, chosen: [WorkspaceRecord],
                                   tags: CollectionTagSelection?) -> some View {
        if group.folder != nil {
            CollectionFolderCard(model: model, group: group, width: size, compact: layout == .list)
        } else {
            let active = selected.contains(group.id)
            let selection = active ? tags : nil
            CollectionCard(model: model, group: group, width: size, layout: layout, selected: active,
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
    }

    private func activate(_ group: CollectionGroup, flags: EventModifiers = []) {
        focused = true
        if flags.contains(.shift), let anchor,
           let a = groups.firstIndex(where: { $0.id == anchor }),
           let b = groups.firstIndex(where: { $0.id == group.id }) {
            selected = Set(groups[min(a,b)...max(a,b)].compactMap { $0.folder == nil ? $0.id : nil })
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

    private func liftedCard(_ card: LiftedCard) -> some View {
        let shadow = ControlMetrics.liftShadow
        return CollectionCard(model: model, group: card.group, width: card.frame.width, layout: layout,
                              selected: selected.contains(card.group.id), selection: CollectionTagSelection(card.group.members),
                              activate: { _ in }, preview: {}, browse: {})
            .compositingGroup()
            .shadow(color: .black.opacity(0.34), radius: shadow, y: shadow / 2)
            .scaleEffect(reduceMotion ? 1 : Motion.liftedCardScale, anchor: card.grip)
            .opacity(target == nil ? 0.96 : 0.68)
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
        case .changed(let anchor, let offset), .ended(let anchor, let offset):
            let point = CGPoint(x: origin.x + anchor.x + offset.width, y: origin.y + anchor.y + offset.height)
            let hit = cardFrames.first { $0.key != source.id && $0.value.contains(point) }?.key
            if case .changed = event {
                if let frame = cardFrames[source.id], !frame.isEmpty {
                    let translated = frame.offsetBy(dx: offset.width, dy: offset.height)
                    let grip = UnitPoint(x: (point.x - translated.minX) / frame.width,
                                         y: (point.y - translated.minY) / frame.height)
                    moving = LiftedCard(group: source, frame: translated, grip: grip)
                }
                if target != hit { target = hit }
                return
            }
            moving = nil
            target = nil
            guard !model.busy, let hit, let destination = groups.first(where: { $0.id == hit }) else { return }
            drop(selected.contains(source.id) ? chosen : source.members, on: destination)
        }
    }

    private func drop(_ moving: [WorkspaceRecord], on target: CollectionGroup) {
        let path = CollectionFolder.destination(for: target, all: model.rows)
        let drafts = CollectionFolder.drop(moving, onto: target, path: path)
        guard !drafts.isEmpty else { return }
        model.editCollection {
            try await model.applyCollectionEdits(drafts)
            clearSelection()
            model.notice = target.folder == nil ? L10n.text("已创建「%@」", "\(path)") : L10n.text("已移入「%@」", "\(path)")
        }
    }
}

/// Only empty space starts a marquee. Cards handle their own clicks and drags.
private struct CollectionMarquee: NSViewRepresentable {
    let frames: [RecordID: CGRect]
    let changed: (CGRect?, Bool) -> Void

    final class Surface: NSView {
        var frames = [RecordID: CGRect]()
        var changed: ((CGRect?, Bool) -> Void)?
        private var origin: NSPoint?
        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            guard bounds.contains(local) else { return nil }
            if let thumb = ScrollStyle.thumb(in: enclosingScrollView, at: convert(local, to: nil)) { return thumb }
            guard !frames.isEmpty, !frames.values.contains(where: { $0.contains(local) }) else { return nil }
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
        view.changed = changed
    }
}
