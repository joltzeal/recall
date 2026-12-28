import SwiftUI
import RecallContracts

struct PluginCollection: View {
    @Environment(\.recallTheme) private var theme
    let images: PluginImages
    let host: any PluginHosting
    let plugin: InstalledPlugin
    @Binding var location: PluginPanel.Location
    @Binding var grid: Bool
    let width: CGFloat
    let choose: (PluginAction) -> Void
    let refresh: () -> Void
    let pending: PluginAction?
    let stop: () -> Void
    let expand: (PluginGallerySelection) -> Void
    @Environment(\.openURL) private var openURL

    private var railWidth: CGFloat { min(180, max(112, width * 0.21)) }
    private var contentWidth: CGFloat { location.filters.isEmpty ? width : width - railWidth - 29 }

    private var layout: PluginGridLayout { PluginGridLayout(width: width) }

    private var page: PluginPage { location.page }
    private var items: [PluginAction] { (location.recent ?? page).actions.filter { $0.action == "detail" } }
    private var visible: [PluginAction] {
        let rows = items.filter { location.type.isEmpty || $0.preview["category"] == location.type }
        switch location.order {
        case 1: return rows.reversed()
        case 2: return rows.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        default: return rows
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if !location.filters.isEmpty {
                spaces.frame(width: railWidth)
                Palette.divider.frame(width: 1)
            }
            feed.frame(maxWidth: .infinity)
        }
    }

