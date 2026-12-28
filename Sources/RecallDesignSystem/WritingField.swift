import SwiftUI
import RecallContracts

struct WritingField: View {
    let action: WritingAction
    let provider: (any TextGeneration)?
    @Binding var values: Values
    @Binding var generating: Bool
    @Binding var reference: Bool
    @Binding var writeOnCreate: Bool
    let editing: Bool
    let reviewDocument: (() -> Void)?
    var groupActions = false
    @State private var expanded = false
    @State private var request: UUID?
    @State private var failure: String?
    @State private var previous: String?
    @FocusState private var focused: Bool

    private var text: Binding<String> {
        Binding(get: { values[action.output] ?? "" }, set: { values[action.output] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                if request != nil {
                    RecallLoading(L10n.text("正在生成%@", action.label), showsLabel: true).controlSize(.mini)
                    RecallButton(L10n.text("取消")) { stop() }.buttonStyle(FlatButton(.compact))
                } else {
                    RecallButton {
                        if let reviewDocument {
                            reviewDocument()
                            return
                        }
                        failure = nil
                        generating = true
                        request = UUID()
                    } label: {
                        HStack(spacing: 5) {
                            Glyph("sparkles", 12)
                            Text((reviewDocument == nil ? L10n.text("AI 生成") : L10n.text("AI 更新")) + action.label)
                        }.foregroundStyle(Palette.focus)
                    }.buttonStyle(FlatButton(.compact)).disabled(generating).recallHelp(reviewDocument == nil ? action.sourceHint : L10n.text("先选择材料，再预览发送内容。"))
                    if let referenceLabel = action.referenceLabel, reviewDocument == nil {
                        if action.allowsCreation && !editing && text.wrappedValue.isEmpty {
                            RecallCheckbox(L10n.text("创建时生成"), isOn: $writeOnCreate)
                                .recallHelp(action.sourceHint)
                        }
                        RecallCheckbox(referenceLabel, isOn: $reference)
                            .recallHelp(action.sourceHint)
                    }
                    if !groupActions { Spacer(minLength: 0) }
                    if let previous {
                        RecallButton(L10n.text("恢复原文")) {
                            text.wrappedValue = previous
                            self.previous = nil
                        }.buttonStyle(FlatButton(.compact))
                    }
                    if !expanded && text.wrappedValue.isEmpty {
                        RecallButton { expanded = true; focused = true } label: {
                            if groupActions { RecallLabel(L10n.text("手写%@", action.label), symbol: "Pencil", size: 12) }
                            else { Text(L10n.text("手写%@", action.label)) }
                        }.buttonStyle(FlatButton(.compact))
                    } else {
                        RecallButton(L10n.text("清空%@", action.label)) {
                            if !text.wrappedValue.isEmpty { previous = text.wrappedValue }
                            text.wrappedValue = ""
                            expanded = false
                        }.buttonStyle(FlatButton(.compact))
                    }
                }
            }.frame(height: ControlMetrics.compactHeight).font(ContentFont.caption).foregroundStyle(Palette.nav)
            if expanded || !text.wrappedValue.isEmpty {
                RecallTextArea(title: action.label, text: text).focused($focused)
                    .frame(height: action.allowsCreation ? 86 : 66)
            }
            if let failure {
                Text(failure).font(ContentFont.caption).foregroundStyle(Palette.warning).lineLimit(2)
            }
        }
        .padding(.horizontal, ControlMetrics.fieldGroupInset)
        .task(id: request) {
            guard let request else { return }
            let source = values
            defer { if !Task.isCancelled && request == self.request { stop() } }
            do {
                guard let provider else { throw WorkspaceError.invalid(L10n.text("请先在设置中配置 AI 服务。")) }
                let useReference = action.referenceLabel != nil && reference
                let generated = try await action.generate(using: provider, values: source, includeReference: useReference)
                guard !Task.isCancelled, request == self.request else { return }
                guard values == source else {
                    failure = L10n.text("生成期间内容已变更，请按新内容重新生成。")
                    return
                }
                previous = text.wrappedValue
                if action.allowsCreation { writeOnCreate = false }
                text.wrappedValue = generated
                expanded = true
            } catch {
                guard !Task.isCancelled, request == self.request else { return }
                if case WorkspaceError.invalid(let message) = error {
                    failure = message
                } else {
                    failure = L10n.text("生成失败，请检查模型设置，或直接保存。")
                }
            }
        }
    }

    private func stop() {
        request = nil
        generating = false
    }
}
