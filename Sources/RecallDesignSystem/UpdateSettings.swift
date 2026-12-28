import SwiftUI
import RecallContracts

@MainActor
package struct UpdateRestart {
    let check: () throws -> Void
    let launch: (URL) async throws -> NSRunningApplication

    package init(check: @escaping () throws -> Void,
                 launch: @escaping (URL) async throws -> NSRunningApplication) {
        self.check = check
        self.launch = launch
    }
}

extension EnvironmentValues {
    @Entry package var updateRestart: UpdateRestart? = nil
}

extension Workbench {
    var hasUnfinishedWork: Bool {
        if let noteSession, noteSession.dirty || noteSession.locked || noteSession.processing || noteSession.generating {
            return true
        }
        return busy || collectionImporter.pending > 0 || !savingProjectInputs.isEmpty ||
            !quickInput.text.isEmpty || !quickInput.tags.isEmpty || projectInputs.values.contains { !$0.text.isEmpty }
    }
}

struct UpdateSettings: View {
    let model: Workbench
    let desk: AssistantDesk?
    @Environment(\.updateRestart) private var restart
    @State private var update: AppUpdate?
    @State private var status = ""
    @State private var busy = false
    @State private var restarting = false
    @State private var operation: Task<Void, Never>?

    var body: some View {
        SettingsGroup(L10n.text("当前版本")) {
            if let service = model.workspace.updates {
                checkRow(service)
                SettingRow(L10n.text("更新来源"), "GitHub Releases · " + service.repository) { EmptyView() }
                SettingRow(L10n.text("安装更新"), L10n.text("确认后，Recall 会下载更新，校验 SHA-256 和应用签名，然后自动安装并重启。")) {
                    EmptyView()
                }
            } else {
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                SettingRow("Recall " + (version ?? L10n.text("开发构建")), L10n.text("此构建缺少有效的更新来源或版本号，无法检查更新。")) {
                    EmptyView()
                }
            }
        }
    }

    private func checkRow(_ service: any UpdateServing) -> some View {
        SettingRow("Recall " + service.currentVersion, status.isEmpty ? nil : status) {
            if busy {
                RecallLoading(L10n.text("正在处理…"))
            } else if let update {
                RecallButton(L10n.text("安装并重启")) {
                    run { try await install(update, using: service) }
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
        .onDisappear { if !restarting { operation?.cancel() } }
    }

    private func checkWork(_ restart: UpdateRestart) throws {
        try restart.check()
        guard !model.hasUnfinishedWork, desk?.hasUnfinishedWork != true else { throw UpdateError.pendingWork }
    }

    private func install(_ update: AppUpdate, using service: any UpdateServing) async throws {
        guard let restart else { throw UpdateError.location }
        try checkWork(restart)
        status = L10n.text("正在下载 Recall %@…", update.version)
        defer { restarting = false }
        try await service.install(update) { stage in
            try Task.checkCancellation()
            switch stage {
            case .verifying:
                status = L10n.text("正在校验安装包…")
            case .restarting:
                try checkWork(restart)
                restarting = true
                status = L10n.text("正在安装并重启 Recall…")
            }
        } relaunch: { url in
            let next = try await restart.launch(url)
            do { try checkWork(restart) }
            catch {
                next.terminate()
                throw error
            }
        }
        NSApp.terminate(nil)
    }

    private func message(_ error: UpdateError) -> String {
        switch error {
        case .location: L10n.text("无法替换当前应用。请从可写的「应用程序」文件夹启动 Recall 后重试。")
        case .invalidPackage: L10n.text("安装包或签名校验失败，请重新下载更新。")
        case .restart: L10n.text("新版启动失败，已恢复原版本。请重试。")
        case .recovery: L10n.text("自动恢复失败。请保留应用旁的隐藏备份文件夹，并重新安装 Recall。")
        case .pendingWork: L10n.text("请保存草稿、关闭快速记录和临时笔记等浮窗，并等待导入和助手任务完成后重试。")
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        status = ""
        operation = Task {
            defer { busy = false }
            do { try await action() }
            catch let error as UpdateError { status = message(error) }
            catch {
                if !Task.isCancelled {
                    status = update == nil ? L10n.text("无法获取发布信息，请稍后重试。") : L10n.text("下载或校验失败，请重试。")
                }
            }
        }
    }
}
