import SwiftUI
import RecallContracts

extension EnvironmentValues {
    @Entry package var proximity: (any ProximityServing)? = nil
}

struct ProximitySettingsPage: View {
    let service: any ProximityServing
    @State private var confirmingTest = false
    @State private var enableAfterTest = false
    @State private var selectingToEnable = false
    @State private var showAccessHelp = false
    @State private var accessCheck = 0
    @State private var editingLogin = false
    @State private var password = ""
    @State private var loginError: String?
    @FocusState private var loginFocused: Bool

    private var settings: ProximitySettings { service.settings }

    enum ActivationStep {
        case chooseDevice, grantAccess, testLock, ready
    }

    var activationStep: ActivationStep {
        if settings.enabled { return .ready }
        if settings.binding == nil { return .chooseDevice }
        if service.lockAccess != .granted { return .grantAccess }
        if !settings.tested { return .testLock }
        return .ready
    }

    private var lockDetail: String {
        if service.activity == .testing { return service.status }
        switch activationStep {
        case .chooseDevice: return L10n.text("打开开关，选择 iPhone 或其他随身设备。")
        case .grantAccess: return L10n.text("Recall 尚无法发送锁屏快捷键 ⌃⌘Q。")
        case .testLock: return L10n.text("打开开关，确认锁屏测试。测试通过后自动启用。")
        case .ready: return service.bluetoothIssue ?? service.status
        }
    }

    func changeEnabled(_ enabled: Bool) {
        guard enabled else { service.setEnabled(false); return }
        service.refresh()
        switch activationStep {
        case .chooseDevice:
            selectingToEnable = true
            service.scan()
        case .grantAccess: showAccessHelp = true
        case .testLock:
            enableAfterTest = true
            confirmingTest = true
        case .ready: service.setEnabled(true)
        }
    }

