import AppKit
import SwiftUI
import RecallContracts

extension WorkspaceRecord {
    var postText: String {
        for key in ["sourceText", "sourceDescription", "excerpt"] {
            if let text = values[key], !text.isEmpty { return text }
        }
        return ""
    }

    var postLink: URL? {
        guard let original = URL(string: value("url")).flatMap(XPostLink.init) else { return nil }
        if let url = URL(string: value("meta.canonical")), XPostLink(url)?.id == original.id,
           url.scheme == "https" { return url }
        return URL(string: original.identity)
    }

    var postDate: String {
        let date = value("meta.published")
        if date.count >= 10, date.prefix(10).wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil {
            return String(date.prefix(10))
        }
        return date
    }

    var postName: String {
        for key in ["sourceTitle", "browserTitle"] {
            if let name = values[key], !name.isEmpty { return name }
        }
        return xPostHandle ?? L10n.text("X 推文")
    }

    // The waterfall uses estimates to distribute records. SwiftUI sizes the actual text.
    func postCardHeight(_ width: CGFloat) -> CGFloat {
        func textHeight(_ text: String, inset: CGFloat = 24, limit: Int? = nil) -> CGFloat {
            let columns = max(1, Int((width - inset) / 7))
            var lines = 1
            var column = 0
            for scalar in text.unicodeScalars {
                if let limit, lines >= limit { break }
                if scalar == "\n" {
                    lines += 1
                    column = 0
                } else {
                    let units = scalar.isASCII ? 1 : 2
                    if column > 0, column + units > columns {
                        lines += 1
                        column = 0
                    }
                    column += units
                }
            }
            return CGFloat(lines) * 21
        }

        let profile = webResource == .profile
        let post = xPost
        let multiple = (post?.media.count ?? 0) > 1
        let limit = multiple ? ControlMetrics.postPreviewLines : nil
        var height = profile ? 206 + textHeight(profileBio) : 126 + textHeight(postText, limit: limit)
        height += multiple ? max(0, width - 24) / ControlMetrics.postPreviewAspect : coverHeight(width)
        if profile {
            if !value("meta.location").isEmpty { height += 19 }
            if values["meta.website"] != nil { height += 19 }
        }
        if let caption = postCaption { height += textHeight(caption, limit: multiple ? 2 : nil) }
        if let quote = post?.quote {
            let limited = multiple || (quote.media?.count ?? 0) > 1
            height += 50 + textHeight(quote.text, inset: 42, limit: limited ? ControlMetrics.postQuoteLines : nil)
            if quote.media?.isEmpty == false || post?.quoteImage == true {
                height += ControlMetrics.postPreviewListSize.height
            }
        }
        if !value("insight").isEmpty { height += 54 }
        if values["resourceLinks"] != nil || projectID != nil || values["webSuggestions"] != nil { height += 24 }
        return height
    }

    func postProjectLabel(in projects: [WorkspaceRecord]) -> String? {
        let linked = resourceProjects
        let keys = linked.isEmpty ? Set(webSuggestions.map(\.id)) : linked
        guard !keys.isEmpty, let first = projects.first(where: { keys.contains($0.id.key) }) else { return nil }
        let label = linked.isEmpty ? L10n.text("建议关联 ") : L10n.text("已关联 ")
        return label + first.title + (keys.count > 1 ? L10n.text(" 等 %@ 个项目", "\(keys.count)") : "")
    }

    var postCaption: String? {
        for key in ["providerTitle", "title"] {
            if let text = values[key], !text.isEmpty, text != postName { return text }
        }
        return nil
    }
}

struct XCardStatus: View {
    let row: WorkspaceRecord

    var body: some View {
        if row.needsWebWork { RecallLoading(row.webStatus).controlSize(.mini) }
        if row.webFailureStage != nil {
            Glyph("exclamationmark.circle", 13).foregroundStyle(Palette.warning).recallHelp(row.webStatus)
        }
        Text("𝕏").font(ContentFont.title).foregroundStyle(Palette.ink).accessibilityLabel("X")
    }
}

struct XCardInsights: View {
    let model: Workbench
    let row: WorkspaceRecord
    let layout: CollectionLayout

