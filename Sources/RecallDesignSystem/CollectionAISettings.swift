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
            SettingToggle(L10n.text("智能整理"), L10n.text("按内容主题分组，保留手动归档和移出的选择。"), isOn: $policy.smartFolders)
            if policy.smartFolders {
                FilingSettings(options: $policy.filing)
                SettingRow(L10n.text("整理记录")) {
                    RecallButton(L10n.text("查看与撤销")) { model.collectionPanel = .filing(.history) }.buttonStyle(Pill())
                }
            }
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
        .onChange(of: policy) { _, next in
            service.settings = next
            policy = service.settings
            model.refresh()
        }
    }
}
