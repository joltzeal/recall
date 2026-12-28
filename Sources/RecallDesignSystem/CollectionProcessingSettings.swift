import SwiftUI
import RecallContracts

struct CollectionProcessingSettings: View {
    let model: Workbench
    private typealias Key = CollectionProcessingOptions.Key
    @AppStorage(Key.ocr) private var ocr = true
    @AppStorage(Key.visual) private var visual = false
    @AppStorage(Key.colors) private var colors = true
    @AppStorage(Key.video) private var video = true
    @AppStorage(Key.pdf) private var pdf = true
    @AppStorage(Key.paused) private var paused = false
    @State private var status = CollectionProcessing.Status()

    private var processing: CollectionProcessing { model.workspace.processing }

    var body: some View {
        SettingsGroup(L10n.text("本地媒体处理")) {
            SettingToggle(L10n.text("提取图片和视频封面的主色"), isOn: $colors)
            SettingToggle(L10n.text("生成视频封面"), isOn: $video)
            SettingToggle(L10n.text("提取 PDF 文字"), isOn: $pdf)
            SettingToggle(L10n.text("后台识别图片文字"), isOn: $ocr)
                .onChange(of: ocr) { restart() }
            SettingToggle(L10n.text("后台识别图片类别"), isOn: $visual)
                .onChange(of: visual) { restart() }
            HStack {
                Group {
                    if status.running && !status.paused {
                        RecallLoading(status.message, showsLabel: true)
                    } else {
                        Text(status.message)
                    }
                }.font(ContentFont.caption).foregroundStyle(Palette.muted)
                Spacer(minLength: 4)
                RecallButton(paused ? L10n.text("继续") : L10n.text("暂停后台处理")) {
                    paused.toggle()
                    let shouldPause = paused
                    Task {
                        if shouldPause { await processing.pause() }
                        else { await processing.resume() }
                    }
                }.buttonStyle(FlatButton(.compact))
                RecallButton(L10n.text("补齐旧收藏")) {
                    Task { await processing.start(backfill: true) }
                }.buttonStyle(FlatButton(.compact))
                    .disabled(status.running || paused)
                    .recallHelp(L10n.text("按当前配置从已保存的原件补齐属性、预览和图片识别结果。"))
            }.padding(14).background(Palette.input)
        }
        .task {
            for await update in await processing.changes() {
                status = update
            }
        }
    }

    private func restart() {
        Task { await processing.start() }
    }
}

extension CollectionProcessing.Status {
    var message: String {
        if paused { return L10n.text("后台处理已暂停") }
        if running { return remaining > 0 ? L10n.text("剩余 %@ 项", "\(remaining)") : L10n.text("正在检查收藏") }
        if failed > 0 { return L10n.text("%@ 项未完成，可重试", "\(failed)") }
        if limited > 0 { return L10n.text("%@ 项使用快速识别，可补齐中文", "\(limited)") }
        if completed > 0 { return L10n.text("已处理 %@ 项", "\(completed)") }
        return L10n.text("仅在本机处理")
    }
}
