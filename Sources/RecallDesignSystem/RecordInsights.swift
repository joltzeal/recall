import AppKit
import SwiftUI
import RecallContracts

struct CaptureMenu: View {
    let model: Workbench

    var body: some View {
        RecallIconMenu(title: L10n.text("添加文件、文件夹或截图"), symbol: "Plus", tint: Palette.muted) {
            RecallButton(L10n.text("从文件添加笔记…")) { selectFile() }
            RecallButton(L10n.text("从文件夹添加项目…")) {
                guard let folder = chooseDirectory() else { return }
                Task { await model.importProject(folder) }
            }
            if model.workspace.recognition != nil {
                RecallButton(L10n.text("截取屏幕区域…")) { model.screenshotRequest = UUID() }
            }
        }
        .task(id: model.screenshotRequest) { [request = model.screenshotRequest] in
            guard let request, let recognition = model.workspace.recognition else { return }
            await model.captureRegion(request, using: recognition)
        }
        .onDisappear { model.screenshotRequest = nil }
    }

    private func selectFile() {
        guard let adapters = model.workspace.knowledge?.adapters else { return }
        let formats = adapters.flatMap(\.extensions).sorted().joined(separator: " · ")
        guard let url = RecallFilePanel.open(title: L10n.text("选择知识文件"), prompt: L10n.text("预览"), message: formats,
                                            resolveAliases: false).first else { return }
        guard let adapter = adapters.first(where: { $0.extensions.contains(url.pathExtension.lowercased()) })
        else { model.error = L10n.text("请选择支持的文件类型。"); return }
        model.busy = true
        Task {
            defer { model.busy = false }
            do {
                let item = try await adapter.preview(url)
                var draft = try model.workspace.capture(item.text, kind: .notes)
                draft.values["title"] = item.title
                model.sheet = .edit(draft)
            } catch { model.error = (error as? WorkspaceError)?.errorDescription ?? L10n.text("文件读取失败。") }
        }
    }
}

struct RecordInsights: View {
    let model: Workbench
    let row: WorkspaceRecord
    @State private var related = [CollaborationSource]()
    @State private var pluginMatches = [PluginMatch]()
    @State private var error: String?
    @State private var operation: Task<Void, Never>?
    @State private var action: String?
    @State private var linking = false

