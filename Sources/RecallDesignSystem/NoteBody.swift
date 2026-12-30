import AppKit
import SwiftUI
import RecallContracts

struct NoteBody: View {
    let session: NoteEditSession
    let workspace: Workspace
    let feature: Feature
    var focused: FocusState<String?>.Binding
    let canSplit: Bool
    let inset: CGFloat
    let readingMetrics: Metrics?

    private var values: Values { session.draft.values }
    private var image: Data? { session.draft.image }
    private var recognition: (any ImageRecognition)? { workspace.recognition }
    private var commands: NoteCommands { session.commands }
    @State private var document: NoteMarkdown?
    @State private var proposal: String?
    @State private var error: String?
    @State private var operation: Operation?
    @State private var loaded: Data?
    @State private var thumbnail: NSImage?
    @State private var zoom = false
    @State private var retry = 0
    @State private var failedImage = false

    private struct ParseRequest: Equatable {
        let source: String
        let preview: Bool
    }

    private enum Action {
        case generate(Int), recognize
        case paste([CollectionInput], NSRange)
    }

    private struct Operation {
        let id = UUID()
        let action: Action
        let source: Values
        let image: Data?
    }

    private struct ImageRequest: Equatable {
        let id: String?
        let retry: Int
    }

    private var text: Binding<String> {
        Binding(get: { values["body"] ?? "" }, set: { session.draft.values["body"] = $0 })
    }

