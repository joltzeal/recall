import SwiftUI
import RecallContracts

struct UpdateSettings: View {
    let service: any UpdateServing
    @State private var update: AppUpdate?
    @State private var status = ""
    @State private var busy = false
    @State private var operation: Task<Void, Never>?

    var body: some View {
        SettingRow("Recall " + service.currentVersion, status) {
            if busy {
                RecallLoading(L10n.text("正在处理…"))
            } else if let update {
                RecallButton(L10n.text("下载更新")) {
                    guard let destination = RecallFilePanel.save(name: update.filename) else { return }
                    run {
                        try await service.download(update, to: destination)
                        try Task.checkCancellation()
                        self.update = nil
                        NSWorkspace.shared.activateFileViewerSelecting([destination])
                        status = L10n.text("已验证下载。请退出 Recall，打开磁盘映像并将 Recall 拖入应用程序文件夹。")
                    }
                }.buttonStyle(Pill())
            } else {
                RecallButton(L10n.text("检查更新")) {
                    run {
                        let release = try await service.check()
                        try Task.checkCancellation()
                        update = release
                        status = release.map { L10n.text("发现新版本 %@", "\($0.version)") } ?? L10n.text("已是最新版本。")
                    }
                }.buttonStyle(Pill())
            }
        }
        .onDisappear { operation?.cancel() }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        status = ""
        operation = Task {
            defer { busy = false }
            do { try await action() }
            catch {
                if !Task.isCancelled {
                    status = update == nil ? L10n.text("无法获取发布信息，请稍后重试。") : L10n.text("下载或校验失败，请重试。")
                }
            }
        }
    }
}
