import AppKit
import SwiftUI
import RecallContracts

private extension NSWindow {
    var viewerBounds: (content: CGSize, screen: CGSize?) {
        let content = contentLayoutRect.size
        let size = content.width > 0 && content.height > 0 ? content : contentView?.bounds.size ?? .zero
        return (size, (screen ?? NSScreen.main)?.visibleFrame.size)
    }
}

struct CollectionViewer: View {
    let model: Workbench
    let rows: [WorkspaceRecord]
    let start: RecordID
    let close: () -> Void
    @State private var layout: CollectionViewerLayout?
    @State private var availableSize: CGSize?

    private var initialSize: CGSize {
        // A capture panel or a sheet in another workspace may be key.
        let candidates = (NSApp?.windows ?? []).filter {
            $0.isVisible && $0.canBecomeMain && !$0.isSheet && !($0 is NSPanel) && !$0.isMiniaturized
        }
        return CollectionViewerLayout.availableSize(for: candidates.map { $0.viewerBounds })
    }

    var body: some View {
        let initial = CollectionViewerSession(rows: rows, start: start)
        let size = (layout ?? initial.layout).size(in: availableSize ?? initialSize)
        ViewerHost(model: model, initial: initial, close: close,
                   layoutChanged: { layout = $0 }, sizeChanged: { availableSize = $0 })
            .frame(width: size.width, height: size.height)
    }
}

/// A sheet can't toggle its own window into a full-screen space. Move just
/// this hosting view so the selection, player and document keep their state.
private struct ViewerHost: NSViewRepresentable {
    let model: Workbench
    let initial: CollectionViewerSession
    let close: () -> Void
    let layoutChanged: (CollectionViewerLayout) -> Void
    let sizeChanged: (CGSize) -> Void

    final class Container: NSView {
        weak var content: NSView?
        var sizeChanged: ((CGSize) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            guard let window else { return }
            let changed = #selector(geometryChanged(_:))
            center.addObserver(self, selector: changed, name: NSWindow.didBecomeKeyNotification, object: window)
            center.addObserver(self, selector: changed, name: NSWindow.didResizeNotification, object: nil)
            center.addObserver(self, selector: changed, name: NSWindow.didChangeScreenNotification, object: nil)
            center.addObserver(self, selector: changed, name: NSApplication.didChangeScreenParametersNotification, object: nil)
            updateSize()
        }

        @objc private func geometryChanged(_ notification: Notification) {
            // The parent may not have been known when the observers were installed.
            if let source = notification.object as? NSWindow, source !== window?.sheetParent {
                guard source === window, notification.name != NSWindow.didResizeNotification else { return }
            }
            updateSize()
        }

        private func updateSize() {
            // SwiftUI can install the host before AppKit attaches the sheet.
            DispatchQueue.main.async { [weak self] in
                guard let self, let parent = window?.sheetParent, content?.isInFullScreenMode != true else { return }
                sizeChanged?(CollectionViewerLayout.availableSize(for: [parent.viewerBounds]))
            }
        }

        func setFullScreen(_ enabled: Bool) -> Bool {
            guard let content else { return false }
            if enabled && !content.isInFullScreenMode, let screen = window?.screen {
                return content.enterFullScreenMode(screen, withOptions: [.fullScreenModeAllScreens: false])
            }
            if !enabled && content.isInFullScreenMode {
                content.exitFullScreenMode(options: nil)
                content.frame = bounds
                updateSize()
            }
            return content.isInFullScreenMode
        }
    }

    func makeNSView(context: Context) -> Container {
        let container = Container()
        container.sizeChanged = sizeChanged
        let screen = ViewerScreen(model: model, close: close, setFullScreen: { [weak container] enabled in
            container?.setFullScreen(enabled) ?? false
        }, layoutChanged: layoutChanged, session: initial)
        let host = NSHostingView(rootView: screen.recallAppearance())
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        host.frame = container.bounds
        container.addSubview(host)
        container.content = host
        return container
    }

    func updateNSView(_ nsView: Container, context: Context) {}

    static func dismantleNSView(_ nsView: Container, coordinator: ()) {
        _ = nsView.setFullScreen(false)
    }
}

private struct ViewerScreen: View {
    @Environment(\.recallShortcuts) private var shortcuts
    // Only the detail action needs the latest offset. Scrolling shouldn't redraw the whole viewer.
    private final class Progress {
        var position: CollectionReadingPosition?
    }

    let model: Workbench
    let close: () -> Void
    let setFullScreen: (Bool) -> Bool
    let layoutChanged: (CollectionViewerLayout) -> Void
    @State var session: CollectionViewerSession
    @State private var fullScreen = false
    @State private var playing = false
    @State private var ready: RecordID?
    @State private var saving = false
    @State private var renaming = false
    @State private var proposedName = ""
    @State private var failure: String?
    @State private var progress = Progress()
    @State private var showInfo = false
    @State private var dragToken = UUID().uuidString
    @FocusState private var focused: Bool
    @FocusState private var editingName: Bool

