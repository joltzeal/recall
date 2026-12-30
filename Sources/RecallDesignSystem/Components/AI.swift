import SwiftUI
import SwiftStreamingMarkdown

struct RecallAIComposer<Header: View, Tools: View>: View {
    @Environment(\.recallShortcuts) private var shortcuts
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    let placeholder: String
    var compact = false
    var canSend = true
    var sending = false
    var submitTitle = L10n.text("发送")
    let send: () -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let tools: () -> Tools
    @Environment(\.isEnabled) private var enabled

    private func submit() {
        guard enabled, canSend, !sending, !isComposingText() else { return }
        send()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
            header()
            RecallTextField(placeholder, text: $text, axis: .vertical, embedded: true)
                .lineLimit(compact ? AssistantTheme.compactLines : AssistantTheme.regularLines)
                .font(ContentFont.reading)
                .frame(minHeight: compact ? ControlMetrics.fieldHeight : ControlMetrics.tabBar, alignment: .topLeading)
                .focused(focus)
                .onSubmit(submit)
            HStack(spacing: ControlMetrics.labelSpacing) {
                tools()
                Spacer(minLength: 0)
                if sending {
                    RecallLoading(L10n.text("正在处理")).frame(width: ControlMetrics.fieldHeight)
                } else {
                    IconButton("arrow.up.circle.fill", submitTitle, size: ControlMetrics.compactHeight,
                               shortcut: shortcuts[.submit].hint, tint: Palette.primary, action: submit)
                        .recallShortcut(.submit)
                        .disabled(!canSend)
                }
            }.font(ContentFont.caption)
        }
        .padding(.horizontal, ControlMetrics.popoverInset)
        .padding(.vertical, ControlMetrics.inset)
        .recallInputGroup(highlighted: focus.wrappedValue)
    }
}

struct RecallAIAttachment: View {
    let title: String
    let symbol: String
    let preview: () -> Void
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: ControlMetrics.labelSpacing) {
            RecallButton(action: preview) {
                RecallLabel(title, symbol: symbol).padding(.vertical, ControlMetrics.inset)
            }
            .buttonStyle(FlatButton(.quiet))
            .accessibilityLabel(L10n.text("预览 ") + title).recallHelp(title)
            if let remove {
                IconButton("xmark", L10n.text("移除附件"), size: ControlMetrics.popoverInset,
                           box: .compact, action: remove)
            }
        }
        .padding(.horizontal, ControlMetrics.inset)
        .background(Palette.action, in: RoundedRectangle(cornerRadius: ControlMetrics.rowRadius))
        .frame(height: AssistantTheme.attachmentHeight)
    }
}

struct RecallAIConversation<Content: View>: View {
    var compact = false
    var horizontalInset: CGFloat = AssistantTheme.minimumConversationInset
    var target: UUID?
    var latest: (() -> Void)?
    @ViewBuilder let content: () -> Content
    @State private var following = true
    @Namespace private var bottom

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: compact ? ControlMetrics.inset : AssistantTheme.messageSpacing,
                           content: content)
                    .padding(.horizontal, horizontalInset)
                    .padding(.vertical, compact ? ControlMetrics.fieldVertical : AssistantTheme.transcriptInset)
                Color.clear.frame(height: ControlMetrics.hairline).id(bottom)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onChange(of: target, initial: true) { _, id in
                following = id == nil
                if let id {
                    proxy.scrollTo(id, anchor: .center)
                } else {
                    proxy.scrollTo(bottom, anchor: .bottom)
                }
            }
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { old, new in
                let distance = new.contentSize.height - new.visibleRect.maxY
                // Markdown, images and tool results can finish layout after the last token arrives.
                if old.contentSize != new.contentSize || old.containerSize != new.containerSize {
                    if following && target == nil && distance > 1 {
                        proxy.scrollTo(bottom, anchor: .bottom)
                    }
                } else {
                    following = distance < AssistantTheme.followThreshold
                }
            }
            .overlay(alignment: .bottom) {
                if target != nil || !following {
                    RecallButton(L10n.text("回到最新")) {
                        following = true
                        latest?()
                        proxy.scrollTo(bottom, anchor: .bottom)
                    }.buttonStyle(Pill())
                }
            }
        }
    }
}

struct RecallAIQuestion: View {
    let text: String