    var body: some View {
        let insight = row.value("insight")
        if !insight.isEmpty || row.awaitingExcerpt {
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Glyph("sparkles", 12).foregroundStyle(Palette.focus)
                RecallGeneratedText(text: insight, generated: !insight.isEmpty, loading: row.awaitingExcerpt,
                                    lines: layout == .list ? 1 : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(ContentFont.caption).foregroundStyle(Palette.secondary)
            .recallHelp(insight.isEmpty ? row.webStatus : L10n.text("AI 摘要 · ") + insight)
        }
        if let project = row.postProjectLabel(in: model.projects) {
            RecallLabel(project, symbol: "Folder", size: 12)
                .font(ContentFont.caption).foregroundStyle(Palette.nav).lineLimit(1).recallHelp(project)
        }
    }
}

struct XCardText: View {
    @Environment(\.recallTheme) private var theme
    let text: String
    let expanded: Bool
    var lines: Int?

    var body: some View {
        if expanded {
            Text(XPostCard.linked(text)).font(ContentFont.body).lineSpacing(ControlMetrics.collectionLineSpacing)
                .textSelection(.enabled)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        } else {
            let excerpt = lines == nil ? text : String(text.prefix(512))
            Text(XPostCard.linked(excerpt, interactive: false, tint: theme.link)).font(ContentFont.body).lineSpacing(4)
                .lineLimit(lines).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct XPostCard: View {
    let model: Workbench
    let row: WorkspaceRecord
    // The detail and spacebar preview share the same expanded presentation.
    var layout: CollectionLayout?
    var introduction: CollectionReaderContext?
    var imagesLoaded: (() -> Void)?
    @State private var images = [String: NSImage]()
    @State private var inlineMedia = false
    @State private var needsRemainingMedia = false

    private var expanded: Bool { layout == nil }

    var body: some View {
        let post = row.xPost
        let hasThreadMedia = expanded && post?.thread.contains { $0.media?.isEmpty == false } == true
        let compact = !hasThreadMedia && !needsRemainingMedia
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if expanded, let handle = row.xPostHandle, let url = URL(string: "https://x.com/" + handle.dropFirst()) {
                    RecallLink(destination: url) { author }
                } else { author }
                Spacer(minLength: 0)
                XCardStatus(row: row)
            }
            .padding(.trailing, expanded ? 0 : 24)
            if let caption = row.postCaption {
                if expanded {
                    RecordTitle(model: model, row: row, displayTitle: caption)
                } else {
                    Text(verbatim: caption).font(ContentFont.heading)
                        .lineLimit((post?.media.count ?? 0) > 1 ? 2 : nil).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let introduction {
                introduction.padding(.vertical, ControlMetrics.collectionReaderGap / 2)
            }
            if let post {
                content(row.postText, media: post.media, link: row.postLink)
            } else if !row.postText.isEmpty {
                XCardText(text: row.postText, expanded: expanded)
            } else {
                Text(verbatim: row.webFailureStage ?? row.value("url")).font(ContentFont.caption)
                    .foregroundStyle(Palette.muted).lineLimit(2).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let quote = post?.quote {
                part(quote, quoted: true, limitText: (post?.media.count ?? 0) > 1)
                    .padding(9).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.section, in: RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
                    .overlay(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius).strokeBorder(Palette.outline))
            }
            if expanded, let post {
                statistics(post.statistics)
            } else if let layout {
                XCardInsights(model: model, row: row, layout: layout)
            }
            if !expanded { footer }
            if let thread = post?.thread, !thread.isEmpty {
                if expanded {
                    Text(L10n.text("串文 · %@ 条相关推文", "\(thread.count)")).font(ContentFont.heading).foregroundStyle(Palette.secondary)
                    ForEach(thread) { item in
                        Divider()
                        part(item, quoted: false)
                    }
                } else {
                    RecallLabel(L10n.text("串文 · %@ 条", "\(thread.count)"), symbol: "text.alignleft")
                        .font(ContentFont.caption).foregroundStyle(Palette.muted)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: "\(row.id.key)-\(row.revision)-\(compact)") {
            defer { if !Task.isCancelled { imagesLoaded?() } }
            guard let post, post.avatar || post.quoteImage || !post.media.isEmpty || hasThreadMedia,
                  let reader = model.workspace.collectionReader as? any XPostImageReading else {
                images = [:]
                return
            }
            let bytes = try? await reader.postImages(for: row.id, revision: row.revision, compact: compact)
            guard !Task.isCancelled else { return }
            images = bytes?.compactMapValues { NSImage(data: $0) } ?? [:]
        }
    }

    private var author: some View {
        HStack(spacing: 8) {
            Group {
                if let avatar = images["avatar"] {
                    Image(nsImage: avatar).resizable().scaledToFill()
                } else {
                    Text(verbatim: String(row.postName.drop(while: { $0 == "@" }).prefix(1)).uppercased())
                        .font(ContentFont.title).foregroundStyle(Palette.focus)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Palette.action)
                }
            }
            .frame(width: 32, height: 32).clipShape(Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: row.postName).font(expanded ? ContentFont.panelTitle : ContentFont.heading)
                    .foregroundStyle(Palette.ink)
                let handle = row.xPostHandle == row.postName ? nil : row.xPostHandle
                let date = expanded && !row.postDate.isEmpty ? row.postDate : nil
                let labels = [handle, date].compactMap { $0 }
                if !labels.isEmpty {
                    Text(verbatim: labels.joined(separator: " · ")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                }
            }.lineLimit(expanded ? nil : 1)
        }
    }

    @ViewBuilder private func content(_ text: String, media items: [XPostSupplement.Media], link: URL?) -> some View {
        if items.count > 1 {
            if expanded, items.contains(where: { $0.beforeParagraph != nil }) {
                RecallButton(inlineMedia ? L10n.text("收起图文") : L10n.text("按原文位置展开配图")) {
                    if items.count > 4 { needsRemainingMedia = true }
                    inlineMedia.toggle()
                }.buttonStyle(FlatButton(.compact))
            }
            if expanded && inlineMedia {
                fullContent(text, media: items, link: link)
            } else {
                mediaContent(text, items: items, link: link, quoted: false)
            }
        } else if expanded || items.contains(where: { $0.beforeParagraph != nil }) {
            fullContent(text, media: items, link: link)
        } else if !items.isEmpty {
            mediaContent(text, items: items, link: link, quoted: false)
        } else if !text.isEmpty {
            XCardText(text: text, expanded: expanded)
        }
    }

    @ViewBuilder private func mediaContent(_ text: String, items: [XPostSupplement.Media], link: URL?,
                                           quoted: Bool) -> some View {
        let lines = quoted ? ControlMetrics.postQuoteLines : items.count > 1 ? ControlMetrics.postPreviewLines : nil
        let preview = XPostMediaPreview(items: items, images: images, link: link, expanded: expanded, quoted: quoted) {
            needsRemainingMedia = true
        }
        if !expanded && (layout == .list || quoted) {
            HStack(alignment: .top, spacing: 8) {
                if !text.isEmpty { XCardText(text: text, expanded: false, lines: lines) }
                preview.frame(width: ControlMetrics.postPreviewListSize.width,
                              height: ControlMetrics.postPreviewListSize.height)
            }
        } else {
            if !text.isEmpty { XCardText(text: text, expanded: expanded, lines: lines) }
            if expanded {
                preview
            } else {
                let aspect = items.count > 1 ? ControlMetrics.postPreviewAspect : row.collectionAspect ?? 1.4
                preview.aspectRatio(aspect, contentMode: .fit)
            }
        }
    }

    enum ReadingBlock {
        case text(String)
        case image(XPostSupplement.Media)
    }

    static func readingBlocks(_ body: String, media: [XPostSupplement.Media]) -> [ReadingBlock] {
        let paragraphs = body.components(separatedBy: "\n\n")
        var result = [ReadingBlock]()
        var start = 0
        for item in media {
            let end = min(paragraphs.count, max(start, item.beforeParagraph ?? paragraphs.count))
            if end > start {
                let text = paragraphs[start..<end].joined(separator: "\n\n")
                if !text.isEmpty { result.append(.text(text)) }
            }
            result.append(.image(item))
            start = end
        }
        if start < paragraphs.count, !body.isEmpty {
            result.append(.text(paragraphs[start...].joined(separator: "\n\n")))
        }
        return result
    }

    private func fullContent(_ body: String, media: [XPostSupplement.Media], link: URL?) -> some View {
        let blocks = Self.readingBlocks(body, media: media)
        return ForEach(blocks.indices, id: \.self) { index in
            switch blocks[index] {
            case .text(let content):
                XCardText(text: content, expanded: expanded)
            case .image(let item):
                if let image = images[item.id] {
                    if expanded, item.kind != .photo, let link {
                        RecallLink(destination: link) { fullImage(item, image) }.recallHelp(L10n.text("在 X 中播放"))
                    } else {
                        fullImage(item, image)
                    }
                }
            }
        }
    }

    private func fullImage(_ item: XPostSupplement.Media, _ image: NSImage) -> some View {
        XPostMediaTile(item: item, image: image, fit: true)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if !row.postDate.isEmpty { Text(verbatim: row.postDate).recallHelp(row.value("meta.published")) }
            if !row.stars.isEmpty { Text(row.stars).foregroundStyle(Palette.gold) }
            Spacer(minLength: 0)
            CollectionTime(row: row)
        }.font(ContentFont.caption).foregroundStyle(Palette.muted).lineLimit(1)
    }

    @ViewBuilder private func part(_ item: XPostPart, quoted: Bool, limitText: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            let label = item.name + "  @" + item.handle
            if expanded, let url = item.permalink {
                RecallLink(label + (item.date.map { " · " + $0.prefix(10) } ?? ""), destination: url)
            } else {
                Text(verbatim: label).font(ContentFont.heading).foregroundStyle(Palette.ink)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
            if let media = item.media, media.count > 1 || (!expanded && !media.isEmpty) {
                mediaContent(item.text, items: media, link: item.permalink, quoted: quoted)
            } else if limitText && !expanded {
                XCardText(text: item.text, expanded: false, lines: ControlMetrics.postQuoteLines)
            } else {
                fullContent(item.text, media: item.media ?? [], link: item.permalink)
            }
            if quoted, item.media == nil, let image = images["quote"] {
                Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: expanded ? 360 : 118)
                    .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
            }
        }.font(ContentFont.record).foregroundStyle(Palette.secondary)
    }

    private func statistics(_ metrics: [String: Int]) -> some View {
        let labels = [("replies", L10n.text("回复")), ("reposts", L10n.text("转发")), ("quotes", L10n.text("引用")), ("likes", L10n.text("点赞")), ("views", L10n.text("浏览"))]
        return Flow(spacing: 12, vertical: 5) {
            ForEach(labels, id: \.0) { key, label in
                if let count = metrics[key] {
                    Text(count.formatted() + " " + label).monospacedDigit()
                }
            }
        }.font(ContentFont.caption).foregroundStyle(Palette.muted)
    }

    static func frames(count: Int, size: CGSize) -> [CGRect] {
        let gap = min(ControlMetrics.postTileGap, min(size.width, size.height) / 4)
        let w = (size.width - gap) / 2
        let h = (size.height - gap) / 2
        switch count {
        case 1: return [CGRect(origin: .zero, size: size)]
        case 2: return [CGRect(x: 0, y: 0, width: w, height: size.height),
                        CGRect(x: w + gap, y: 0, width: w, height: size.height)]
        case 3: return [CGRect(x: 0, y: 0, width: w, height: size.height),
                        CGRect(x: w + gap, y: 0, width: w, height: h),
                        CGRect(x: w + gap, y: h + gap, width: w, height: h)]
        case 4...: return (0..<4).map { index in
            CGRect(x: CGFloat(index % 2) * (w + gap), y: CGFloat(index / 2) * (h + gap), width: w, height: h)
        }
        default: return []
        }
    }

    static func linked(_ text: String, interactive: Bool = true, tint: Color = ColorPreset.graphite.link) -> AttributedString {
        var result = AttributedString()
        var start = text.startIndex
        for token in text.matches(of: /https?:\/\/[^\s<>]+|@[a-zA-Z0-9_]{1,15}|#[\p{L}\p{N}\p{M}_]+/).prefix(256) {
            result += AttributedString(String(text[start..<token.range.lowerBound]))
            let value = String(token.output)
            var span = AttributedString(value)
            let target: String
            switch value.first {
            case "@": target = "https://x.com/" + value.dropFirst()
            case "#": target = "https://x.com/hashtag/" + value.dropFirst()
            default: target = value
            }
            if let url = URL(string: target), url.host != nil, url.user == nil, url.password == nil {
                if interactive { span.link = url }
                else { span.foregroundColor = tint }
            }
            result += span
            start = token.range.upperBound
        }
        result += AttributedString(String(text[start...]))
        return result
    }
}

/// Cards use the repository's four compact covers (one for a quote). In the
/// reader, display one complete image at a time and keep videos linked to X.
private struct XPostMediaPreview: View {
    let items: [XPostSupplement.Media]
    let images: [String: NSImage]
    let link: URL?
    let expanded: Bool
    let quoted: Bool
    let loadRemaining: () -> Void
    @State private var index = 0

    var body: some View {
        if expanded, !items.isEmpty {
            let position = min(index, items.count - 1)
            let item = items[position]
            VStack(spacing: 6) {
                let cover = XPostMediaTile(item: item, image: images[item.id], fit: true)
                    .frame(maxWidth: .infinity)
                    .frame(height: ControlMetrics.postPreviewHeight)
                    .background(Palette.canvas)
                    .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
                if item.kind != .photo, let link {
                    RecallLink(destination: link) { cover }.buttonStyle(FlatButton(.inline))
                        .recallHelp(L10n.text("在 X 中播放"))
                } else {
                    cover
                }
                HStack(spacing: 8) {
                    Text(verbatim: item.alt ?? (item.kind == .photo ? L10n.text("图片") : item.kind == .gif ? L10n.text("动图") : L10n.text("视频")))
                        .lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    IconButton("chevron.left", L10n.text("上一项媒体"), size: 12, box: .compact) { index = position - 1 }
                        .disabled(position == 0)
                    Text("\(position + 1) / \(items.count)").monospacedDigit().fixedSize()
                    IconButton("chevron.right", L10n.text("下一项媒体"), size: 12, box: .compact) {
                        let next = position + 1
                        if images[items[next].id] == nil { loadRemaining() }
                        index = next
                    }.disabled(position == items.count - 1)
                }
                .font(ContentFont.caption).foregroundStyle(Palette.secondary)
            }
        } else {
            GeometryReader { geometry in
                let count = quoted ? min(1, items.count) : items.count
                let frames = XPostCard.frames(count: count, size: geometry.size)
                ForEach(frames.indices, id: \.self) { index in
                    let frame = frames[index]
                    let item = items[index]
                    XPostMediaTile(item: item, image: images[item.id], fit: items.count == 1)
                        .frame(width: frame.width, height: frame.height).clipped()
                        .overlay(alignment: .bottomTrailing) {
                            if index == frames.count - 1, items.count > frames.count {
                                Text("+\(items.count - frames.count)").font(ContentFont.heading)
                                    .foregroundStyle(Palette.mediaInk).monospacedDigit()
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .background(Palette.mediaControl, in: Capsule()).padding(5)
                                    .accessibilityLabel(L10n.text("共 %@ 项媒体", "\(items.count)"))
                            }
                        }
                        .position(x: frame.midX, y: frame.midY)
                }
            }
            .background(Palette.action)
            .clipShape(RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
        }
    }
}

private struct XPostMediaTile: View {
    let item: XPostSupplement.Media
    let image: NSImage?
    let fit: Bool

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: fit ? .fit : .fill)
            } else {
                Color.clear
                if item.kind == .photo { Glyph("photo", 18).foregroundStyle(Palette.muted) }
            }
            if item.kind != .photo {
                Glyph("play.fill", 13).foregroundStyle(Palette.mediaInk)
                    .frame(width: 30, height: 30).background(Palette.mediaControl, in: Circle())
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.alt ?? (item.kind == .photo ? L10n.text("推文配图") : L10n.text("视频封面")))
    }
}