    func select(_ device: ProximityDevice) {
        service.select(device)
        guard service.activity == .idle, selectingToEnable else { return }
        selectingToEnable = false
        changeEnabled(true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.readingGap) {
            switch service.activity {
            case .scanning:
                discovery
            case .preparing(let device), .calibrating(let device):
                calibration(device)
            case .trial:
                SettingsGroup(L10n.text("试运行")) {
                    SettingRow(service.status, L10n.text("带上设备离开，再走回桌前。试运行期间只显示判断结果。")) {
                        RecallButton(L10n.text("结束试运行"), action: service.endSetup).buttonStyle(Pill())
                    }
                    signalChart
                }
            case .idle, .testing:
                overview
            }
            if let issue = service.bluetoothIssue {
                SettingRow(issue) {
                    RecallButton(L10n.text("蓝牙权限…")) { service.open(.bluetooth) }.buttonStyle(Pill())
                }
            }
            if !editingLogin, let result = service.result {
                Text(verbatim: result).font(ContentFont.caption).foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(service.updatingLogin)
        .task(id: accessCheck) {
            service.refresh()
            for _ in 0..<3 {
                guard settings.binding != nil, service.lockAccess != .granted else { return }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                service.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            accessCheck += 1
        }
        .onChange(of: service.lockAccess) { _, access in
            if access == .granted { showAccessHelp = false }
        }
        .onDisappear {
            selectingToEnable = false
            closeLogin()
            service.endSetup()
        }
        .onChange(of: service.activity) { _, _ in closeLogin() }
        .recallConfirmation(L10n.text("现在锁定 Mac？"), isPresented: $confirmingTest) {
            RecallButton(L10n.text("取消"), role: .cancel) {}
            RecallButton(enableAfterTest ? L10n.text("测试并启用") : L10n.text("立即锁屏")) {
                service.testLock(enableOnSuccess: enableAfterTest)
            }
        } message: {
            Text(enableAfterTest
                 ? L10n.text("Recall 会立即锁定 Mac。确认锁屏和解锁成功后，自动开启离席锁屏。")
                 : L10n.text("Recall 会发送 ⌃⌘Q。解锁后回到这里查看结果，再开启离席锁屏。"))
        }
    }

    @ViewBuilder private var overview: some View {
        SettingsGroup(L10n.text("离开时")) {
            SettingToggle(L10n.text("自动锁定 Mac"), lockDetail,
                          isOn: Binding(get: { settings.enabled }, set: changeEnabled))
            if let binding = settings.binding {
                if service.lockAccess != .granted { accessSettings }
                SettingRow(binding.device.name, thresholds(binding)) {
                    RecallButton(L10n.text("更换设备"), action: service.scan).buttonStyle(Pill())
                }
                if !service.history.isEmpty { signalChart }
                SettingRow(L10n.text("检测范围"), binding.isCalibrated ? nil : L10n.text("使用默认范围，距离不合适时可校准。")) {
                    if binding.isCalibrated {
                        RecallButton(L10n.text("恢复默认"), action: service.restoreDefaultRange)
                    }
                    RecallButton(binding.isCalibrated ? L10n.text("重新校准") : L10n.text("校准"),
                                 action: service.prepareCalibration).buttonStyle(Pill())
                    RecallButton(L10n.text("试运行"), action: service.trial).buttonStyle(Pill())
                }
                if settings.enabled {
                    SettingRow(L10n.text("临时暂停")) {
                        RecallButton(settings.pausedUntil == nil ? L10n.text("暂停一小时") : L10n.text("立即恢复"),
                                     action: service.togglePause).buttonStyle(Pill())
                    }
                }
            } else {
                SettingRow(L10n.text("随身设备"), L10n.text("选好手表或手机后即可测试锁屏。")) {
                    RecallButton(L10n.text("查找设备"), action: service.scan).buttonStyle(PrimaryButton())
                }
            }
        }
        .disabled(service.activity == .testing)

        SettingsGroup(L10n.text("返回时")) {
            SettingToggle(L10n.text("自动解锁 Mac"), unlockDetail,
                          isOn: Binding(get: { settings.unlockOnReturn }, set: changeUnlock))
            if let device = settings.binding?.device, !device.watchOnly || settings.login != nil {
                loginSettings(device)
            }
            SettingRow(L10n.text("通过 Apple Watch 自动解锁"), watchDetail) {
                RecallButton(L10n.text("前往设置…")) { service.open(.watch) }.buttonStyle(Pill())
            }
            if !settings.unlockOnReturn && !editingLogin {
                SettingToggle(L10n.text("返回时唤醒显示器"), L10n.text("随身设备靠近时只请求亮屏一次。"),
                              isOn: Binding(get: { settings.wakeWithoutWatch == true }, set: service.setWakeWithoutWatch))
            }
        }
        .disabled(service.activity == .testing)
        if settings.binding != nil {
            SettingsGroup(L10n.text("锁屏条件")) {
                timing
                if service.lockAccess == .granted {
                    SettingRow(L10n.text("锁屏测试"), settings.tested ? L10n.text("上次测试已通过。") : L10n.text("首次启用前，先确认系统能响应锁屏快捷键。")) {
                        RecallButton(L10n.text("测试锁屏")) {
                            enableAfterTest = false
                            confirmingTest = true
                        }.buttonStyle(Pill())
                    }
                }
            }
            .disabled(service.activity == .testing)
        }
    }

    @ViewBuilder private var accessSettings: some View {
        SettingRow(L10n.text("锁屏快捷键权限"), accessDetail) {
            RecallButton(L10n.text("重新检测")) {
                showAccessHelp = true
                accessCheck += 1
            }
            RecallButton(L10n.text("前往授权…")) {
                showAccessHelp = true
                service.open(.accessibility)
            }.buttonStyle(Pill())
        }
        if showAccessHelp || service.appLocation == .multiple {
            SettingRow(L10n.text("当前运行的 Recall"), locationDetail) {
                RecallButton(L10n.text("在 Finder 中显示")) { service.open(.revealApp) }.buttonStyle(Pill())
            }
        }
    }

    private var accessDetail: String? {
        switch service.lockAccess {
        case .granted: nil
        case .accessibilityRequired: L10n.text("在「隐私与安全性」的「辅助功能」中允许 Recall。")
        case .systemControlRequired: L10n.text("在「系统与 App 保护覆盖」中检查 Recall 的「控制整台 Mac 和所有 App」权限。")
        case .limitedToApps: L10n.text("Recall 仅获准控制部分 App。请在系统设置中检查「控制整台 Mac 和所有 App」。")
        case .shortcutUnavailable: L10n.text("辅助功能已授权，快捷键权限尚未生效。请退出并重新打开 Recall。")
        }
    }

    private var locationDetail: String {
        switch service.appLocation {
        case .multiple: L10n.text("有多个 Recall 正在运行。请保存工作并全部退出，再从「应用程序」打开。")
        case .other: L10n.text("当前副本位于「应用程序」以外。请确认授权的是正在运行的这份 Recall。")
        case .applications: L10n.text("当前副本位于「应用程序」。若更新后授权失效，请移除旧授权并重新添加这份 Recall。")
        }
    }

    private var watchDetail: String {
        switch service.watch {
        case .available: L10n.text("手表可用，返回时优先由 macOS 原生解锁。")
        case .unavailable: L10n.text("手表已配对。佩戴已解锁的手表靠近后，自动切换到原生解锁。")
        case .unpaired: L10n.text("在「触控 ID 与密码」或「登录密码」中开启 Apple Watch。")
        }
    }

    private var unlockDetail: String {
        if settings.binding == nil { return L10n.text("打开开关，选择 iPhone 或其他随身设备。") }
        if !settings.enabled { return L10n.text("开启离席锁屏后生效。Apple Watch 可用时优先使用原生解锁。") }
        return L10n.text("仅在 Recall 自动锁屏后 30 分钟内尝试一次。Apple Watch 可用时优先使用原生解锁。")
    }

    private var loginDetail: String {
        if settings.binding?.device.watchOnly == true { return L10n.text("上一台设备的密码已停用。Apple Watch 仅使用原生解锁。") }
        if settings.login?.suspended == true { return L10n.text("密码解锁已暂停。请为当前设备重新设置。") }
        if settings.login != nil {
            return settings.unlockOnReturn ? L10n.text("手表不可用时，随身设备靠近并连接后自动输入密码。")
                : L10n.text("密码已存入本机钥匙串，自动解锁已关闭。")
        }
        return L10n.text("只带 iPhone 返回时，可使用钥匙串中的 Mac 登录密码自动解锁。")
    }

    func changeUnlock(_ enabled: Bool) {
        closeLogin()
        service.refresh()
        if enabled && settings.binding == nil {
            service.scan()
        } else if enabled && service.watch == .unpaired && settings.binding?.device.watchOnly == true {
            service.open(.watch)
        } else if enabled && service.watch == .unpaired && settings.configuredLogin == nil {
            editingLogin = true
        } else {
            service.setUnlockOnReturn(enabled)
        }
    }

    @ViewBuilder private func loginSettings(_ device: ProximityDevice) -> some View {
        SettingRow(L10n.text("Mac 登录密码"), loginDetail) {
            if service.updatingLogin {
                RecallLoading(L10n.text("正在更新钥匙串"))
            } else if !editingLogin {
                if settings.login != nil {
                    RecallButton(L10n.text("移除")) { updateLogin(nil) }
                }
                if !device.watchOnly {
                    RecallButton(settings.login == nil ? L10n.text("设置密码…") : L10n.text("更新密码…")) {
                        editingLogin = true
                    }.buttonStyle(Pill())
                }
            }
        }
        if editingLogin {
            VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                Text(L10n.text("密码仅存入本机钥匙串。任何人带着「%@」靠近这台 Mac 都可能触发解锁。", device.name))
                    .font(ContentFont.caption).foregroundStyle(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                RecallSecureField(L10n.text("Mac 登录密码"), text: $password)
                    .focused($loginFocused)
                    .onAppear { loginFocused = true }
                if let loginError {
                    Text(verbatim: loginError).font(ContentFont.caption).foregroundStyle(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    RecallButton(L10n.text("取消"), action: closeLogin)
                    RecallButton(L10n.text("保存并开启自动解锁")) { updateLogin(password) }
                        .buttonStyle(PrimaryButton()).disabled(password.isEmpty)
                }
            }
            .padding(ControlMetrics.popoverInset)
            .background(Palette.input)
        }
    }

    private func closeLogin() {
        password = ""
        loginError = nil
        editingLogin = false
    }

    private func updateLogin(_ value: String?) {
        Task {
            loginError = nil
            if await service.updateLogin(password: value) {
                closeLogin()
            } else if editingLogin {
                loginError = service.result
            }
        }
    }

    private func thresholds(_ binding: ProximityBinding) -> String {
        L10n.text("离席 %@ dBm · 返回 %@ dBm", String(binding.departure), String(binding.arrival))
    }

    @ViewBuilder private var timing: some View {
        SettingRow(L10n.text("离开多久后锁屏")) {
            RecallSelect(title: L10n.text("离开多久后锁屏"), selection: Binding(
                get: { settings.delay }, set: { service.setTiming(delay: $0, timeout: settings.timeout) }
            ), options: ProximitySettings.delays.map { ($0, L10n.text("%@ 秒", String($0))) })
        }
        SettingRow(L10n.text("设备失联后锁屏"), L10n.text("本机蓝牙关闭或权限失效时暂停判断。")) {
            RecallSelect(title: L10n.text("设备失联后锁屏"), selection: Binding(
                get: { settings.timeout }, set: { service.setTiming(delay: settings.delay, timeout: $0) }
            ), options: ProximitySettings.timeouts.map {
                ($0, $0 == 0 ? L10n.text("关闭") : L10n.text("%@ 秒", String($0)))
            })
        }
    }

    private var discovery: some View {
        SettingsGroup(L10n.text("随身设备")) {
            SettingRow(service.status, L10n.text("将设备移近或移远，观察信号变化来辨认同名设备。")) {
                RecallButton(L10n.text("重新查找"), action: service.scan).buttonStyle(Pill())
                RecallButton(L10n.text("取消")) {
                    selectingToEnable = false
                    service.endSetup()
                }
            }
            ForEach(service.candidates) { item in
                let value = item.signal.map { "\($0) dBm" } ?? L10n.text("已连接")
                SettingRow(item.device.name, "\(item.id.uuidString.prefix(8)) · \(value)") {
                    RecallButton(L10n.text("选择")) { select(item.device) }.buttonStyle(Pill())
                }
            }
        }
    }

    private func calibration(_ device: ProximityDevice) -> some View {
        SettingsGroup(device.name) {
            if case .preparing = service.activity {
                SettingRow(L10n.text("校准检测范围"), L10n.text("先在桌前停留 20 秒，用 10 秒走到门口，再停留 20 秒。采样会自动切换。")) {
                    RecallButton(L10n.text("开始校准"), action: service.calibrate)
                        .buttonStyle(PrimaryButton()).disabled((service.history.last ?? nil) == nil)
                }
            } else {
                SettingRow(service.status) { EmptyView() }
            }
            signalChart
            SettingRow(L10n.text("校准期间暂停自动锁屏")) {
                RecallButton(L10n.text("更换设备"), action: service.scan).buttonStyle(Pill())
                RecallButton(L10n.text("取消"), action: service.endSetup)
            }
        }
    }

    private var signalChart: some View {
        let signal = (service.history.last ?? nil).map { "\($0) dBm" } ?? L10n.text("等待信号")
        let points = Array<Int?>(repeating: nil, count: max(0, 60 - service.history.count))
            + service.history.map { $0.map { $0 + 127 } }
        var series = [RecallTrend.Series]()
        if let binding = settings.binding, service.activity == .idle || service.activity == .trial {
            series.append(.init(values: Array(repeating: binding.departure + 127, count: 60), tint: Palette.gold))
        }
        series.append(.init(values: points, tint: DashboardTheme.sky))
        return VStack(alignment: .leading, spacing: ControlMetrics.inset) {
            HStack {
                Text(L10n.text("最近 60 秒"))
                Spacer()
                Text(verbatim: signal).monospacedDigit()
            }
            .font(ContentFont.caption).foregroundStyle(Palette.secondary)
            RecallTrend(series: series).frame(height: SiteTheme.chartHeight)
                .accessibilityLabel(signal)
        }
        .padding(ControlMetrics.popoverInset)
        .background(Palette.input)
    }
}
