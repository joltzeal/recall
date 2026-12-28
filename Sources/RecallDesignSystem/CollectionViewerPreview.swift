import AppKit
import AVFoundation
import AVKit
import PDFKit
import Quartz
import SwiftUI
import RecallContracts

extension CollectionKind {
    var usesReader: Bool {
        switch self {
        case .web, .repository, .text, .folder: true
        default: false
        }
    }

    var inlineMedia: Bool {
        self == .image || self == .video || self == .audio || self == .pdf
    }
}

struct CollectionViewerPreview: View {
    let model: Workbench
    let row: WorkspaceRecord
    var measured: ((CGSize) -> Void)? = nil
    var selection: CollectionTagSelection?
    var report: ((CollectionReadingPosition) -> Void)?
    let ready: () -> Void

    var body: some View {
        if row.collectionKind.usesReader {
            CollectionReaderPage(model: model, row: row, selection: selection, report: report) { EmptyView() }
                .onAppear(perform: ready)
        } else {
            CollectionMediaPreview(model: model, row: row, measured: measured, ready: ready)
        }
    }
}

struct CollectionMediaPreview: View {
    let model: Workbench
    let row: WorkspaceRecord
    var measured: ((CGSize) -> Void)?
    var ready: () -> Void = {}

    private enum Display {
        case loading, quickLook, unavailable
        case image(NSImage)
        case pdf(PDFDocument)
        case media(AVPlayer)
    }

    @State private var file: CollectionViewerFile?
    @State private var display = Display.loading
    @State private var attempt = 0

    var body: some View {
        Group {
            switch display {
            case .loading:
                RecallLoading(L10n.text("正在加载预览"))
            case .image(let image):
                ViewerImage(image: image)
                    .onAppear {
                        if row.collectionAspect == nil { measured?(image.size) }
                    }
            case .pdf(let document):
                ViewerPDF(document: document)
            case .media(let player):
                if row.collectionKind == .audio {
                    VStack(spacing: 22) {
                        metadata
                        ViewerPlayer(player: player, audio: true)
                            .frame(maxWidth: 520).frame(height: 46).padding(.horizontal, 24)
                    }
                } else {
                    ViewerPlayer(player: player, audio: false)
                        .task {
                            guard row.collectionAspect == nil, let measured, let item = player.currentItem else { return }
                            // The rotated presentation size can arrive after the player is ready.
                            for await size in item.publisher(for: \.presentationSize).values {
                                guard !Task.isCancelled else { return }
                                if size.width > 0, size.height > 0 {
                                    measured(size)
                                    return
                                }
                            }
                        }
                }
            case .quickLook:
                if let file { ViewerQuickLook(file: file) }
            case .unavailable:
                VStack(spacing: 12) {
                    metadata
                    RecallButton(L10n.text("重试预览")) {
                        display = .loading
                        attempt += 1
                    }.buttonStyle(Pill())
                }
            }
        }
        .task(id: attempt) {
            // Reattaching the host on a full-screen transition should reuse its original and player.
            guard case .loading = display else { return }
            do {
                let result = try await load()
                try Task.checkCancellation()
                display = result
            } catch {
                guard !Task.isCancelled else { return }
                display = .unavailable
                file = nil
            }
            ready()
        }
        .onDisappear {
            if case .media(let player) = display { player.pause() }
        }
        .onChange(of: model.collectionPanel?.id) { _, _ in
            if case .media(let player) = display { player.pause() }
        }
    }

    private func load() async throws -> Display {
        guard let reader = model.workspace.collectionReader else { throw WorkspaceError.unavailable }
        let exported = try await CollectionViewerFile.load(row, reader: reader)
        try Task.checkCancellation()
        file = exported
        switch row.collectionKind {
        case .image:
            guard let image = NSImage(contentsOf: exported.url), image.isValid else { throw WorkspaceError.unavailable }
            return .image(image)
        case .pdf:
            guard let document = PDFDocument(url: exported.url), !document.isLocked, document.pageCount > 0 else {
                throw WorkspaceError.unavailable
            }
            return .pdf(document)
        case .audio, .video:
            let asset = AVURLAsset(url: exported.url, options: [
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
            ])
            guard try await asset.load(.isPlayable) else { throw WorkspaceError.unavailable }
            return .media(AVPlayer(playerItem: AVPlayerItem(asset: asset)))
        default:
            return .quickLook
        }
    }