    private var spaces: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let folder = location.folder {
                Text(verbatim: folder).font(ContentFont.heading).lineLimit(2).recallHelp(folder)
            }
            Text(L10n.text("空间")).font(ContentFont.caption).foregroundStyle(Palette.muted)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(location.filters, id: \.self) { filter in
                        let all = filter == location.filters.first
                        let selected = filter == location.action || (location.action.action == "spaces" && all)
                        RecallButton {
                            if !selected { choose(filter) }
                        } label: {
                            HStack(spacing: 8) {
                                if pending == filter {
                                    RecallLoading(L10n.text("正在加载空间")).controlSize(.mini).frame(width: 14)
                                } else {
                                    Glyph(all ? "square.grid.2x2" : "Folder", 14)
                                        .foregroundStyle(selected ? Palette.tones[2] : Palette.muted)
                                }
                                Text(verbatim: filter.title).lineLimit(1)
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 8).frame(height: 34)
                        }.buttonStyle(FlatButton(.fitted, selected: selected)).recallHelp(filter.title)
                    }
                }
            }
        }.padding(.top, 20)
    }

    private var recentRequest: PluginAction? {
        guard pending == nil, location.recentError == nil else { return nil }
        return location.nextRecent
    }

    private var feed: some View {
        let rows = visible
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                if let text = page.text { Text(text).foregroundStyle(Palette.gold) }
                if !page.folders.isEmpty {
                    heading(L10n.text("资源库"), count: page.folders.count)
                    LazyVGrid(columns: layout.columns, spacing: 14) {
                        ForEach(page.folders, id: \.parameters) { folder in
                            card(folder) { hovered in
                                folderLabel(folder, hovered: hovered)
                            }
                        }
                    }.padding(.bottom, 6)
                }
                ViewThatFits(in: .horizontal) {
                    HStack { title(rows.count); Spacer(); tools.fixedSize() }
                    VStack(alignment: .leading) { title(rows.count); tools }
                }
                if let message = location.recent?.text { Text(message).foregroundStyle(Palette.gold) }
                if let error = location.recentError, location.loadMore == nil {
                    HStack {
                        Text(error).foregroundStyle(Palette.muted)
                        RecallButton(L10n.text("重新加载"), action: refresh).buttonStyle(Pill())
                    }
                }
                if !rows.isEmpty {
                    resourceColumns(rows)
                } else if location.nextRecent == nil && location.recentError == nil {
                    EmptyState("Folder", L10n.text("暂无匹配的资源"))
                }
                if let more = location.loadMore {
                    HStack {
                        if let error = location.recentError { Text(error).foregroundStyle(Palette.muted) }
                        RecallButton(pending == more ? L10n.text("停止") : more.title) {
                            if pending == more { stop() } else { choose(more) }
                        }.buttonStyle(Pill())
                    }.frame(maxWidth: .infinity)
                }
                ForEach(page.actions.filter { !["detail", "recent"].contains($0.action) }, id: \.self) { action in
                    RecallButton(action.title) { choose(action) }.buttonStyle(Pill())
                }
            }
            .padding(.vertical, 20)
            .background(PluginScrollAnchor(position: location.position))
        }
        .task(id: recentRequest) { [recentRequest] in
            guard let recentRequest, !Task.isCancelled else { return }
            choose(recentRequest)
        }
    }

    private func card<Label: View>(_ item: PluginAction, @ViewBuilder label: @escaping (Bool) -> Label) -> some View {
        HoverActions { hovered in
            RecallButton {
                if pending == item { stop() } else { choose(item) }
            } label: {
                label(hovered)
                    .overlay {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(hovered ? Palette.tones[0].opacity(0.8) : Palette.divider)
                    }
                    .overlay {
                        if pending == item {
                            RecallLoading(L10n.text("正在加载资源库")).padding(9)
                                .background(Palette.mediaControl, in: Circle())
                        }
                    }
                    .recallAnimation(Motion.hover, value: hovered)
            }.buttonStyle(FlatButton(.fitted, radius: 12))
                .recallHelp(pending == item ? L10n.text("停止加载") : item.title)
        } actions: { EmptyView() }
    }

    private func folderLabel(_ folder: PluginAction, hovered: Bool) -> some View {
        let data = folder.preview
        let avatar = data["avatar"] ?? ""
        let id = data["id"] ?? ""
        let candidates = [data["image"], location.recent?.preview[id], location.recent?.preview["alternate." + id], avatar]
            .compactMap { $0 }.filter { !$0.isEmpty }
        let background = candidates.first ?? ""
        let fallback = candidates.first { $0 != background } ?? ""
        let symbol = data["symbol"].flatMap { $0.isEmpty ? nil : $0 } ?? String(folder.title.prefix(1))
        let tint = Palette.tones[(data["id"] ?? folder.title).utf8.reduce(0) { ($0 + Int($1)) % Palette.tones.count }]
        let height = layout.height
        return Palette.input.frame(height: height)
            .overlay {
                RadialGradient(colors: [tint.color(in: theme).opacity(0.33), .clear], center: .topTrailing,
                               startRadius: 0, endRadius: height * 1.35)
                if !background.isEmpty {
                    PluginArtwork(images: images, host: host, plugin: plugin, path: background, fallback: fallback)
                        .id(background)
                        .scaleEffect(hovered ? 1 : 1.035)
                        .recallAnimation(Motion.slide, value: hovered)
                }
                LinearGradient(stops: [.init(color: Palette.mediaShade.opacity(0.68), location: 0),
                                       .init(color: Palette.mediaShade.opacity(hovered ? 0.02 : 0.10), location: 0.43),
                                       .init(color: Palette.mediaShade.opacity(0.84), location: 1)],
                               startPoint: .top, endPoint: .bottom)
            }
            .overlay {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 9) {
                        Text(verbatim: symbol).font(ContentFont.lead.weight(.semibold))
                            .frame(width: 32, height: 32).background(Palette.input)
                            .overlay {
                                if !avatar.isEmpty {
                                    PluginArtwork(images: images, host: host, plugin: plugin, path: avatar).id(avatar)
                                }
                            }
                            .clipShape(Circle()).overlay(Circle().strokeBorder(Palette.outline))
                        Text(verbatim: folder.title).font(ContentFont.title).lineLimit(1)
                        Spacer(minLength: 0)
                        if let role = data["role"], !role.isEmpty {
                            Text(role.uppercased()).font(ContentFont.small).foregroundStyle(Palette.glassLabel).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    if let description = data["description"], !description.isEmpty {
                        Text(verbatim: description).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    HStack {
                        if let count = folder.subtitle { Text(count).monospacedDigit().fixedSize() }
                        Spacer(minLength: 2)
                        if let owner = data["owner"] { Text(verbatim: owner).lineLimit(1) }
                    }.font(ContentFont.caption).foregroundStyle(Palette.glassInk)
                }.padding(14).foregroundStyle(Palette.mediaInk)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func title(_ count: Int) -> some View {
        let value = location.folder == nil ? page.title : location.action.action == "spaces" ? L10n.text("全部资源") : location.action.title
        return HStack {
            heading(value, count: count)
            if let scope = page.scope { Text(scope).font(ContentFont.caption).foregroundStyle(Palette.muted) }
        }.lineLimit(1)
    }

    private func heading(_ label: String, count: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(label).font(ContentFont.panelTitle)
            Text(String(count)).font(ContentFont.caption).foregroundStyle(Palette.muted)
        }
    }

    private var tools: some View {
        HStack(spacing: 6) {
            let categories = Set(items.compactMap { $0.preview["category"] }).sorted()
            RecallSelect(title: L10n.text("类型"), selection: $location.type,
                         options: [("", L10n.text("全部类型"))] + categories.filter { !$0.isEmpty }.map { ($0, $0) },
                         symbol: "line.3.horizontal.decrease", compact: true)
            RecallSelect(title: L10n.text("排序"), selection: $location.order,
                         options: [(0, L10n.text("默认顺序")), (1, L10n.text("反向排序")), (2, L10n.text("按标题"))],
                         symbol: "arrow.up.arrow.down", compact: true)
            Divider().frame(height: 15)
            IconButton("square.grid.2x2", L10n.text("网格视图"), size: 14, box: .compact,
                       tint: grid ? Palette.ink : Palette.muted, selected: grid) { grid = true }
            IconButton("list.bullet", L10n.text("列表视图"), size: 14, box: .compact,
                       tint: grid ? Palette.muted : Palette.ink, selected: !grid) { grid = false }
            IconButton("arrow.clockwise", L10n.text("刷新当前页"), size: 14, box: .compact, action: refresh)
        }.font(ContentFont.caption).foregroundStyle(Palette.secondary)
    }

    private func resourceColumns(_ rows: [PluginAction]) -> some View {
        let count = grid ? max(1, min(4, Int((contentWidth + 14) / 264))) : 1
        let columnWidth = (contentWidth - CGFloat(count - 1) * 14) / CGFloat(count)
        let columns = distribute(rows, count: count, width: columnWidth)
        return HStack(alignment: .top, spacing: 14) {
            ForEach(columns.indices, id: \.self) { column in
                LazyVStack(spacing: grid ? 16 : 6) {
                    ForEach(columns[column], id: \.parameters) { item in
                        resource(item, width: columnWidth)
                    }
                }.frame(maxWidth: .infinity)
            }
        }
    }

    private func distribute(_ rows: [PluginAction], count: Int, width: CGFloat) -> [[PluginAction]] {
        var columns = Array(repeating: [PluginAction](), count: count)
        var heights = Array(repeating: CGFloat.zero, count: count)
        for item in rows {
            let index = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            columns[index].append(item)
            heights[index] += 115 + imageHeight(item, width: width)
            if let text = item.preview["description"], !text.isEmpty {
                heights[index] += CGFloat(min(4, text.count / 22 + 1) * 18)
                if text.contains("![") { heights[index] += 148 }
            }
        }
        return columns
    }

    private func imageHeight(_ item: PluginAction, width: CGFloat) -> CGFloat {
        guard item.preview["image"]?.isEmpty == false else { return 0 }
        let ratio = Double(item.preview["ratio"] ?? "") ?? 1.55
        return max(125, min(430, (width - 24) / min(2, max(0.7, ratio))))
    }

    private func resource(_ item: PluginAction, width: CGFloat) -> some View {
        let data = item.preview
        let photos = PluginPhoto.photos(data)
        let location = data["location"].flatMap { $0.isEmpty ? nil : $0 } ?? data["source"] ?? ""
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Text(data["category"] ?? L10n.text("链接")).font(ContentFont.caption.weight(.medium)).foregroundStyle(Palette.tones[2])
                if let source = data["source"], !source.isEmpty {
                    Text(verbatim: source).lineLimit(1).foregroundStyle(Palette.muted)
                }
                Spacer(minLength: 0)
                if data["later"] == "true" { Glyph("clock.fill", 13) }
                if data["starred"] == "true" { Glyph("star.fill", 13).foregroundStyle(Palette.gold) }
                if let link = plugin.webURL(data["webPath"]) {
                    IconButton("arrow.up.right.square", L10n.text("在网页中打开"), size: 14, box: .compact) { openURL(link) }
                }
            }.font(ContentFont.caption)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    RecallButton { choose(item) } label: {
                        Text(verbatim: item.title).font(ContentFont.title)
                            .lineLimit(grid ? 3 : 1).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(FlatButton(.fitted)).recallHelp(L10n.text("查看详情"))
                    if let description = data["description"], !description.isEmpty {
                        PluginDescription(images: images, host: host, plugin: plugin, text: description,
                                          compact: true, expand: expand)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                if !grid, !photos.isEmpty {
                    PluginGallery(images: images, host: host, plugin: plugin, title: item.title,
                                  photos: photos, expand: expand).frame(width: 112, height: 80)
                }
            }
            if grid, !photos.isEmpty {
                PluginGallery(images: images, host: host, plugin: plugin, title: item.title, photos: photos,
                              expand: expand).frame(height: imageHeight(item, width: width))
            }
            RecallButton { choose(item) } label: {
                HStack(spacing: 5) {
                    Glyph("Folder", 13)
                    Text(verbatim: location).lineLimit(1)
                    Spacer(minLength: 2)
                    if let date = data["date"], !date.isEmpty { Text(String(date.prefix(10))) }
                    Glyph("ChevronRight", 11)
                }.font(ContentFont.caption).foregroundStyle(Palette.nav).frame(minHeight: 22)
            }.buttonStyle(FlatButton(.fitted)).recallHelp(L10n.text("查看详情"))
        }
        .padding(12).background(Palette.section, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Palette.divider))
    }

}

