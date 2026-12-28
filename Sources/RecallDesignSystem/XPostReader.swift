import SwiftUI
import RecallContracts

extension Workbench {
    func saveXProfile(_ handle: String) {
        let address = "https://x.com/" + handle.dropFirst()
        guard handle.hasPrefix("@"), let url = URL(string: address), XProfileLink(url)?.handle != nil else { return }
        editCollection {
            let profile: WorkspaceRecord
            do {
                let draft = try await self.workspace.collectionDraft(.text(address))
                profile = try await self.workspace.save(draft)
            } catch let duplicate as DuplicateBookmark {
                profile = duplicate.existing
            }
            self.collectionPanel = nil
            self.open(profile)
        }
    }

    func showXAuthor(_ handle: String) {
        guard let feature = workspace.feature(.bookmarks) else { return }
        collectionPanel = nil
        select(feature, grouped: false)
        route.collectionFilters.xAuthors = [handle.lowercased()]
    }

    func canCompleteXPost(_ row: WorkspaceRecord, includeRefresh: Bool = false) -> Bool {
        guard row.webResource == .post, !row.needsWebWork else { return false }
        let mode = workspace.webSettings.xPostMode
        guard mode == .fx || mode == .embed,
              (includeRefresh && mode == .embed) || row.needsFullPost else { return false }
        return workspace.provider(for: row.value("url")) is any XPostServing
    }

    func completeXPost(_ row: WorkspaceRecord) {
        editCollection {
            try await self.workspace.requestXPost(row)
            self.refresh()
        }
    }
}

struct XReaderActions: View {
    let model: Workbench
    let row: WorkspaceRecord
    @State private var prompt: WritingRequest?
    @State private var operation: Task<Void, Never>?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            controls
            if let prompt { translationReview(prompt) }
            if let failure { Text(failure).foregroundStyle(Palette.warning) }
        }
        .onDisappear { operation?.cancel() }
        .onChange(of: row.revision) {
            operation?.cancel()
            prompt = nil
            failure = nil
        }
    }

    @ViewBuilder private func translationReview(_ request: WritingRequest) -> some View {
        Text(L10n.text("将发送给模型的内容"))
            .font(ContentFont.caption).foregroundStyle(Palette.muted)
        ScrollView {
            Text(verbatim: request.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxHeight: 150)
        HStack {
            RecallButton(L10n.text("取消")) { prompt = nil }.buttonStyle(FlatButton(.compact))
            RecallButton(L10n.text("发送并翻译")) { translate() }.buttonStyle(PrimaryButton())
        }.disabled(operation != nil)
    }

    @ViewBuilder private var controls: some View {
        if let operation {
            HStack {
                RecallLoading(L10n.text("正在处理"), showsLabel: true)
                RecallButton(L10n.text("停止")) { operation.cancel() }.buttonStyle(Pill())
            }
        } else if prompt == nil && !row.needsWebWork {
            Flow(spacing: 6, vertical: 6) {
                if row.webResource == .profile, let handle = row.xAuthorHandle {
                    RecallButton(L10n.text("按作者筛选收藏")) { model.showXAuthor(handle) }
                } else if let handle = row.xPostHandle {
                    RecallButton(L10n.text("收藏博主")) { model.saveXProfile(handle) }
                        .recallHelp(L10n.text("收藏 ") + handle + L10n.text(" 的主页，已收藏时打开原记录"))
                }
                let canAnalyze = model.workspace.ai != nil && model.workspace.collectionAI.webEnabled
                if row.webResource == .post, canAnalyze, !row.value("sourceText").isEmpty {
                    RecallButton(row.values["xTranslation"] == nil ? L10n.text("翻译为中文…") : L10n.text("重新翻译…")) {
                        perform {
                            let request = try await WritingAction.translateXPost.prepare(
                                values: ["sourceText": row.value("sourceText")], includeReference: false)
                            try Task.checkCancellation()
                            prompt = request
                        }
                    }
                }
                if model.workspace.provider(for: row.value("url")) != nil {
                    if row.webResource == .post, model.workspace.webSettings.xPostMode == .fx {
                        RecallButton(L10n.text("读取串文")) {
                            perform {
                                try await model.workspace.requestXThread(row)
                                model.refresh()
                            }
                        }.recallHelp(L10n.text("通过 FxEmbed 读取这条推文的公开上下文"))
                    }
                    if canAnalyze, row.values["webCategory"] == nil {
                        RecallButton(row.analysisTitle + "…") { model.collectionPanel = .webAnalysis([row]) }
                    }
                    if model.canCompleteXPost(row) {
                        RecallButton(L10n.text("用 FxEmbed 补全图文")) { model.completeXPost(row) }
                            .recallHelp(L10n.text("将本条推文 ID 发给第三方 FxEmbed，读取正文和媒体"))
                    } else if row.values["sourceURL"] == nil && row.webFailureStage == nil {
                        RecallButton(row.refreshTitle) {
                            model.queueWeb([row], analyze: false, refresh: true)
                        }
                    }
                }
            }.buttonStyle(Pill())
        }
    }

    private func translate() {
        perform {
            _ = try await model.workspace.translateXPost(row)
            prompt = nil
            model.refresh()
        }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        failure = nil
        operation = Task {
            defer { operation = nil }
            do { try await work() }
            catch {
                if !Task.isCancelled {
                    failure = (error as? WorkspaceError)?.errorDescription ?? L10n.text("推文处理失败，请重试。")
                }
            }
        }
    }
}