    private var reading: Bool { row.needsWebWork || model.readingState[row.id] == .reading }
    private var idle: Bool { !reading && operation == nil }
    private var bookmark: Bool { model.workspace[row.id.feature]?.layout == .bookmarks }
    private var source: CollaborationSource? { model.workspace.collaborationSource(for: row) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !bookmark {
                if !row.value("thought").isEmpty {
                    Text(verbatim: row.value("thought")).textSelection(.enabled)
                        .padding(.leading, 12).overlay(alignment: .leading) { Palette.accent.frame(width: 2) }
                }
                if !row.value("insight").isEmpty {
                    Text(verbatim: row.value("insight")).lineSpacing(4).textSelection(.enabled)
                        .accessibilityLabel(L10n.text("AI 整理 · ") + row.value("insight"))
                } else if !row.value("sourceDescription").isEmpty {
                    Text(verbatim: row.value("sourceDescription")).lineSpacing(4).textSelection(.enabled)
                }
                let tags = row.value("insightTags").isEmpty ? row.value("sourceTags") : row.value("insightTags")
                if !tags.isEmpty {
                    Text(verbatim: tags).foregroundStyle(Palette.secondary).lineLimit(3).textSelection(.enabled)
                }
                controls
            }
            if let error {
                Text(error).foregroundStyle(Palette.warning)
            } else if model.readingState[row.id] == .failed && row.values["webIssue"] == nil && row.values["webFetchError"] == nil {
                Text(L10n.text("读取失败，链接已保存。")).foregroundStyle(Palette.warning)
            }
            if !related.isEmpty || !pluginMatches.isEmpty { suggestions }
        }.padding(.top, 16)
            .task(id: RelatedKey(revision: row.revision, generation: model.request.generation, links: Set(model.linked.map(\.id)),
                                 managing: model.sheet?.id == "plugins")) {
                if model.sheet?.id != "plugins" { await discover() }
            }
            .onDisappear { operation?.cancel() }
    }

    private struct RelatedKey: Equatable {
        let revision: Int
        let generation: Int
        let links: Set<RecordID>
        let managing: Bool
    }

    private var controls: some View {
        Flow(spacing: 6, vertical: 6) {
            if reading || operation != nil {
                if !row.needsWebWork { RecallLoading(action ?? L10n.text("正在读取资料"), showsLabel: true).controlSize(.mini) }
                if operation != nil { RecallButton(L10n.text("取消")) { operation?.cancel() } }
            }
            if model.workspace.ai != nil && idle {
                RecallButton(row.value("insight").isEmpty ? L10n.text("AI 整理") : L10n.text("重新整理")) { organize() }
                    .recallHelp(L10n.text("发送当前记录及已读取的资料，生成摘要和检索词"))
            }
        }.buttonStyle(FlatButton(.compact)).foregroundStyle(Palette.nav)
    }

    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(L10n.text("可能相关")).foregroundStyle(Palette.muted).padding(.bottom, 4)
            ForEach(related.prefix(4)) { item in
                HStack {
                    RecallButton {
                        if item.id.feature == KnowledgeItem.feature {
                            model.sheet = .knowledge
                        } else { model.open(id: item.id) }
                    } label: {
                        HStack {
                            Glyph(model.workspace[item.id.feature]?.glyph ?? "FileText", 14)
                            Text(verbatim: item.title).lineLimit(1)
                            Spacer()
                        }.frame(height: ControlMetrics.fieldHeight).contentShape(Rectangle())
                    }.buttonStyle(FlatButton(.row)).recallHelp(item.title)
                    if item.id.feature != KnowledgeItem.feature, let archive = model.workspace.noteArchive {
                        RecallButton(L10n.text("关联")) {
                            linking = true
                            Task {
                                defer { linking = false }
                                do {
                                    try await archive.setLink(row.id, item.id, enabled: true)
                                    model.refresh()
                                } catch { self.error = L10n.text("关联失败，请重试。") }
                            }
                        }.disabled(linking).foregroundStyle(Palette.nav)
                    }
                }
            }
            ForEach(Array(pluginMatches.prefix(2).enumerated()), id: \.offset) { _, match in
                RecallButton {
                    model.openPlugin(match.plugin, action: match.item)
                } label: {
                    HStack {
                        Glyph("puzzlepiece.extension", 14)
                        Text(verbatim: match.item.title).lineLimit(1)
                        Spacer()
                        Text(match.plugin.manifest.displayName).foregroundStyle(Palette.muted)
                    }
                }
            }
        }.buttonStyle(FlatButton()).padding(.top, 8)
    }

    private func organize() {
        guard idle else { return }
        error = nil
        action = L10n.text("正在整理")
        operation = Task {
            defer { operation = nil; action = nil }
            do {
                let saved = try await model.workspace.organize(row)
                model.readingState[row.id] = nil
                if model.current?.id == saved.id { model.current = saved }
                model.refresh()
            } catch {
                if !Task.isCancelled {
                    self.error = (error as? WorkspaceError)?.errorDescription ?? L10n.text("操作失败，请稍后重试。")
                    if case WorkspaceError.conflict = error { model.refresh() }
                }
            }
        }
    }

    private func discover() async {
        guard let source else { return }
        let skip = Set(model.linked.map(\.id))
        do {
            let candidates = try await model.workspace.relatedSources(to: source, project: model.knowledgeProject)
            try Task.checkCancellation()
            related = candidates.filter { candidate in
                guard !skip.contains(candidate.id), candidate.id.key != row.projectID else { return false }
                guard bookmark else { return true }
                let layout = model.workspace[candidate.id.feature]?.layout
                if layout == .projects { return false }
                let name = candidate.title as NSString
                let genericImage = [L10n.text("图片"), L10n.text("图像"), "image", "screenshot"].contains(name.deletingPathExtension.lowercased())
                return !genericImage || !["jpeg", "jpg", "png", "heic", "webp", "gif"].contains(name.pathExtension.lowercased())
            }
            pluginMatches = []
            if let host = model.workspace.externalPlugins, let first = model.workspace.discoveryTerms(for: source).first {
                let matches = try await host.search(first)
                if !Task.isCancelled { pluginMatches = matches }
            }
        } catch { if !Task.isCancelled { self.error = L10n.text("部分相关资料暂时无法读取。") } }
    }
}
