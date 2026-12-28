import AppKit
import SwiftUI
import RecallContracts

@MainActor
func chooseDirectory(prompt: String = L10n.text("选择文件夹")) -> URL? {
    RecallFilePanel.open(.directory, title: L10n.text("项目目录"), prompt: prompt).first
}

struct ProjectDirectory: View {
    let model: Workbench
    let record: WorkspaceRecord
    @State private var opening = false
    @State private var failure: String?
    private var path: String { record.value("path") }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Glyph("Folder")
                Text(L10n.text("项目目录")).padding(.trailing, 12)
                if !path.isEmpty {
                    Text(path).font(ContentFont.code)
                        .lineLimit(1).truncationMode(.middle).recallHelp(path)
                        .foregroundStyle(Palette.secondary).textSelection(.enabled)
                    Spacer(minLength: 0)
                    IconButton("Copy", L10n.text("复制项目目录"), size: 14, box: .compact) { model.copy(path) }
                    if model.openDirectory != nil {
                        RecallButton(failure == nil ? L10n.text("在 Finder 打开") : L10n.text("重试")) { opening = true }
                            .disabled(opening).fixedSize()
                    }
                }
                RecallButton(path.isEmpty ? L10n.text("选择目录") : L10n.text("重新关联")) {
                    guard let url = chooseDirectory(prompt: L10n.text("关联此目录")) else { return }
                    failure = nil
                    if url.path != path {
                        var draft = Draft(editing: record)
                        draft.values["path"] = url.path
                        draft.values["projectAccess"] = nil
                        model.commit(draft)
                    }
                }.fixedSize().disabled(opening)
            }.buttonStyle(FlatButton()).foregroundStyle(Palette.nav).frame(height: 34)
            if let failure {
                Text(failure).foregroundStyle(Palette.gold).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: opening) {
            guard opening, let open = model.openDirectory else { return }
            defer { opening = false }
            do {
                try await open(path)
                failure = nil
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}