private struct PluginGridLayout {
    let columns: [GridItem]
    let height: CGFloat

    init(width: CGFloat) {
        let count = max(1, min(5, Int((width + 14) / 220)))
        columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: count)
        height = min(215, max(152, (width + 14) / CGFloat(count) * 0.72))
    }
}

private struct PluginDescription: View {
    let images: PluginImages
    let host: any PluginHosting
    let plugin: InstalledPlugin
    let text: String
    let compact: Bool
    let expand: (PluginGallerySelection) -> Void

    var body: some View {
        MarkdownView(text: text, compact: compact) { path, alt in
            let label = alt == "\u{fffc}" || alt.isEmpty ? L10n.text("描述图片") : alt
            return AnyView(
                PluginGallery(images: images, host: host, plugin: plugin, title: label,
                              photos: [PluginPhoto(thumbnail: path, full: path)], expand: expand, fit: true)
                    .frame(height: compact ? 148 : 290).accessibilityLabel(label)
            )
        }
    }
}

struct PluginResourceDetail: View {
    let images: PluginImages
    let host: any PluginHosting
    let plugin: InstalledPlugin
    let page: PluginPage
    let narrow: Bool
    let choose: (PluginAction) -> Void
    let expand: (PluginGallerySelection) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Text(verbatim: page.title).font(ContentFont.section).textSelection(.enabled)
                let layout = narrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
                                    : AnyLayout(HStackLayout(alignment: .top, spacing: 24))
                layout {
                    VStack(alignment: .leading, spacing: 14) {
                        let photos = PluginPhoto.photos(page.preview)
                        if !photos.isEmpty {
                            PluginGallery(images: images, host: host, plugin: plugin, title: page.title,
                                          photos: photos, expand: expand, fit: true)
                                .frame(height: narrow ? 240 : 330)
                        }
                        ForEach(["description", "summary", "files", "comment"], id: \.self) { key in
                            if let text = page.preview[key], !text.isEmpty {
                                Text(["description": L10n.text("资源描述"), "summary": L10n.text("AI 摘要"), "files": L10n.text("文件列表"),
                                      "comment": L10n.text("我的批注")][key] ?? key).font(ContentFont.heading)
                                if key == "description" {
                                    PluginDescription(images: images, host: host, plugin: plugin, text: text,
                                                      compact: false, expand: expand)
                                } else {
                                    Text(verbatim: text).textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true).lineSpacing(5)
                                }
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L10n.text("资源信息")).font(ContentFont.heading)
                        ForEach(["category", "location", "date", "status", "provider", "size", "rating", "address"], id: \.self) { key in
                            if let value = page.preview[key], !value.isEmpty {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(["category": L10n.text("类型"), "location": L10n.text("位置"), "date": L10n.text("添加时间"), "status": L10n.text("解析状态"),
                                          "provider": L10n.text("来源"), "size": L10n.text("大小"), "rating": L10n.text("我的评分"), "address": L10n.text("原始链接")][key] ?? key)
                                        .font(ContentFont.caption).foregroundStyle(Palette.muted)
                                    if key == "rating", let stars = Int(value), (1...5).contains(stars) {
                                        HStack(spacing: 5) {
                                            ForEach(1...5, id: \.self) { n in
                                                Glyph(n <= stars ? "star.fill" : "star", 15).foregroundStyle(Palette.gold)
                                            }
                                        }
                                    } else if key == "date", let date = try? Date(value, strategy: .iso8601) {
                                        Text(date, format: .dateTime.year().month().day().hour().minute())
                                    } else {
                                        Text(verbatim: value).foregroundStyle(Palette.secondary)
                                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                        Divider()
                        ForEach(page.actions.filter { !["star", "later"].contains($0.action) }, id: \.self) { action in
                            RecallButton(action.title) { choose(action) }.buttonStyle(Pill())
                        }
                    }.frame(width: narrow ? nil : 265, alignment: .leading)
                }
            }.padding(.vertical, 24).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// Both grids share one viewport. Keep its pixel offset without redrawing on every scroll event.
final class PluginScrollPosition {
    var y: CGFloat = 0
}

private struct PluginScrollAnchor: NSViewRepresentable {
    let position: PluginScrollPosition

    func makeNSView(context: Context) -> Anchor { Anchor(position: position) }
    func updateNSView(_ view: Anchor, context: Context) {}

    final class Anchor: NSView {
        let position: PluginScrollPosition

        init(position: PluginScrollPosition) {
            self.position = position
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil, let scroll = enclosingScrollView else { return }
                let clip = scroll.contentView
                if position.y > 0 {
                    scroll.layoutSubtreeIfNeeded()
                    clip.scroll(to: CGPoint(x: 0, y: position.y))
                    scroll.reflectScrolledClipView(clip)
                }
                NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                    name: NSView.boundsDidChangeNotification, object: clip)
            }
        }

        @objc private func scrolled(_ notification: Notification) {
            guard let clip = notification.object as? NSClipView, window != nil else { return }
            position.y = max(0, clip.bounds.minY)
        }
    }
}
