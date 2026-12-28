import SwiftUI
import RecallContracts

/// Observe the queue here so each progress update only redraws the toolbar.
struct CollectionActivity: View {
    let model: Workbench
    @State private var showingResult = false

    private var intake: CollectionImporter { model.collectionImporter }

    var body: some View {
        let status = model.mediaStatus
        let message = intake.pending > 0 ? L10n.text("正在收藏，剩余 %@ 项", "\(intake.pending)") : status.message
        HStack(spacing: 4) {
            if intake.pending == 0 && intake.hasResult {
                IconButton(intake.failure == nil ? "doc.on.doc" : "exclamationmark.circle",
                           L10n.text("查看导入结果"), tint: intake.failure == nil ? Palette.secondary : Palette.warning) {
                    showingResult = true
                }
                .recallPopover(isPresented: $showingResult, arrowEdge: .bottom) { result }
            }
            RecallButton { model.sheet = .preferences(.module(.bookmarks)) } label: {
                HStack(spacing: 6) {
                    if intake.pending > 0 || (status.running && !status.paused) {
                        RecallLoading(message)
                    } else if status.paused {
                        Glyph("pause.circle", 14).foregroundStyle(Palette.muted)
                    } else if status.failed > 0 {
                        Glyph("exclamationmark.circle", 14).foregroundStyle(Palette.warning)
                    }
                    Glyph("slider.horizontal.3", 16)
                        .frame(width: ControlMetrics.height, height: ControlMetrics.height)
                }
            }
            .buttonStyle(FlatButton(.fitted))
            .recallHelp(L10n.text("收藏与智能处理 · ") + message)
            .accessibilityLabel(L10n.text("收藏与智能处理")).accessibilityValue(message)
        }
        .onChange(of: intake.pending > 0) { _, active in
            if active { showingResult = false }
        }
    }

    private var result: some View {
        RecallPopover(symbol: "tray.and.arrow.down", title: L10n.text("导入结果")) {
            RecallButton(L10n.text("清除")) { showingResult = false; intake.clear() }
                .buttonStyle(FlatButton(.compact))
        } content: {
            if let error = intake.failure {
                Text(verbatim: error).foregroundStyle(Palette.warning)
                if !intake.failed.isEmpty {
                    RecallButton(L10n.text("重试 %@ 项", "\(intake.failed.count)")) {
                        showingResult = false
                        intake.retry(model: model)
                    }.buttonStyle(Pill())
                }
            }
            if intake.duplicates > 0 {
                RecallButton(L10n.text("查看重复文件（新增 %@ 项）", "\(intake.duplicates)")) {
                    showingResult = false
                    model.route.clearCollectionFilters()
                    model.route.collectionFilters.duplicates = true
                }.buttonStyle(FlatButton())
            }
            if let row = intake.duplicate {
                RecallButton(L10n.text("已收藏，打开「%@」", "\(row.title)")) {
                    showingResult = false
                    model.open(row)
                }.buttonStyle(FlatButton()).lineLimit(1)
                if model.workspace.provider(for: row.value("url")) != nil {
                    RecallButton(L10n.text("重新读取原链接")) {
                        showingResult = false
                        model.queueWeb([row], analyze: false, refresh: true)
                    }.buttonStyle(Pill())
                }
            }
        }
    }
}
