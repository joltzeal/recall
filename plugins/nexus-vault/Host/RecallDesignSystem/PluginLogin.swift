import SwiftUI
import RecallContracts

struct PluginLogin: View {
    let name: String
    let server: String
    @Binding var input: Values
    let busy: Bool
    let failure: String?
    let settings: () -> Void
    let signIn: () -> Void
    @FocusState private var focus: Field?

    private enum Field { case email, password }
    private var ready: Bool {
        !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !(input["email"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !(input["password"] ?? "").isEmpty && !busy
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 14) {
                        Glyph.mark("square.stack.3d.up", 26)
                            .frame(width: 50, height: 50)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.text("登录 %@", "\(name)")).font(ContentFont.display)
                            if !server.isEmpty {
                                Text(verbatim: server).foregroundStyle(Palette.muted).textSelection(.enabled)
                            }
                        }
                    }.padding(.bottom, 6)
                    if server.isEmpty {
                        Text(L10n.text("请先在插件设置中填写 HTTPS 服务地址。")).foregroundStyle(Palette.secondary)
                        RecallButton(L10n.text("打开插件设置"), action: settings).buttonStyle(PrimaryButton())
                    } else {
                        field(L10n.text("邮箱"), icon: "envelope") {
                            RecallTextField(L10n.text("邮箱"), text: binding("email"), prompt: Text(verbatim: "name@example.org"), embedded: true)
                                .focused($focus, equals: .email).onSubmit { focus = .password }
                        }
                        field(L10n.text("密码"), icon: "lock") {
                            RecallSecureField(L10n.text("输入密码"), text: binding("password"), embedded: true)
                                .focused($focus, equals: .password).onSubmit { if ready { signIn() } }
                        }
                        if let failure {
                            Text(verbatim: failure).foregroundStyle(Palette.warning).textSelection(.enabled)
                        }
                        RecallButton(action: signIn) {
                            HStack {
                                if busy {
                                    RecallLoading(L10n.text("正在登录"), showsLabel: true)
                                } else {
                                    Text(L10n.text("登录")).fontWeight(.semibold)
                                }
                            }.frame(maxWidth: .infinity, minHeight: 36)
                        }.buttonStyle(PrimaryButton()).disabled(!ready).recallShortcut(.submit)
                    }
                }
                .padding(26).frame(maxWidth: 438)
                .background(Palette.section, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Palette.divider))
                .padding(18).frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .onAppear { if !server.isEmpty { focus = .email } }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { input[key] ?? "" }, set: { input[key] = $0 })
    }

    private func field<Content: View>(_ title: String, icon: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).fontWeight(.medium).foregroundStyle(Palette.secondary)
            HStack(spacing: 10) {
                Glyph(icon, 15).foregroundStyle(Palette.muted).frame(width: 18)
                content()
            }.padding(.horizontal, ControlMetrics.fieldInset).frame(height: ControlMetrics.quickHeight)
                .recallInputGroup()
        }
    }
}
