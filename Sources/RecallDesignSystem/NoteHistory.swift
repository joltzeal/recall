import SwiftUI
import RecallContracts

struct NoteHistory: View {
    let model: Workbench
    let current: WorkspaceRecord
    let archive: any NoteArchive
    let stage: (Draft, Int) -> Void
    @State private var versions = [WorkspaceRecord]()
    @State private var selected: WorkspaceRecord?
    @State private var loading = true
    @State private var imageActivity: String?
    @State private var more = false
    @State private var failure: String?
    @State private var restoreError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Glyph("History")
                Text(L10n.text("版本历史")).font(ContentFont.title).fixedSize()
                Text(current.title).lineLimit(1).foregroundStyle(Palette.muted).recallHelp(current.title)
                Spacer(minLength: 8)
                if let imageActivity, !loading { RecallLoading(imageActivity).controlSize(.mini) }
                IconButton("X", L10n.text("关闭")) { model.sheet = nil }.recallShortcut(.cancel)
            }.panelHeader()
            if let selected {
                comparison(selected)
            } else if loading {
                RecallLoading(L10n.text("正在读取历史版本"), delayed: true).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure {
                EmptyState("History", failure) {
                    RecallButton(L10n.text("重试")) { loading = true }
                }
            } else {
                EmptyState("History", L10n.text("还没有历史版本"), hint: L10n.text("下次保存修改后，可在这里对照旧版本。"))
            }
        }.frame(width: 680, height: 458)
        .onPreferenceChange(LoadingActivity.self) { imageActivity = $0 }
        .task(id: loading) {
            guard loading else { return }
            let cursor = versions.last?.revision ?? current.revision
            failure = nil
            do {
                let page = try await archive.revisions(for: current.id, before: cursor, limit: 11)
                try Task.checkCancellation()
                more = page.count > 10
                versions += page.prefix(10)
                if selected == nil { selected = versions.first }
            } catch {
                guard !Task.isCancelled else { return }
                failure = L10n.text("历史版本读取失败")
            }
            loading = false
        }
    }

    @ViewBuilder private func comparison(_ old: WorkspaceRecord) -> some View {
        HStack(spacing: 8) {
            Text(L10n.text("当前 v%@", "\(current.revision)")).fontWeight(.medium)
            Spacer()
            if loading {
                RecallLoading(L10n.text("正在读取更早版本")).controlSize(.mini)
            } else if let failure {
                Text(failure).foregroundStyle(Palette.warning)
                RecallButton(L10n.text("重试")) { loading = true }
            } else if more {
                RecallButton(L10n.text("加载更早版本")) { loading = true }
            }
            RecallSelect(title: L10n.text("对照版本"), selection: Binding(
                get: { old.revision },
                set: { revision in
                    if let version = versions.first(where: { $0.revision == revision }) {
                        selected = version
                        restoreError = nil
                    }
                }
            ), options: versions.map { ($0.revision, versionLabel($0)) }, compact: true).fixedSize()
        }
        .font(ContentFont.caption).buttonStyle(FlatButton(.compact))
        .padding(.horizontal, 16).frame(height: ControlMetrics.tabBar)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                let changes = keys.filter { current.value($0) != old.value($0) }
                Text(changes.isEmpty ? L10n.text("两版内容一致") : L10n.text("有变化的字段 · ") + changes.map(label).joined(separator: "、"))
                    .foregroundStyle(Palette.secondary)
                ForEach(changes + keys.filter { !changes.contains($0) }, id: \.self) { key in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(label(key)).font(ContentFont.heading)
                            .foregroundStyle(changes.contains(key) ? Palette.gold : Palette.muted)
                        HStack(alignment: .top, spacing: 12) {
                            value(current, key)
                            value(old, key)
                        }
                    }
                }
            }.padding(16)
        }.id(old.revision).background(Palette.input)
        Palette.divider.frame(height: 0.5)
        HStack(spacing: 12) {
            if let restoreError {
                Text(restoreError).foregroundStyle(Palette.warning)
            } else {
                Text(L10n.text("保存修改后生成新版本，沿用当前手动关联。标题、正文、标签、截图或独立摘要变化时，保存会清除 AI 整理、关键词和追问。"))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            RecallButton(L10n.text("将 v%@ 载入草稿", "\(old.revision)")) { restore(old) }
                .buttonStyle(PrimaryButton()).fixedSize()
        }.font(ContentFont.caption).padding(14)
    }

    private let keys = ["title", "summary", "body", "insight", "insightTags", "followUp",
                        "imageID", "sources", "kind", "tags", "pinned", "projectID"]

    private func label(_ key: String) -> String {
        switch key {
        case "summary": L10n.text("独立摘要")
        case "insight": L10n.text("AI 整理")
        case "insightTags": L10n.text("AI 关键词")
        case "followUp": L10n.text("建议追问")
        case "imageID": L10n.text("截图")
        case "sources": L10n.text("来源笔记")
        default: model.workspace[current.id.feature]?.fields.first { $0.id == key }?.label ?? key
        }
    }

    private func versionLabel(_ row: WorkspaceRecord) -> String {
        let date = row.updated?.formatted(.dateTime.year().month().day().hour().minute()) ?? ""
        return L10n.text("历史 v%@  ", "\(row.revision)") + date
    }

    private func value(_ row: WorkspaceRecord, _ key: String) -> some View {
        let content = display(row, key)
        return VStack(alignment: .leading, spacing: 6) {
            if key == "imageID", let image = row.imageID {
                NoteImage(record: row.id, imageID: image, archive: archive)
            }
            Text(verbatim: content)
                .font(key == "imageID" || key == "sources" ? ContentFont.caption : ContentFont.record)
                .lineSpacing(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                .accessibilityLabel("v\(row.revision) \(label(key))，\(content)")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func display(_ row: WorkspaceRecord, _ key: String) -> String {
        let raw = row.value(key)
        switch key {
        case "title": return raw.isEmpty ? L10n.text("%@（自动标题）", "\(row.title)") : raw
        case "projectID":
            if raw.isEmpty { return L10n.text("未归类") }
            let title = model.projects.first { $0.id.key == row.projectID }?.title ?? L10n.text("项目不可用")
            return title + "\n" + raw
        case "pinned": return row.pinned ? L10n.text("是") : L10n.text("否")
        case "kind": return row.noteKind.label
        case "sources": return raw.isEmpty ? L10n.text("无") : raw.replacingOccurrences(of: ",", with: "\n")
        default: return raw.isEmpty ? L10n.text("（空）") : raw
        }
    }

    private func restore(_ old: WorkspaceRecord) {
        do {
            let draft = try current.restoring(old)
            stage(draft, old.revision)
        } catch {
            restoreError = (error as? WorkspaceError)?.errorDescription ?? L10n.text("无法载入此版本。请重新打开历史。")
        }
    }
}