    private var split: Bool { canSplit && (proposal != nil || session.mode == .split) }
    private var reading: Bool { proposal == nil ? session.mode == .preview : !canSplit }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                editor
                if split {
                    Palette.divider.frame(width: ControlMetrics.hairline)
                    rendered
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            if operation != nil || error != nil || image != nil || values["imageID"] != nil {
                HStack(spacing: 6) {
                    if operation != nil {
                        status
                    } else if let error {
                        Text(error).foregroundStyle(Palette.warning).lineLimit(2).recallHelp(error)
                        IconButton("X", L10n.text("关闭提示"), size: 12, box: .compact) { self.error = nil }
                    } else {
                        screenshot
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                .padding(.horizontal, inset)
                .buttonStyle(FlatButton(.compact)).font(ContentFont.caption)
                .foregroundStyle(Palette.secondary)
            }
        }
        .noteFileLinks(files)
        .onChange(of: session.templateRequest) { _, index in
            guard let index else { return }
            session.templateRequest = nil
            if operation == nil, feature.templates.indices.contains(index) { begin(.generate(index)) }
        }
        .onChange(of: canSplit) { _, available in
            if !available && session.mode == .split { session.mode = .edit }
        }
        .task(id: ParseRequest(source: text.wrappedValue, preview: reading)) {
            let source = text.wrappedValue
            guard document?.source != source else { return }
            if document != nil && !reading {
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            }
            let parsed = await Task.detached(priority: .userInitiated) { NoteMarkdown(source) }.value
            guard !Task.isCancelled, source == text.wrappedValue else { return }
            document = parsed
        }
        .task(id: ImageRequest(id: values["imageID"], retry: retry)) { await loadImage() }
        .task(id: operation?.id) { [operation] in
            guard let pending = operation, !Task.isCancelled, self.operation?.id == pending.id else { return }
            await perform(pending)
        }
        .onChange(of: reading) { _, showing in
            focused.wrappedValue = showing ? nil : "body"
        }
        .onChange(of: values) { _, updated in
            guard let operation, updated != operation.source else { return }
            finish()
            error = L10n.text("内容已变化，输入已保留。请重试。")
        }
        .onDisappear { finish() }
    }

    private var files: NoteFiles {
        NoteFiles(record: session.draft.id, archive: workspace.noteArchive, pending: session.draft.noteFiles)
    }

    private func paste(_ inputs: [CollectionInput], _ range: NSRange) {
        guard operation == nil else { return }
        begin(.paste(inputs, range))
    }

    private var editor: some View {
        Group {
            if session.mode == .inline && !reading {
                NoteInlineDocument(text: text, document: document, files: files, commands: commands,
                                   focused: focused, inset: inset, busy: session.processing || session.locked,
                                   paste: paste)
            } else {
                sourceEditor
            }
        }
        .overlay { if !reading { NoteToolOverlay(commands: commands) } }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sourceEditor: some View {
        NoteTextEditor(text: text, document: document, commands: commands, focused: focused, inset: inset, pasteFiles: paste)
            .opacity(reading ? 0 : 1).allowsHitTesting(!reading).accessibilityHidden(reading)
            .disabled(reading)
            .overlay(alignment: .topLeading) {
                if reading {
                    rendered
                } else if text.wrappedValue.isEmpty {
                    Text(L10n.text("写点什么…")).font(ContentFont.reading).foregroundStyle(Palette.muted)
                        .padding(.top, ControlMetrics.noteVerticalInset).padding(.leading, inset)
                        .allowsHitTesting(false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var rendered: some View {
        let content = proposal ?? text.wrappedValue
        let layout = proposal == nil ? readingMetrics : nil
        return ScrollView {
            VStack(alignment: .leading, spacing: NoteTheme.paragraphGap) {
                if let layout, let title = values["title"], !title.isEmpty {
                    Text(verbatim: title)
                        .font(layout.short ? NoteTheme.compactTitle : NoteTheme.title)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, NoteTheme.titleGap - NoteTheme.paragraphGap)
                }
                if !content.isEmpty {
                    if let proposal {
                        NoteDocumentView(text: proposal, files: files)
                    } else if let document {
                        NoteMarkdownPreview(document: document, files: files) { marker, done in
                            guard !session.locked, !session.confirming, !session.processing,
                                  !session.generating, !NoteEditSession.composing(in: session.window) else { return }
                            commands.setTask(in: document.source, marker: marker, done: done)
                        }
                        // While checking off a task, keep the loaded images and viewport alive.
                        // Split editing can remove attachments, so it needs a fresh loader.
                        .id(document.hasImages)
                        .id(reading ? nil : document.id)
                    } else {
                        RecallLoading(L10n.text("正在排版笔记")).controlSize(.small)
                    }
                } else if thumbnail == nil {
                    Text(L10n.text("暂无正文")).foregroundStyle(Palette.muted)
                }
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFit().accessibilityLabel(L10n.text("笔记截图"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, layout?.noteReadingInset ?? inset)
            .padding(.top, layout?.top ?? ControlMetrics.noteVerticalInset)
            .padding(.bottom, layout == nil ? ControlMetrics.noteVerticalInset : ControlMetrics.readingBottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .transaction { $0.animation = nil }
        .accessibilityLabel(proposal == nil ? L10n.text("Markdown 预览") : L10n.text("整理预览"))
    }

    @ViewBuilder private var status: some View {
        if let proposal {
            Text(L10n.text("整理预览")).foregroundStyle(Palette.ink)
            Spacer()
            RecallButton(L10n.text("放弃")) { finish() }
            RecallButton(L10n.text("采用正文")) {
                guard let operation, valid(operation) else { finish(); return }
                text.wrappedValue = proposal
                session.mode = .edit
                finish()
            }.foregroundStyle(Palette.ink)
        } else if let operation {
            switch operation.action {
            case .recognize: RecallLoading(L10n.text("正在识别文字"), showsLabel: true)
            case .paste: RecallLoading(L10n.text("正在粘贴"), showsLabel: true)
            case .generate: RecallLoading(L10n.text("正在整理"), showsLabel: true)
            }
            Spacer()
            RecallButton(L10n.text("取消")) { finish() }
        }
    }

    @ViewBuilder private var screenshot: some View {
        if let bitmap = thumbnail {
            RecallButton { zoom = true } label: {
                Image(nsImage: bitmap).resizable().scaledToFill()
                    .frame(width: 30, height: 24).clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .buttonStyle(FlatButton(.fitted)).recallHelp(L10n.text("查看截图")).accessibilityLabel(L10n.text("查看截图"))
            .recallContextMenu {
                RecallButton(L10n.text("识别文字")) { begin(.recognize) }.disabled(recognition == nil)
                RecallButton(L10n.text("移除截图"), role: .destructive) {
                    session.draft.image = nil
                    loaded = nil
                    thumbnail = nil
                    session.draft.values["imageID"] = nil
                }
            }
            .recallPopover(isPresented: $zoom, arrowEdge: .top) {
                Image(nsImage: bitmap).resizable().scaledToFit().frame(width: 410, height: 260).padding(8)
            }
        } else if failedImage {
            IconButton("arrow.clockwise", L10n.text("重试读取截图"), tint: Palette.warning) { retry += 1 }
        } else {
            RecallLoading(L10n.text("正在读取截图")).controlSize(.mini).frame(width: 30, height: 24)
        }
    }

    private func loadImage() async {
        failedImage = false
        loaded = nil
        thumbnail = nil
        if let image {
            thumbnail = NSImage(data: image)
            failedImage = thumbnail == nil
            if retry == 0, session.takeAutomaticRecognition(), !failedImage,
               text.wrappedValue.isEmpty, operation == nil, recognition != nil { begin(.recognize) }
        } else if let raw = values["imageID"] {
            guard let key = UUID(uuidString: raw), let archive = workspace.noteArchive else { failedImage = true; return }
            let data = try? await archive.image(for: session.draft.id, key: key)
            guard !Task.isCancelled, values["imageID"] == raw, image == nil else { return }
            loaded = data
            thumbnail = data.flatMap(NSImage.init(data:))
            failedImage = thumbnail == nil
        }
    }

    private func begin(_ action: Action) {
        guard !NoteEditSession.composing(in: session.window) else { return }
        error = nil
        session.processing = true
        operation = Operation(action: action, source: values, image: image)
    }

    private func finish() {
        session.processing = false
        proposal = nil
        operation = nil
    }

    private func valid(_ pending: Operation) -> Bool {
        guard !Task.isCancelled, operation?.id == pending.id else { return false }
        guard values == pending.source, image == pending.image, !NoteEditSession.composing(in: session.window) else {
            error = L10n.text("内容已变化，输入已保留。请重试。")
            return false
        }
        return true
    }

    private func perform(_ pending: Operation) async {
        defer { if !Task.isCancelled && operation?.id == pending.id && proposal == nil { finish() } }
        do {
            switch pending.action {
            case .generate(let index):
                guard let provider = workspace.ai else { throw WorkspaceError.invalid(L10n.text("请先配置 AI 服务。")) }
                let result = try await feature.templates[index].generate(using: provider, values: pending.source, includeReference: false)
                guard valid(pending) else { return }
                proposal = result
            case .paste(let inputs, let range):
                let items = try await NotePaste.read(inputs)
                guard valid(pending), let editor = commands.editor, editor.isEditable else { return }
                let links = items.map(\.markdown).joined(separator: "\n\n")
                for item in items { session.draft.noteFiles[item.key] = .pasted(item.file) }
                finish()
                editor.insertText(links, replacementRange: range)
            case .recognize:
                guard let recognition, let data = pending.image ?? loaded else { throw WorkspaceError.unavailable }
                let result = try await recognition.recognize(data)
                guard valid(pending) else { return }
                guard !result.isEmpty else { throw WorkspaceError.invalid(L10n.text("未识别出文字，可以直接保存图片。")) }
                let body = text.wrappedValue
                if !body.contains(result) {
                    text.wrappedValue = body.isEmpty ? result : body + "\n\n" + result
                }
                session.mode = .edit
            }
        } catch {
            if !Task.isCancelled && operation?.id == pending.id {
                self.error = (error as? WorkspaceError)?.localizedDescription ?? L10n.text("处理失败，输入已保留。")
            }
        }
    }
}

struct NoteImage: View {
    let record: RecordID
    let imageID: UUID
    let archive: any NoteArchive
    @State private var bitmap: NSImage?
    @State private var failed = false
    @State private var expanded = false
    @State private var retry = 0

    private struct Request: Hashable {
        let record: RecordID
        let image: UUID
        let retry: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let bitmap {
                RecallButton { expanded.toggle() } label: {
                    Image(nsImage: bitmap).resizable().scaledToFit().frame(maxHeight: expanded ? nil : 230)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(FlatButton(.fitted)).recallHelp(L10n.text("切换截图大小"))
            } else if failed {
                HStack {
                    Text(L10n.text("无法显示截图")).foregroundStyle(Palette.warning)
                    RecallButton(L10n.text("重试")) { retry += 1 }.buttonStyle(FlatButton(.compact))
                }
            }
        }
        .padding(.bottom, bitmap != nil || failed ? 12 : 0)
        .preference(key: LoadingActivity.self, value: bitmap == nil && !failed ? L10n.text("正在读取截图") : nil)
        .task(id: Request(record: record, image: imageID, retry: retry)) {
            bitmap = nil
            failed = false
            expanded = false
            let data = try? await archive.image(for: record, key: imageID)
            guard !Task.isCancelled else { return }
            bitmap = data.flatMap(NSImage.init(data:))
            failed = bitmap == nil
        }
    }
}
