import SwiftUI
import RecallContracts

struct XPostSettings: View {
    let settings: WebPreferences
    let service: any XPostServing
    @State private var mode: XPostMode
    @State private var token = ""
    @State private var message: String?
    @State private var saving = false

    init(settings: WebPreferences, service: any XPostServing) {
        self.settings = settings
        self.service = service
        _mode = State(initialValue: settings.xPostMode)
    }

    var body: some View {
        SettingsGroup(L10n.text("X 推文与博主")) {
            SettingRow(L10n.text("读取方式")) {
                RecallSelect(title: L10n.text("X 读取方式"), selection: $mode, options: [
                    (.fx, L10n.text("FxEmbed 图文")), (.official, L10n.text("官方 API v2")),
                    (.embed, L10n.text("oEmbed 文字预览")), (.local, L10n.text("仅保存链接"))
                ])
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(explanation).font(ContentFont.caption).foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if mode == .official {
                    RecallSecureField(L10n.text("Bearer 令牌，留空沿用钥匙串"), text: $token)
                    HStack {
                        RecallButton(L10n.text("保存令牌")) { update(token) }.buttonStyle(Pill()).disabled(token.isEmpty)
                        RecallButton(L10n.text("移除令牌")) { update(nil) }.buttonStyle(FlatButton(.compact))
                        if saving { RecallLoading(L10n.text("正在更新钥匙串")) }
                    }
                    if let message { Text(message).font(ContentFont.caption).foregroundStyle(Palette.secondary) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14).background(Palette.surface)
        }
        .disabled(saving)
        .onChange(of: mode) { _, next in
            settings.xPostMode = next
            token = ""
            message = nil
        }
    }

    private var explanation: String {
        switch mode {
        case .local: L10n.text("新收藏的推文和博主主页只保存网址和你的备注。")
        case .embed: L10n.text("从 X 获取作者、日期和推文文字预览。长推文可能被截断，图片和视频封面需另行补全。博主主页仅保存链接。")
        case .fx: L10n.text("保存或刷新时向第三方 FxEmbed 发送推文 ID 或博主用户名、用户 ID，获取公开图文及主页资料。推文在服务暂时不可用时显示文字预览，可在预览中读取串文。")
        case .official: L10n.text("新收藏及刷新时使用 X API 读取图文、互动数据及博主资料，可能产生费用。令牌仅保存在本机钥匙串。")
        }
    }

    private func update(_ value: String?) {
        saving = true
        message = nil
        Task {
            defer { saving = false }
            do {
                try await service.setToken(value)
                token = ""
                message = value == nil ? L10n.text("已移除令牌") : L10n.text("已保存到钥匙串")
            } catch {
                message = (error as? WorkspaceError)?.errorDescription ?? L10n.text("钥匙串操作失败。")
            }
        }
    }
}
