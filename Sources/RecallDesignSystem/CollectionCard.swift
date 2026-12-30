import SwiftUI
import AppKit
import RecallContracts

extension CollectionKind {
    var symbol: String {
        switch self {
        case .web: "globe"
        case .repository: "chevron.left.forwardslash.chevron.right"
        case .image: "photo"
        case .pdf: "doc.richtext"
        case .text: "text.quote"
        case .document: "doc.text"
        case .audio: "waveform"
        case .video: "film"
        case .archive: "doc.zipper"
        case .folder: "folder.fill"
        case .file: "doc"
        }
    }
}

extension WorkspaceRecord {
    var displayCollectionTitle: String {
        if let name = values["assetName"], !name.isEmpty { return name }
        if webResource == .repository { return webTitle }
        return values["providerTitle"] ?? title
    }

    var stars: String {
        String(repeating: "★", count: min(5, max(0, Int(value("rating")) ?? 0)))
    }

    var cardExcerpt: String {
        if webResource == .post { return postText }
        if webResource == .profile { return profileBio }
        if webResource == .repository {
            let summary = value("insight").trimmingCharacters(in: .whitespacesAndNewlines)
            let text = summary.isEmpty ? value("sourceDescription") : summary
            return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        if !value("insight").isEmpty { return value("insight") }
        if let subtitle = values["providerSubtitle"] { return subtitle }
        if !value("thought").isEmpty { return value("thought") }
        switch collectionKind {
        case .text:
            let body = value("body").trimmingCharacters(in: .whitespacesAndNewlines)
            if body.hasPrefix(title) { return String(body.dropFirst(title.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
            return body
        case .document: return String(value("assetText").prefix(220))
        case .repository, .web:
            let description = value("sourceDescription")
            if !description.isEmpty { return description }
            if webResource?.isWebPage != true, !value("sourceText").isEmpty { return String(value("sourceText").prefix(220)) }
            if awaitingExcerpt { return "" }
            return value("url").removingPercentEncoding ?? value("url")
        default: return ""
        }
    }

    var awaitingExcerpt: Bool {
        values["fetchPending"] != nil || values["webJob"] == "analyze"
    }

    var collectionAspect: CGFloat? {
        if let width = Double(value("assetWidth")), let height = Double(value("assetHeight")),
           width > 0, height > 0, (width / height).isFinite, width / height > 0 {
            return width / height
        }
        guard let aspect = Double(value("previewAspect")), aspect.isFinite, aspect > 0, !hasSiteIconPreview else { return nil }
        return aspect
    }

    var hasRepositoryCover: Bool {
        collectionAspect != nil && URL(string: value("sourceImage"))?.host?.lowercased() != "avatars.githubusercontent.com"
    }

    func coverHeight(_ width: CGFloat) -> CGFloat {
        switch webResource {
        case .post:
            guard let aspect = collectionAspect else { return 0 }
            return max(0, width - 24) / min(2.3, max(0.72, aspect))
        case .repository:
            guard hasRepositoryCover, let aspect = collectionAspect else { return 0 }
            return width / min(2.5, max(1.5, aspect))
        case .profile: return values["meta.banner"] == nil ? 0 : max(0, width - 24) / 3
        case .account, .issue, .pull, .release: return 90
        case .youtube, .bilibili: return width * 9 / 16
        default: break
        }
        if values["previewAspect"] != nil, let aspect = collectionAspect {
            return width / min(2.3, max(0.72, aspect))
        }
        switch collectionKind {
        case .text, .document: return 0
        case .web, .repository: return 82
        default: return 122
        }
    }

    var collectionCaption: String {
        if let webResource, webResource != .website { return webResource.localizedLabel }
        if let url = values["url"].flatMap(URL.init(string:)) { return url.host ?? collectionKind.label }
        if values["assetName"] != nil, title != displayCollectionTitle { return title }
        if let size = Int64(value("assetSize")) {
            return collectionKind.label + " · " + ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
        }
        return collectionKind == .folder ? L10n.text("文件夹 · 位置引用") : collectionKind.label
    }
}

struct CollectionCover: View {
    @Environment(\.recallTheme) private var theme
    let model: Workbench
    let row: WorkspaceRecord
    var detail = false
    @State private var image: NSImage?
    @State private var imageOwner: RecordID?

    var body: some View {
        let kind = row.collectionKind
        ZStack {
            if !detail, let resource = row.webResource,
               [.account, .profile, .issue, .pull, .release].contains(resource) {
                GeometryReader { frame in
                    let size = min(58, min(frame.size.width, frame.size.height) * 0.7)
                    HStack(spacing: 12) {
                        if let image {
                            Image(nsImage: image).resizable().scaledToFill().frame(width: size, height: size)
                                .clipShape(Circle())
                        } else {
                            Glyph.mark(resource == .account || resource == .profile ? "person.circle" : "chevron.left.forwardslash.chevron.right",
                                       min(30, size))
                        }
                        if frame.size.width > 150 {
                            let label = row.values["meta.repository"] ?? row.values["meta.author"]
                                ?? URL(string: row.value("url"))?.pathComponents.dropFirst().prefix(2).joined(separator: "/")
                            if let label {
                                Text(verbatim: label).font(ContentFont.heading)
                                    .lineLimit(2).truncationMode(.middle).foregroundStyle(Palette.ink)
                            }
                        }
                    }.padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Palette.icon.opacity(0.09))
                }
            } else if let image {
                if detail || row.webResource == .repository {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    GeometryReader { frame in
                        Image(nsImage: image).resizable().scaledToFill()
                            .frame(width: frame.size.width, height: frame.size.height).clipped()
                    }
                }
            } else {
                let color = Palette.icon.color(in: theme)
                LinearGradient(colors: [color.opacity(0.21), color.opacity(0.04)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                if kind == .web, let host = URL(string: row.value("url"))?.host {
                    Text(String(host.replacingOccurrences(of: "www.", with: "").prefix(1)).uppercased())
                        .font(ContentFont.artwork).foregroundStyle(Palette.icon)
                } else {
                    Glyph.mark(kind.symbol, 34)
                }
            }
        }
        .overlay {
            if !detail, row.webResource == .youtube || row.webResource == .bilibili {
                Glyph("play.fill", 15).foregroundStyle(Palette.mediaInk)
                    .frame(width: 34, height: 34).background(Palette.mediaControl, in: Circle())
            }
        }
        .task(id: "\(row.id.key)-\(row.revision)") {
            if imageOwner != row.id || row.values["previewAspect"] == nil || row.hasSiteIconPreview { image = nil }
            guard row.values["previewAspect"] != nil, !row.hasSiteIconPreview,
                  let bytes = try? await model.workspace.collectionReader?.preview(for: row.id), !Task.isCancelled else { return }
            imageOwner = row.id
            image = NSImage(data: bytes)
        }
    }
}

enum CollectionLayout: String, CaseIterable {
    case waterfall = "瀑布流"
    case grid = "网格"
    case list = "列表"
}

extension CollectionGroup {
    func coverHeight(_ width: CGFloat) -> CGFloat {
        return stacked ? width / CollectionMosaicLayout(aspects: mosaicAspects).cardAspect : cover.coverHeight(width)
    }

    var mosaicAspects: [CGFloat] {
        members.prefix(3).map { $0.collectionAspect ?? 1.2 }
    }
}

private struct CollectionMosaic: View {
    let model: Workbench
    let group: CollectionGroup
    let compact: Bool
    let fixedAspect: Bool

    var body: some View {
        GeometryReader { frame in
            let size = frame.size
            let target = fixedAspect ? size.width / max(1, size.height) : CollectionMosaicLayout.preferredAspect
            let layout = CollectionMosaicLayout(aspects: group.mosaicAspects, target: target)
            let tiles = layout.frames(in: size)
            ForEach(tiles.indices, id: \.self) { index in
                let tileFrame = tiles[index]
                tile(group.members[index], size: tileFrame.size)
                    .frame(width: tileFrame.width, height: tileFrame.height)
                    .clipped()
                    .position(x: tileFrame.midX, y: tileFrame.midY)
            }
        }
        .clipped()
    }

    private func tile(_ row: WorkspaceRecord, size: CGSize) -> some View {
        let kind = row.collectionKind
        return Group {
            if row.values["previewAspect"] != nil {
                let aspect = size.width / max(1, size.height)
                let ratio = (row.collectionAspect ?? aspect) / max(0.01, aspect)
                CollectionCover(model: model, row: row, detail: ratio < 0.65 || ratio > 1.55)
                    .background(Palette.canvas)
            } else {
                VStack(spacing: 5) {
                    Glyph.mark(kind.symbol, 18)
                    if !compact {
                        Text(verbatim: row.displayCollectionTitle)
                            .font(ContentFont.caption).lineLimit(2).truncationMode(.middle)
                    }
                }
                .padding(5)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.icon.opacity(0.1))
                .clipped()
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }
}

struct CollectionTime: View {
    let row: WorkspaceRecord

    var body: some View {
        if let date = row.filterDate {
            TimelineView(.everyMinute) { _ in
                Text(date, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                    .font(ContentFont.caption)
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .recallHelp(date.formatted(date: .long, time: .shortened))
            }
        }
    }
}

struct CollectionCard: View {
    let model: Workbench
    let group: CollectionGroup
    let width: CGFloat
    let layout: CollectionLayout
    let selected: Bool
    let selection: CollectionTagSelection
    let activate: (EventModifiers) -> Void
    let preview: () -> Void
    let browse: () -> Void
    var drag: CollectionCardDrag?

    private var row: WorkspaceRecord { group.cover }
    private var xCard: Bool { !group.stacked && row.hasXCard }
    private var repository: Bool { !group.stacked && row.webResource == .repository }
    private var coverHeight: CGFloat { layout == .grid && !repository ? width * 0.69 : group.coverHeight(width) }
    private var listCover: Bool { !xCard && layout == .list && (!repository || row.hasRepositoryCover) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            if !xCard, layout != .list, coverHeight > 0 {
                selectable { cover.frame(width: width, height: coverHeight) }
            }
            metadata
                .padding(.leading, listCover ? 96 : 0)
                .background(alignment: .leading) {
                    if listCover {
                        selectable { cover.frame(width: 96) }
                    }
                }
        }
        .multilineTextAlignment(.leading)
        .frame(width: width, alignment: .leading)
        .background(Palette.section)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(selected ? Palette.focus : Palette.outline,
                               lineWidth: selected ? 2 : 0.6).allowsHitTesting(false)
        }
    }

    @ViewBuilder private var cover: some View {
        if group.stacked {
            CollectionMosaic(model: model, group: group, compact: layout == .list, fixedAspect: layout != .waterfall)
        } else {
            CollectionCover(model: model, row: row)
        }
    }

    private func selectable<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        RecallButton { activate([]) } label: { content().contentShape(Rectangle()) }
            .buttonStyle(FlatButton(.inline))
            .overlay {
                if let drag {
                    GeometryReader { proxy in
                        let origin = proxy.frame(in: .named(drag.space)).origin
                        RecallDragArea(mode: .move, click: click) { drag.track(origin, $0) }
                    }
                }
            }
    }

    private func click(_ event: NSEvent) {
        if event.clickCount == 2 {
            preview()
            return
        }
        var flags = EventModifiers()
        if event.modifierFlags.contains(.command) { flags.insert(.command) }
        if event.modifierFlags.contains(.shift) { flags.insert(.shift) }
        activate(flags)
    }

    private var metadata: some View {
        let kind = row.collectionKind
        return VStack(alignment: .leading, spacing: 6) {
            if xCard && row.webResource == .profile {
                selectable { XProfileCard(model: model, row: row, layout: layout, width: width) }
            } else if xCard {
                selectable { XPostCard(model: model, row: row, layout: layout) }
                if model.canCompleteXPost(row) {
                    RecallButton(L10n.text("用 FxEmbed 补全图文")) { model.completeXPost(row) }
                        .buttonStyle(FlatButton(.compact))
                        .recallHelp(L10n.text("将本条推文 ID 发给第三方 FxEmbed，读取正文和媒体"))
                }
            } else {
                if !repository { caption }
                standardMetadata(kind)
            }
            CollectionItemEditor(model: model, row: row, selection: selection,
                                 isCover: group.stacked, compact: layout == .grid)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func standardMetadata(_ kind: CollectionKind) -> some View {
        selectable {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(verbatim: group.title).font(ContentFont.title)
                        .lineLimit(layout == .waterfall ? 3 : 1)
                        .truncationMode(row.values["assetName"] == nil && !repository ? .tail : .middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .recallHelp(row.displayCollectionTitle)
                    if repository { status }
                }.padding(.trailing, repository && (layout == .list || coverHeight == 0) ? 27 : 0)
                if !group.stacked, !repository, let kind = row.webResource {
                    WebCardFacts(row: row, kind: kind, compact: layout != .waterfall)
                }
                let loading = row.awaitingExcerpt || model.folderStatus.summarizing == row.id.key
                let generated = !row.value("insight").isEmpty
                if !group.stacked, loading || generated || ((layout == .waterfall || repository) && !row.cardExcerpt.isEmpty) {
                    RecallGeneratedText(text: row.cardExcerpt, generated: generated, loading: loading,
                                        lines: layout == .list ? 2 : layout == .grid ? 3 : kind == .text ? 7 : 4)
                        .font(ContentFont.record).lineSpacing(3)
                        .foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var status: some View {
        if !row.stars.isEmpty { Text(row.stars).font(ContentFont.caption).foregroundStyle(Palette.gold).lineLimit(1) }
        if model.readingState[row.id] == .reading || row.needsWebWork {
            RecallLoading(row.webStatus).controlSize(.mini)
        } else if model.readingState[row.id] == .failed || row.values["webFetchError"] != nil || row.values["webIssue"] != nil {
            Glyph("exclamationmark.circle", 12).recallHelp(L10n.text("读取失败，可在详情中重试"))
        }
    }

    private var caption: some View {
        let kind = row.collectionKind
        return HStack(spacing: 5) {
            if group.stacked {
                RecallButton(action: browse) {
                    HStack(spacing: 4) {
                        Glyph("square.stack.3d.up", 13)
                        Text(group.countLabel).monospacedDigit().lineLimit(1)
                        Glyph("ChevronRight", 10)
                    }
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 6).frame(height: ControlMetrics.compactHeight)
                }
                .buttonStyle(FlatButton(.chip))
                .recallHelp(L10n.text("展开堆叠"))
                .accessibilityLabel(L10n.text("展开堆叠，") + group.countLabel)
            }
            selectable {
                HStack(spacing: 4) {
                    if !group.stacked {
                        Glyph.mark(kind.symbol, 13)
                        Text(row.values["providerCategory"] ?? row.collectionCaption)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    status
                    CollectionTime(row: row).layoutPriority(1)
                }
                .frame(height: ControlMetrics.compactHeight)
            }
        }
        .font(ContentFont.caption).foregroundStyle(Palette.muted)
        .padding(.trailing, layout == .list || coverHeight == 0 ? 27 : 0)
    }
}

struct CollectionFolderDrop: ViewModifier {
    let targeted: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    let shape = RoundedRectangle(cornerRadius: ControlMetrics.collectionFolderInset, style: .continuous)
                    ZStack {
                        shape.fill(Palette.focus.opacity(0.16))
                        shape.strokeBorder(Palette.focus, lineWidth: 2)
                        RecallLabel(L10n.text("创建文件夹"), symbol: "folder.badge.plus")
                            .font(ContentFont.heading).padding(8).background(Palette.surface, in: Capsule())
                    }.allowsHitTesting(false)
                }
            }
            .scaleEffect(targeted && !reduceMotion ? Motion.folderTargetScale : 1)
            .recallAnimation(Motion.selection, value: targeted)
            .contentShape(Rectangle())
    }
}

struct CollectionAlbumCard: View {
    let model: Workbench
    let group: CollectionGroup
    let width: CGFloat
    let targeted: Bool
    let browse: () -> Void
    let drag: CollectionCardDrag
    @State private var hovered = false

    var body: some View {
        RecallButton(action: browse) {
            CollectionFolderArtwork(width: width, raised: hovered || targeted, targeted: targeted) {
                CollectionFolderFan(model: model, group: group, width: width, raised: hovered || targeted)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: group.title).font(ContentFont.title).lineLimit(1).truncationMode(.middle)
                    RecallLabel(targeted ? L10n.text("创建文件夹") : L10n.text("图片组 · %@ 张", "\(group.total)"),
                                symbol: "square.stack.3d.up", size: 11)
                        .font(ContentFont.caption).foregroundStyle(Palette.muted)
                }
            }
        }
        .buttonStyle(FlatButton(.quiet))
        .overlay {
            GeometryReader { proxy in
                let origin = proxy.frame(in: .named(drag.space)).origin
                RecallDragArea(mode: .move, click: { _ in browse() }) { drag.track(origin, $0) }
            }
        }
        .recallHover($hovered, enabled: true)
        .modifier(CollectionCommands(model: model, row: group.cover, rows: group.members, canMerge: false, browse: browse))
    }
}

struct CollectionFolderCard: View {
    let model: Workbench
    let group: CollectionGroup
    let width: CGFloat
    let targeted: Bool
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    @State private var editing: CollectionGroup?
    @State private var name = ""
    @State private var failure: String?

    var body: some View {
        let path = group.folder ?? ""
        let info = model.filingState.folders[path]
        RecallButton { model.route.collectionFilters.folder = group.folder } label: {
            CollectionFolderArtwork(width: width, raised: hovered || targeted, targeted: targeted) {
                CollectionFolderFan(model: model, group: group, width: width, raised: hovered || targeted)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: group.title).font(ContentFont.title)
                        .lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 5) {
                        Text(targeted ? L10n.text("移入文件夹") : L10n.text("%@ 项", "\(group.total)"))
                            .monospacedDigit().contentTransition(.numericText())
                            .recallAnimation(Motion.selection, value: group.total)
                        if info?.generated == true { Glyph.mark("sparkles", 11) }
                        if info?.locked == true { Glyph.mark("lock", 10) }
                    }.font(ContentFont.caption).foregroundStyle(Palette.muted)
                }
                .padding(.trailing, ControlMetrics.compactHeight)
            }
        }
        .buttonStyle(FlatButton(.quiet))
        .accessibilityLabel(L10n.text("打开文件夹 %@，%@ 项", "\(group.title)", "\(group.total)"))
        .recallHelp(group.title)
        .recallContextMenu {
            RecallButton(L10n.text("管理文件夹…")) { model.collectionPanel = .filing(.folder(path)) }
        }
        .overlay(alignment: .bottomTrailing) {
            IconButton("SquarePen", L10n.text("重命名文件夹"), size: 13, box: .compact) {
                name = group.title
                failure = nil
                editing = group
            }
            .padding(ControlMetrics.collectionFolderInset)
            .recallPopover(item: $editing) { original in
                RecallPopover(symbol: "Folder", title: L10n.text("重命名文件夹")) {
                    RecallButton(L10n.text("保存")) { rename(original) }.buttonStyle(PrimaryButton())
                        .disabled(model.busy || name == original.title)
                } content: {
                    RecallTextField(L10n.text("文件夹名称"), text: $name, error: failure).onSubmit { rename(original) }
                    RecallButton(L10n.text("管理文件夹…")) {
                        editing = nil
                        model.collectionPanel = .filing(.folder(path))
                    }.buttonStyle(FlatButton(.compact))
                }
            }
        }
        .recallHover($hovered, enabled: enabled)
    }

    private func rename(_ original: CollectionGroup) {
        guard !model.busy, name != original.title else { return }
        do {
            let drafts = try CollectionFolder.rename(original, to: name, all: model.rows)
            model.editCollection {
                try await model.applyCollectionEdits(drafts)
                editing = nil
            }
        } catch {
            failure = error.localizedDescription
        }
    }
}
