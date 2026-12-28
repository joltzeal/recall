import SwiftUI
import RecallContracts

struct ProgressHistory: View {
    let reader: any ProgressReading
    let record: WorkspaceRecord
    @State private var expanded = false
    @State private var loadingFirstPage = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RecallButton { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    if expanded && loadingFirstPage {
                        RecallLoading(L10n.text("正在读取进度历史")).controlSize(.mini).frame(width: 14)
                    } else {
                        Glyph("History", 14)
                    }
                    Text(L10n.text("进度历史"))
                    DisclosureGlyph(open: expanded)
                }.frame(height: 26)
            }.buttonStyle(FlatButton()).foregroundStyle(Palette.nav)
                .accessibilityValue(expanded ? L10n.text("已展开") : L10n.text("已收起"))
            if expanded {
                Entries(reader: reader, id: record.id, loadingFirstPage: $loadingFirstPage).id(record.revision)
            }
        }.padding(.top, 6).recallAnimation(value: expanded)
    }

    private struct Entries: View {
        let reader: any ProgressReading
        let id: RecordID
        @Binding var loadingFirstPage: Bool
        @State private var entries = [ProgressEntry]()
        @State private var limit = 10
        @State private var loading = true
        @State private var failed = false
        @State private var more = false

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(entries) { entry in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(entry.recorded, format: .dateTime.year().month().day().hour().minute())
                            .font(ContentFont.caption).foregroundStyle(Palette.muted)
                        if !entry.last.isEmpty { Text(entry.last) }
                        if !entry.next.isEmpty { Text(L10n.text("下一步　") + entry.next).foregroundStyle(Palette.nav) }
                        if entry.last.isEmpty && entry.next.isEmpty {
                            Text(L10n.text("已清空进度和下一步")).foregroundStyle(Palette.muted)
                        }
                    }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if failed || more {
                    HStack {
                        RecallButton(failed ? L10n.text("读取失败，重试") : L10n.text("查看更多")) {
                            if !failed { limit += 10 }
                            loading = true
                        }.disabled(loading)
                        if loading && !entries.isEmpty {
                            RecallLoading(L10n.text("正在读取更早进度")).controlSize(.mini)
                        }
                    }
                } else if entries.isEmpty && !loading {
                    Text(L10n.text("暂无进度记录")).font(ContentFont.record).foregroundStyle(Palette.muted)
                }
            }
            .buttonStyle(FlatButton()).foregroundStyle(Palette.secondary)
            .padding(.leading, 14).overlay(alignment: .leading) { Palette.outline.frame(width: 1) }
            .task(id: loading) {
                guard loading else { return }
                loadingFirstPage = entries.isEmpty
                do {
                    let result = try await reader.history(for: id, limit: limit + 1)
                    guard !Task.isCancelled else { return }
                    entries = Array(result.prefix(limit))
                    more = result.count > limit
                    failed = false
                } catch {
                    guard !Task.isCancelled else { return }
                    failed = true
                }
                loadingFirstPage = false
                loading = false
            }
        }
    }
}