    private var metadata: some View {
        VStack(spacing: 8) {
            Glyph.mark(row.collectionKind.symbol, 48)
            Text(verbatim: row.value("assetName")).lineLimit(2).truncationMode(.middle)
            Text(row.collectionCaption).foregroundStyle(Palette.muted)
        }.padding(.horizontal, 24)
    }
}

private struct ViewerImage: View {
    let image: NSImage
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        GeometryReader { proxy in
            let viewport = proxy.size
            let fit = min(viewport.width / max(1, image.size.width), viewport.height / max(1, image.size.height))
            let magnification = limited(scale * pinch)
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: image).resizable()
                    .frame(width: image.size.width * fit * magnification, height: image.size.height * fit * magnification)
                    .frame(minWidth: viewport.width, minHeight: viewport.height)
                    .onTapGesture(count: 2) { scale = scale == 1 ? 2 : 1 }
            }
            .defaultScrollAnchor(.center)
            .simultaneousGesture(MagnifyGesture()
                .updating($pinch) { value, state, _ in state = value.magnification }
                .onEnded { scale = limited(scale * $0.magnification) })
            .overlay(alignment: .top) {
                HStack(spacing: 4) {
                    IconButton("minus.magnifyingglass", L10n.text("缩小")) { scale = limited(scale / 1.5) }
                    RecallButton(L10n.text("适应窗口")) { scale = 1 }.buttonStyle(FlatButton(.compact))
                    IconButton("plus.magnifyingglass", L10n.text("放大")) { scale = limited(scale * 1.5) }
                }.padding(4).background(Palette.canvas.opacity(0.88), in: Capsule()).padding(.top, 8)
            }
        }
    }

    private func limited(_ value: CGFloat) -> CGFloat { min(16, max(0.25, value)) }
}

private struct ViewerPDF: View {
    let document: PDFDocument
    @State private var view = ViewerPDFView()
    @State private var page = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                IconButton("chevron.up", L10n.text("上一页")) { view.goToPreviousPage(nil) }.disabled(page == 0)
                Text(L10n.text("%@ / %@ 页", "\(page + 1)", "\(document.pageCount)")).monospacedDigit()
                IconButton("chevron.down", L10n.text("下一页")) { view.goToNextPage(nil) }
                    .disabled(page + 1 >= document.pageCount)
                IconButton("minus.magnifyingglass", L10n.text("缩小")) { view.zoomOut(nil) }
                IconButton("plus.magnifyingglass", L10n.text("放大")) { view.zoomIn(nil) }
            }.padding(4)
            ViewerPDFPage(view: view, document: document)
        }.onReceive(NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: view)) { _ in
            guard let current = view.currentPage else { return }
            let index = document.index(for: current)
            if index < document.pageCount { page = index }
        }
    }
}

/// Embedded links should only navigate within the current PDF.
private final class ViewerPDFView: PDFView {
    override func perform(_ action: PDFAction) {
        if action is PDFActionGoTo { super.perform(action) }
    }
}

private struct ViewerPDFPage: NSViewRepresentable {
    let view: PDFView
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        view.displayMode = .singlePage
        view.document = document
        view.autoScales = true
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {}
}

private struct ViewerPlayer: NSViewRepresentable {
    let player: AVPlayer
    let audio: Bool

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = audio ? .inline : .floating
        view.showsFullScreenToggleButton = false
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player = nil
    }
}

private struct ViewerQuickLook: NSViewRepresentable {
    let file: CollectionViewerFile

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else {
            return NSHostingView(rootView: EmptyState("doc", L10n.text("系统无法预览此文件。")).recallAppearance())
        }
        view.shouldCloseWithWindow = false
        view.autostarts = false
        view.previewItem = file.url as NSURL
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? QLPreviewView)?.close()
    }
}