    var body: some View {
        let editable = session.isCompleteStack(in: model.rows)
        VStack(spacing: 0) {
            if let current = session.current {
                header(current, editable: editable)
                if renaming { renameBar }
                if let failure {
                    Text(failure).foregroundStyle(Palette.warning).padding(8)
                }
                if session.rows.count > 1 {
                    filmstrip(editable: editable && !renaming)
                }
                CollectionViewerPreview(model: model, row: current, measured: { size in
                    session.measured(size, for: current.id)
                }, report: { value in
                    if session.current?.id == value.id { progress.position = value }
                }) {
                    if session.current?.id == current.id { ready = current.id }
                }
                .id(current.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.canvas).clipped()
            } else {
                RecallButton(L10n.text("关闭预览"), action: dismiss)
            }
        }
        .font(ContentFont.record).foregroundStyle(Palette.ink).background(Palette.surface)
        .disabled(saving)
        .onChange(of: model.rows, initial: true) { _, rows in
            session.refresh(from: rows, detail: model.current)
        }
        .onChange(of: model.current) { _, detail in
            session.refresh(from: model.rows, detail: detail)
        }
        .onChange(of: session.current?.id) { _, _ in
            progress.position = nil
            showInfo = false
        }
        .background {
            Color.clear.frame(width: 1, height: 1).focusable().focusEffectDisabled().focused($focused)
                .onAppear { focused = true }
        }
        .onExitCommand {
            guard !saving else { return }
            if renaming { endRename() }
            else if fullScreen { fullScreen = setFullScreen(false) }
            else { dismiss() }
        }
        .onKeyPress(.leftArrow) { navigate(-1) }
        .onKeyPress(.rightArrow) { navigate(1) }
        .onChange(of: fullScreen ? nil : session.layout) { _, layout in
            if let layout { layoutChanged(layout) }
        }
        .task(id: playing && ready == session.current?.id ? ready : nil) {
            guard playing, let ready, ready == session.current?.id else { return }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            if editingText || showInfo { playing = false }
            if playing && !Task.isCancelled && ready == session.current?.id { advance(1) }
        }
    }