    var body: some View {
        Text(verbatim: text).font(ContentFont.reading).textSelection(.enabled)
            .padding(.horizontal, ControlMetrics.popoverInset).padding(.vertical, ControlMetrics.inset)
            .background(Palette.action, in: RoundedRectangle(cornerRadius: ControlMetrics.dropdownRadius))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

struct RecallAIActivity: View {
    let title: String
    let steps: [String]

    var body: some View {
        RecallAIRunActivity(title: title, running: true) {
            ForEach(steps.indices, id: \.self) { index in
                Text(verbatim: steps[index]).font(ContentFont.caption).foregroundStyle(Palette.secondary)
            }
        }
    }
}

struct RecallAIRunActivity<Content: View>: View {
    let title: String
    var detail = ""
    var symbol = "list.bullet"
    var running = false
    var warning = false
    @ViewBuilder let content: () -> Content

    @State private var expanded = false

    var body: some View {
        RecallButton { expanded.toggle() } label: {
            HStack(spacing: ControlMetrics.inset) {
                if running {
                    RecallLoading(title).controlSize(.small)
                } else {
                    Glyph(symbol, 13).foregroundStyle(warning ? Palette.gold : Palette.muted)
                }
                Text(verbatim: title).font(ContentFont.record)
                    .foregroundStyle(running ? Palette.ink : Palette.secondary)
                    .lineLimit(1).truncationMode(.middle)
                if !detail.isEmpty {
                    Text(verbatim: detail).font(ContentFont.caption).monospacedDigit().lineLimit(1)
                }
                DisclosureGlyph(open: expanded)
            }
            .foregroundStyle(Palette.muted)
            .frame(minHeight: ControlMetrics.compactHeight)
            .contentShape(Rectangle())
        }.buttonStyle(FlatButton(.quiet))
        if expanded {
            VStack(alignment: .leading, spacing: ControlMetrics.inset) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, ControlMetrics.panelInset)
                .overlay(alignment: .leading) { Palette.outline.frame(width: ControlMetrics.hairline) }
                .padding(.leading, ControlMetrics.labelSpacing)
        }
    }
}

struct RecallAIArtifact<Actions: View, Content: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.popoverInset) {
            HStack {
                VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                    Text(verbatim: title).font(ContentFont.heading).lineLimit(2)
                    if let detail {
                        Text(verbatim: detail).font(ContentFont.caption).foregroundStyle(Palette.secondary)
                    }
                }
                Spacer(minLength: 0)
                actions()
            }
            Divider()
            content()
        }
        .padding(ControlMetrics.popoverInset)
        .background(Palette.section, in: RoundedRectangle(cornerRadius: ControlMetrics.dropdownRadius))
    }
}

private struct ResponseSnapshot: Equatable, Sendable {
    let text: String
    let streaming: Bool
    let config: MarkdownRenderConfig

    func render() async -> RenderableDocument {
        let options = MarkdownParseOption(speculativeRewrite: streaming, imageSupport: config.imageConfig.enabled)
        let parsed = await MarkdownParserImpl().parse(text: text, option: options)
        return await RenderableDocument(document: parsed.document, config: config)
    }
}

private struct ResponseActions: MarkdownListener {
    let failed: @MainActor @Sendable (String) -> Void

    @MainActor func onTableCopyTap(content: String) async {
        NSPasteboard.general.clearContents()
        if !NSPasteboard.general.setString(content, forType: .string) { failed(L10n.text("复制失败。")) }
    }

    @MainActor func onTableDownloadTap(content: String) async {
        guard let url = RecallFilePanel.save(name: "table.md", title: L10n.text("导出 Markdown 正文")) else { return }
        do {
            try content.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            failed(L10n.text("导出失败，请检查保存位置。"))
        }
    }

    func onRender(markdown: RenderableDocument) async {}
    func onContextMenuAppear(id: String, selectedContent: String) async {}
    func onContextMenuTap(id: String, selectedContent: String) async {}
    func onImageTap(image: MarkdownImage) async {}
}

struct RecallAIResponse<Actions: View>: View {
    private let text: String
    private let streaming: Bool
    private let actions: (() -> Actions)?
    @State private var copied = false
    @State private var issue: String?
    @State private var document = RenderableDocument.empty
    @Environment(\.recallTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(text: String, streaming: Bool = false) where Actions == EmptyView {
        self.text = text
        self.streaming = streaming
        actions = nil
    }

    init(text: String, @ViewBuilder actions: @escaping () -> Actions) {
        self.text = text
        streaming = false
        self.actions = actions
    }

    var body: some View {
        let config = AssistantTheme.markdown(theme, animate: streaming && !reduceMotion)
        let snapshot = ResponseSnapshot(text: text, streaming: streaming, config: config)
        let listener = ResponseActions { issue = $0 }
        let response = DocumentView(renderableDocument: document, config: config, listener: listener)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                ["https", "http"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
            })
            .task(id: snapshot) {
                let rendered = await snapshot.render()
                guard !Task.isCancelled else { return }
                document = rendered
            }
        if let issue {
            Text(verbatim: issue).font(ContentFont.caption).foregroundStyle(Palette.warning)
                .task(id: issue) {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    self.issue = nil
                }
        }
        if let actions {
            HoverActions(alignment: .bottomLeading) { _ in
                response.padding(.bottom, ControlMetrics.quickHeight)
            } actions: {
                HStack(spacing: ControlMetrics.labelSpacing) {
                    IconButton(copied ? "checkmark" : "doc.on.doc", copied ? L10n.text("已复制") : L10n.text("复制回答")) {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(text, forType: .string)
                    }
                    actions()
                }.font(ContentFont.caption)
            }
            .task(id: copied) {
                guard copied else { return }
                try? await Task.sleep(for: .seconds(1.5))
                copied = false
            }
        } else {
            response
        }
    }
}
