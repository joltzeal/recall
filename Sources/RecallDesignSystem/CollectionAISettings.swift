import SwiftUI
import RecallContracts

struct CollectionAISettings: View {
    let model: Workbench
    @State private var policy: CollectionAI.Settings

    init(model: Workbench) {
        self.model = model
        _policy = State(initialValue: model.workspace.collectionAI.settings)
    }

    var body: some View {
        let service = model.workspace.collectionAI
        SettingsGroup(L10n.text("收藏 AI")) {
            SettingToggle(L10n.text("网页分析与调研"), L10n.text("收藏链接时默认分析公开网页、博主简介、推文及引用文字或仓库代码片段。"), isOn: $policy.webEnabled)
            SettingToggle(L10n.text("新收藏的文字与文件摘要"), L10n.text("将新增正文、文件提取文字、图片识别文字和本机识别的画面标签交给文本模型，每条最多 8 KB。"),
                          isOn: $policy.analyzeFiles)
            SettingToggle(L10n.text("智能文件夹"), L10n.text("开启时整理已有授权摘要，之后自动整理新摘要。每次将一条摘要和最多 8 条候选摘要交给决策模型判断共同主题。"),
                          isOn: $policy.smartFolders)
            SettingToggle(L10n.text("标签与规则"), isOn: $policy.enabled)
            if policy.enabled {
                SettingToggle(L10n.text("仅从没有手动标签的收藏取样"), isOn: $policy.untaggedOnly)
                SettingToggle(L10n.text("允许选取图片、音视频和 PDF 的标题"), isOn: $policy.includeMediaTitles)
                SettingRow(L10n.text("每组文字样本上限")) {
                    RecallStepper(L10n.text("%@ 个", "\(policy.sampleLimit)"), value: $policy.sampleLimit, in: 1...5)
                        .fixedSize().accessibilityLabel(L10n.text("每组文字样本上限"))
                }
            }
        }
        .onChange(of: policy) { previous, next in
            service.settings = next
            policy = service.settings
            if !previous.smartFolders && next.smartFolders {
                Task { await model.workspace.intelligence.organizeHistory() }
            }
            model.refresh()
        }
    }
}
