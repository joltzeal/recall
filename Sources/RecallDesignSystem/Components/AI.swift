import SwiftUI
import ShadcnUI
import AIElementsUI

struct RecallAIComposer<Header: View, Tools: View>: View {
    @Environment(\.recallShortcuts) private var shortcuts
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    let placeholder: String
    var compact = false
    var canSend = true
    var sending = false
    var stop: (() -> Void)?
    var submitTitle = L10n.text("发送")
    let send: () -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let tools: () -> Tools
    @Environment(\.isEnabled) private var enabled
    @Environment(\.recallTheme) private var theme

    private func submit() {
        guard enabled, canSend, !sending, stop == nil, !isComposingText() else { return }
        send()
    }

    var body: some View {
        let style = AssistantTheme.prompt(compact: compact, preset: theme)
        if compact {
            compactComposer(style)
        } else {
            AIPromptInput(text: $text, placeholder: placeholder, status: sending ? .submitted : .ready,
                          style: style, allowsEmptyTextSubmission: canSend, onSubmit: submit,
                          header: header, tools: tools, trailing: { EmptyView() })
                .font(ContentFont.caption)
                .background {
                    RecallButton(submitTitle, action: submit)
                        .recallShortcut(.submit)
                        .disabled(!canSend || sending).hidden()
                }
        }
    }

    private func compactComposer(_ style: AIPromptInputStyle) -> some View {
        VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
            header()
            // Pass focus to the native editor itself, including in non-activating panels.
            ShadcnPlainTextEditor(text: $text, placeholder: placeholder,
                                  minHeight: style.minTextHeight, maxHeight: style.maxTextHeight,
                                  textColor: style.textColor, placeholderColor: style.placeholderColor,
                                  focus: focus, onSubmit: submit)
                .accessibilityLabel(placeholder)
            HStack(spacing: ControlMetrics.labelSpacing) {
                tools()
                Spacer(minLength: 0)
                if let stop {
                    ShadcnButton(icon: "stop.fill", variant: .primary, size: .iconSM, action: stop)
                        .clipShape(Circle()).accessibilityLabel(L10n.text("停止")).recallHelp(L10n.text("停止"))
                } else if sending {
                    RecallLoading(L10n.text("正在处理")).frame(width: ControlMetrics.fieldHeight)
                } else {
                    ShadcnButton(icon: AIPromptIcon.submit, variant: .primary, size: .iconSM, action: submit)
                        .clipShape(Circle()).recallShortcut(.submit)
                        .accessibilityLabel(submitTitle).recallHelp(submitTitle, shortcut: shortcuts[.submit].hint)
                        .disabled(!canSend)
                }
            }.font(ContentFont.caption)
        }
        .padding(.horizontal, style.textFieldHorizontalPadding)
        .padding(.vertical, style.footerPadding)
        .recallInputGroup(highlighted: focus.wrappedValue)
    }
}

struct RecallAIAttachment: View {
    let title: String
    let symbol: String
    let preview: () -> Void
    var remove: (() -> Void)?
    @State private var icon: Image?
    @Environment(\.recallTheme) private var theme

    var body: some View {
        AIAttachmentChip(filename: title, image: icon, onRemove: remove)
            .task(id: [symbol, theme.id]) { icon = AssistantTheme.attachmentIcon(symbol, tint: theme.focus) }
            .overlay {
                RecallButton(action: preview) {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(FlatButton(.quiet)).accessibilityLabel(L10n.text("预览 ") + title).recallHelp(title)
                .padding(.trailing, remove == nil ? 0 : ControlMetrics.quickHeight)
            }
            .frame(height: AssistantTheme.attachmentHeight)
    }
}

struct RecallAIConversation<Content: View>: View {
    let count: Int
    let length: Int
    var compact = false
    var target: AnyHashable?
    var latest: (() -> Void)?
    @ViewBuilder let content: () -> Content

    var body: some View {
        let style = AssistantTheme.transcript(compact: compact)
        if let target {
            // Explicit history jumps and draft reviews own the scroll position until dismissed.
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: style.itemSpacing, content: content)
                        .padding(.vertical, style.verticalPadding)
                }
                .onChange(of: target, initial: true) { _, id in proxy.scrollTo(id, anchor: .center) }
                .onChange(of: count) { _, _ in proxy.scrollTo(target, anchor: .center) }
                .overlay(alignment: .bottom) {
                    if let latest {
                        RecallButton(L10n.text("回到最新"), action: latest).buttonStyle(Pill())
                    }
                }
            }
        } else {
            AIConversation(token: .init(itemCount: count, streamLength: length), style: style, content: content)
        }
    }
}

struct RecallAIQuestion: View {
    let text: String

    var body: some View {
        AIMessage(.user) {
            AIMessageContent { Text(verbatim: text).textSelection(.enabled) }
        }
    }
}

struct RecallAIActivity: View {
    let title: String
    let steps: [String]

    var body: some View {
        AITask(title: title, defaultOpen: false) {
            ForEach(steps.indices, id: \.self) { index in
                AITaskItem(steps[index])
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

    var body: some View {
        ShadcnDisclosure(spacing: ControlMetrics.inset) { expanded in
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
                ShadcnDisclosureChevron(isOpen: expanded, size: 12)
            }
            .foregroundStyle(Palette.muted)
            .frame(minHeight: ControlMetrics.compactHeight)
            .contentShape(Rectangle())
        } content: {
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
        AIArtifact(title: title, description: detail, actions: actions, content: content)
    }
}

struct RecallAICode: View {
    let language: String
    let code: String
    var streaming = false

    var body: some View {
        AICodeBlock(code: code, language: language, isStreaming: streaming, usesPaletteColors: true)
    }
}

struct RecallAIResponse<Content: View, Actions: View>: View {
    let text: String
    @ViewBuilder let content: () -> Content
    @ViewBuilder let actions: () -> Actions
    @State private var copied = false

    var body: some View {
        HoverActions(alignment: .bottomLeading) { _ in
            content().frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, ControlMetrics.quickHeight)
        } actions: {
            AIMessageActions {
                AIMessageAction(systemImage: copied ? "checkmark" : "doc.on.doc", tooltip: copied ? L10n.text("已复制") : L10n.text("复制回答")) {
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
    }
}