    private func header(_ current: WorkspaceRecord, editable: Bool) -> some View {
        let caption = session.caption(for: current)
        return HStack(spacing: 6) {
            IconButton("xmark", L10n.text("关闭预览"), shortcut: shortcuts[.cancel].hint, action: dismiss)
                .recallShortcut(.cancel, enabled: !renaming && !fullScreen)
            if current.collectionKind.usesReader {
                Text(verbatim: caption).lineLimit(1).foregroundStyle(Palette.secondary).recallHelp(caption)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: current.displayCollectionTitle).lineLimit(1).truncationMode(.middle)
                        .recallHelp(current.displayCollectionTitle)
                    Text(verbatim: caption)
                        .font(ContentFont.caption).foregroundStyle(Palette.muted).lineLimit(1).recallHelp(caption)
                }
            }
            Spacer(minLength: 0)
            if saving { RecallLoading(L10n.text("正在保存堆叠")) }
            if session.rows.count > 1 {
                Text("\(session.index + 1) / \(session.rows.count)").monospacedDigit()
                    .foregroundStyle(Palette.muted).fixedSize()
                IconButton(playing ? "pause.fill" : "play.fill", playing ? L10n.text("暂停幻灯片") : L10n.text("播放幻灯片"), size: 13) {
                    playing.toggle()
                }.disabled(renaming)
            }
            if editable { editMenu(current).disabled(renaming) }
            CollectionDetailToolbar(model: model, row: current, inViewer: true)
                .id(current.id).disabled(renaming)
            if !current.collectionKind.usesReader {
                IconButton("info.circle", L10n.text("收藏信息与批注")) {
                    playing = false
                    showInfo.toggle()
                }
                .recallPopover(isPresented: $showInfo) {
                    CollectionReaderPage(model: model, row: current) { EmptyView() }
                        .frame(width: ControlMetrics.collectionInfoSize.width, height: ControlMetrics.collectionInfoSize.height)
                }
            }
            RecallButton(L10n.text("详情")) {
                let resume = progress.position
                dismiss()
                if model.route.detail == nil { model.route.scroll = current.id }
                model.open(current)
                if resume?.id == current.id { model.collectionResume = resume }
            }.buttonStyle(Pill()).disabled(renaming)
            IconButton(fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                       fullScreen ? L10n.text("退出全屏") : L10n.text("全屏浏览")) {
                fullScreen = setFullScreen(!fullScreen)
                focused = true
            }
        }.padding(.horizontal, 12).frame(height: CollectionViewerLayout.headerHeight)
    }

    private func editMenu(_ row: WorkspaceRecord) -> some View {
        RecallIconMenu(title: L10n.text("编辑堆叠"), symbol: "square.stack.3d.up") {
            RecallButton(L10n.text("设为封面")) { move(row.id, to: 0) }.disabled(session.index == 0)
            RecallButton(L10n.text("向前移")) { move(row.id, to: session.index - 1) }.disabled(session.index == 0)
            RecallButton(L10n.text("向后移")) { move(row.id, to: session.index + 1) }.disabled(session.index + 1 == session.rows.count)
            Divider()
            RecallButton(L10n.text("重命名堆叠…")) {
                playing = false
                proposedName = session.name
                renaming = true
            }
            RecallButton(L10n.text("移出堆叠")) { save(session.rows, removing: [row.id]) }
        }
    }

    private var renameBar: some View {
        HStack {
            RecallTextField(L10n.text("堆叠名称"), text: $proposedName)
                .focused($editingName).onAppear { editingName = true }
                .onSubmit(rename).onExitCommand(perform: endRename)
            RecallButton(L10n.text("取消"), action: endRename)
            RecallButton(L10n.text("保存"), action: rename).buttonStyle(PrimaryButton())
                .disabled(proposedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.padding(.horizontal, 16).padding(.bottom, 8)
    }

    private func rename() {
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { save(session.rows, name: name) }
    }

    private func endRename() {
        renaming = false
        focused = true
        failure = nil
    }

    private func filmstrip(editable: Bool) -> some View {
        HStack(spacing: 8) {
            IconButton("chevron.left", L10n.text("上一项"), shortcut: "←") { advance(-1) }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 8) {
                        ForEach(session.rows) { row in
                            if editable {
                                thumbnail(row)
                                    .draggable(dragToken + row.id.key.uuidString)
                                    .dropDestination(for: String.self) { items, _ in
                                        guard items.count == 1, let source = session.rows.first(where: {
                                            items.first == dragToken + $0.id.key.uuidString
                                        }), let index = session.rows.firstIndex(where: { $0.id == row.id })
                                        else { return false }
                                        move(source.id, to: index)
                                        return true
                                    }
                            } else {
                                thumbnail(row)
                            }
                        }
                    }
                }.frame(maxWidth: CGFloat(session.rows.count * 68 - 8))
                    .onChange(of: session.index) { _, _ in
                        if let row = session.current { proxy.scrollTo(row.id, anchor: .center) }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
                        if let row = session.current { proxy.scrollTo(row.id, anchor: .center) }
                    }
            }
            IconButton("chevron.right", L10n.text("下一项"), shortcut: "→") { advance(1) }
        }.disabled(renaming).padding(10).frame(height: CollectionViewerLayout.filmstripHeight)
    }

    private func thumbnail(_ row: WorkspaceRecord) -> some View {
        let selected = session.current?.id == row.id
        return RecallButton {
            playing = false
            if !selected { ready = nil }
            session.select(row.id)
        } label: {
            CollectionCover(model: model, row: row)
                .frame(width: 60, height: 46).clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(
                    selected ? Palette.accent : Palette.outline, lineWidth: 2))
                .opacity(selected ? 1 : 0.68)
        }.buttonStyle(FlatButton(.fitted)).id(row.id)
            .recallHelp(row.displayCollectionTitle).accessibilityLabel(row.displayCollectionTitle)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func advance(_ step: Int) {
        guard !saving && !renaming else { return }
        ready = nil
        session.advance(step)
    }

    private var editingText: Bool {
        (NSApp.keyWindow?.firstResponder as? NSTextView)?.isEditable == true
    }

    private func navigate(_ step: Int) -> KeyPress.Result {
        guard !renaming, !saving, !editingText, !showInfo, session.rows.count > 1 else { return .ignored }
        advance(step)
        return .handled
    }

    private func move(_ id: RecordID, to index: Int) {
        if let reordered = session.moving(id, to: index) { save(reordered) }
    }

    private func save(_ members: [WorkspaceRecord], name: String? = nil, removing: Set<RecordID> = []) {
        guard !saving else { return }
        guard session.isCompleteStack(in: model.rows) else {
            failure = L10n.text("堆叠成员已变化，请重新打开。")
            return
        }
        playing = false
        failure = nil
        saving = true
        Task {
            defer { saving = false }
            do {
                let updated = try await model.updateStack(members, name: name ?? session.name, removing: removing)
                session.accept(updated)
                endRename()
                if updated.isEmpty { dismiss() }
            } catch {
                failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("堆叠保存失败，请重试。")
            }
        }
    }

    private func dismiss() {
        playing = false
        if fullScreen { fullScreen = setFullScreen(false) }
        close()
    }
}
