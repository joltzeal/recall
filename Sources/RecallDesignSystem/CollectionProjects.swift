import SwiftUI
import RecallContracts

struct CollectionProjects: View {
    let model: Workbench
    let row: WorkspaceRecord
    @Binding var expanded: Bool

    var body: some View {
        let keys = row.resourceProjects
        let linked = model.projects.filter { keys.contains($0.id.key) }
        let available = model.projects.filter { !keys.contains($0.id.key) }
        let guidance = ProjectGuidance(row: row, projects: model.projects, policy: model.workspace.webSettings.policy)
        if !linked.isEmpty || !available.isEmpty || guidance.research {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    if !linked.isEmpty || guidance.pending {
                        RecallButton { expanded.toggle() } label: {
                            HStack(spacing: 6) {
                                RecallLabel(title(linked, guidance), symbol: "Folder", size: 14)
                                    .foregroundStyle(Palette.nav)
                                DisclosureGlyph(open: expanded)
                            }
                        }.buttonStyle(FlatButton(.inline)).recallHelp(expanded ? L10n.text("收起关联") : L10n.text("管理关联与建议"))
                    } else {
                        RecallLabel(L10n.text("关联项目"), symbol: "Folder", size: 14).foregroundStyle(Palette.nav)
                    }
                    Spacer()
                    if !available.isEmpty {
                        RecallMenu(.compact) {
                            ForEach(available) { project in
                                RecallButton(project.title) {
                                    expanded = true
                                    model.linkWeb(row, key: project.id.key, origin: .manual)
                                }
                            }
                        } label: { RecallLabel(L10n.text("选择项目"), symbol: "Plus") }
                    }
                }
                if expanded {
                    ForEach(linked) { project in
                        let key = project.id.key
                        let automatic = row.resourceLinks.contains { $0.id == key && $0.origin == .automatic }
                        projectRow(project, status: automatic ? L10n.text("自动关联") : L10n.text("已关联"), reason: nil) {
                            if automatic {
                                RecallButton(L10n.text("撤销")) { model.linkWeb(row, key: key, origin: nil) }.buttonStyle(Pill())
                            }
                            RecallIconMenu(title: L10n.text("管理关联")) {
                                if automatic {
                                    RecallButton(L10n.text("转为手动")) { model.linkWeb(row, key: key, origin: .manual) }
                                }
                                RecallButton(L10n.text("解除关联")) { model.linkWeb(row, key: key, origin: nil) }
                            }
                        }
                    }
                    ForEach(guidance.proposals) { proposal in
                        if let project = available.first(where: { $0.id.key == proposal.id }) {
                            projectRow(project, status: proposal.local ? L10n.text("本地推荐") : L10n.text("模型推荐"), reason: proposal.reason) {
                                RecallButton(L10n.text("关联")) { model.linkWeb(row, key: proposal.id, origin: .accepted) }
                                    .buttonStyle(PrimaryButton()).fixedSize()
                                IconButton("X", L10n.text("忽略建议"), size: 12, box: .compact) {
                                    model.linkWeb(row, key: proposal.id, origin: nil)
                                }
                            }
                        }
                    }
                    if guidance.research {
                        HStack(spacing: 12) {
                            Text(verbatim: row.researchReason ?? L10n.text("建议独立调研此仓库"))
                                .foregroundStyle(Palette.secondary).lineSpacing(4)
                            Spacer(minLength: 0)
                            RecallButton(L10n.text("新建调研…")) { model.collectionPanel = .research(row) }.buttonStyle(Pill())
                            IconButton("X", L10n.text("忽略调研"), size: 12, box: .compact) {
                                model.editCollection {
                                    try await model.workspace.dismissWebResearch(row)
                                    model.refresh()
                                }
                            }
                        }
                    }
                }
            }.disabled(model.busy || row.needsWebWork)
        }
    }

    private func title(_ linked: [WorkspaceRecord], _ guidance: ProjectGuidance) -> String {
        if expanded { return L10n.text("关联项目") }
        if let first = linked.first {
            let extra = linked.count > 1 ? L10n.text(" 等 %@ 个项目", "\(linked.count)") : ""
            return L10n.text("已关联 · ") + first.title + extra + (guidance.pending ? L10n.text(" · 有新建议") : "")
        }
        if let first = guidance.proposals.first { return L10n.text("建议关联 · ") + first.title }
        return L10n.text("建议独立调研")
    }

    private func projectRow<Actions: View>(_ project: WorkspaceRecord, status: String, reason: String?,
                                           @ViewBuilder actions: () -> Actions) -> some View {
        let tint = reason == nil ? Palette.tones[2] : Palette.focus
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(spacing: 12) {
            Glyph(reason == nil ? "CircleCheck" : "Folder", 19)
                .frame(width: 36, height: 36).foregroundStyle(tint)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    RecallButton(project.title) {
                        if case .viewer = model.collectionPanel { model.collectionPanel = nil }
                        model.open(project)
                    }
                        .lineLimit(1)
                        .font(ContentFont.title).buttonStyle(FlatButton(.inline)).recallHelp(project.title)
                    Text(status).font(ContentFont.caption).foregroundStyle(tint).fixedSize()
                }
                if let reason {
                    Text(verbatim: reason).foregroundStyle(Palette.secondary).lineSpacing(3).textSelection(.enabled)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            actions()
        }
        .padding(15)
        .background(tint.opacity(0.075), in: shape)
        .overlay(shape.strokeBorder(tint.opacity(0.18)).allowsHitTesting(false))
    }
}
