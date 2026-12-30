import Foundation
import IOKit.pwr_mgt
import LocalAuthentication
import Observation
import RecallContracts

/// The system handles Watch authentication when the display wakes. Only an
/// observed locked → unlocked transition establishes that the session opened.
@MainActor
private final class WatchUnlock {
    private var assertion = IOPMAssertionID(kIOPMNullAssertionID)

    static var availability: ProximityWatch {
        guard let watch = LAEnvironment.currentUser.state.companions.first(where: { $0.type == .watch })
        else { return .unpaired }
        return watch.isUsable ? .available : .unavailable
    }

    func wake() -> Bool {
        IOPMAssertionDeclareUserActivity("Recall proximity" as CFString,
                                       kIOPMUserActiveLocal, &assertion) == kIOReturnSuccess
    }
}

@MainActor @Observable
package final class ProximityService: ProximityServing {
    private enum Method { case watch, password }

    private enum Session {
        case monitoring
        case sent(deadline: TimeInterval)
        case locked(deadline: TimeInterval)
        case waitingForLogin(earliest: TimeInterval, deadline: TimeInterval)
        case readingLogin(deadline: TimeInterval)
        case waking(Method, deadline: TimeInterval)
        case external
    }

    private static let key = "recall.proximity.v1"
    private let defaults: UserDefaults
    private let system: any ProximitySystem
    private let radio: any ProximityRadio
    private let uptime: () -> TimeInterval
    private let watchAvailability: () -> ProximityWatch
    private let loginStore: any ProximityLoginStore
    private let wake: () -> Bool
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private(set) var loginTask: Task<Void, Never>?
    private var session = Session.monitoring
    private var detector = ProximityDetector()
    private var calibration: ProximityCalibration?
    private var scanDeadline: TimeInterval?
    private var trialAway = false
    private var enableAfterTest = false
    private var previousTick: TimeInterval?

    package private(set) var settings = ProximitySettings()
    package private(set) var activity = ProximityActivity.idle
    package private(set) var status = L10n.text("已关闭")
    package private(set) var result: String?
    package private(set) var bluetoothIssue: String?
    package private(set) var lockAccess = ProximityLockAccess.accessibilityRequired
    package private(set) var appLocation = ProximityAppLocation.other
    package private(set) var watch = ProximityWatch.unpaired
    package private(set) var updatingLogin = false
    package private(set) var candidates = [ProximityCandidate]()
    package private(set) var history = [Int?]()

    package convenience init(system: any ProximitySystem) {
        let watch = WatchUnlock()
        self.init(system: system, defaults: .standard, radio: BluetoothRadio(),
                  uptime: { ProcessInfo.processInfo.systemUptime },
                  watchAvailability: { WatchUnlock.availability }, wake: watch.wake,
                  loginStore: MacProximityLoginStore())
    }

    init(system: any ProximitySystem, defaults: UserDefaults, radio: any ProximityRadio,
         uptime: @escaping () -> TimeInterval, watchAvailability: @escaping () -> ProximityWatch,
         wake: @escaping () -> Bool, loginStore: any ProximityLoginStore) {
        self.system = system
        self.defaults = defaults
        self.radio = radio
        self.uptime = uptime
        self.watchAvailability = watchAvailability
        self.wake = wake
        self.loginStore = loginStore
    }

    deinit {
        timer?.cancel()
        loginTask?.cancel()
    }

    package func restore() {
        guard let data = defaults.data(forKey: Self.key) else { return }
        guard let saved = try? JSONDecoder().decode(ProximitySettings.self, from: data),
              ProximitySettings.delays.contains(saved.delay),
              ProximitySettings.timeouts.contains(saved.timeout),
              !saved.enabled || (saved.binding != nil && saved.tested),
              saved.binding.map({ binding in
                  binding.isCalibrated ? (-121 ... -7).contains(binding.departure)
                      : binding == ProximityBinding(device: binding.device)
              }) ?? true else {
            result = L10n.text("无法读取离席设置，请重新选择设备。")
            return
        }
        settings = saved
        resume()
    }

    @discardableResult
    private func save(_ change: (inout ProximitySettings) -> Void) -> Bool {
        var next = settings
        change(&next)
        guard let data = try? JSONEncoder().encode(next) else {
            result = L10n.text("离席设置保存失败，请重试。")
            return false
        }
        defaults.set(data, forKey: Self.key)
        guard defaults.data(forKey: Self.key) == data else {
            result = L10n.text("离席设置保存失败，请重试。")
            return false
        }
        settings = next
        return true
    }

    package func refresh() {
        lockAccess = system.lockAccess
        if lockAccess != .granted { appLocation = system.appLocation }
        watch = watchAvailability()
    }

    package func open(_ pane: ProximityPane) {
        system.open(pane)
        refresh()
    }

    package func setEnabled(_ enabled: Bool) {
        guard activity == .idle else { return }
        if enabled {
            refresh()
            guard settings.binding != nil, settings.tested, lockAccess == .granted else {
                result = L10n.text("请先选择设备并完成锁屏测试。")
                return
            }
        }
        guard save({
            $0.enabled = enabled
            $0.pausedUntil = nil
        }) else { return }
        result = nil
        resume()
    }

    package func setTiming(delay: Int, timeout: Int) {
        guard activity == .idle, ProximitySettings.delays.contains(delay),
              ProximitySettings.timeouts.contains(timeout) else { return }
        guard save({
            $0.delay = delay
            $0.timeout = timeout
        }) else { return }
        detector = ProximityDetector()
    }

    package func setUnlockOnReturn(_ enabled: Bool) {
        guard activity == .idle, !updatingLogin else { return }
        refresh()
        guard !enabled || settings.binding != nil else { return }
        if save({ $0.unlockOnReturn = enabled }), !enabled {
            cancelPendingLogin()
        }
    }

    package func updateLogin(password: String?) async -> Bool {
        guard activity == .idle, !updatingLogin, system.screen == .unlocked,
              let device = settings.binding?.device, password == nil || !device.watchOnly else { return false }
        if let password, password.isEmpty || password.contains(where: { $0.isNewline }) || password.contains("\0") {
            result = L10n.text("请输入有效的 Mac 登录密码。")
            return false
        }
        updatingLogin = true
        defer { updatingLogin = false }
        let previous = settings.login
        let wasEnabled = settings.unlockOnReturn
        let replacement = password.map { _ in ProximityLogin(deviceID: device.id) }
        do {
            if let password, let replacement {
                try await loginStore.store(password, for: replacement)
            }
            guard !Task.isCancelled, system.screen == .unlocked, settings.binding?.device == device,
                  save({
                      $0.login = replacement
                      $0.unlockOnReturn = replacement != nil || (wasEnabled && (device.watchOnly || watchAvailability() != .unpaired))
                  }) else {
                if let replacement { try await loginStore.remove(replacement) }
                return false
            }
            if let previous {
                do {
                    try await loginStore.remove(previous)
                } catch {
                    if save({
                        $0.login = previous
                        $0.unlockOnReturn = wasEnabled
                    }), let replacement { try await loginStore.remove(replacement) }
                    throw error
                }
            }
            result = replacement == nil ? L10n.text("已移除登录密码。") : L10n.text("登录密码已保存到本机钥匙串。")
            return true
        } catch {
            result = (error as? WorkspaceError)?.errorDescription ?? L10n.text("钥匙串操作失败。")
            return false
        }
    }

    package func setWakeWithoutWatch(_ enabled: Bool) {
        guard activity == .idle else { return }
        save { $0.wakeWithoutWatch = enabled }
    }

    package func togglePause() {
        guard activity == .idle, settings.enabled else { return }
        let until = settings.pausedUntil == nil ? Date().addingTimeInterval(3600) : nil
        if save({ $0.pausedUntil = until }) { resume() }
    }

    private func resume() {
        stop()
        guard settings.enabled, let binding = settings.binding else {
            status = L10n.text("已关闭")
            return
        }
        if let until = settings.pausedUntil {
            let remaining = until.timeIntervalSinceNow
            if remaining > 0 {
                status = L10n.text("已暂停至 %@", until.formatted(date: .omitted, time: .shortened))
                timer = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(min(remaining, 3600)))
                    if !Task.isCancelled { self?.resume() }
                }
                return
            }
            guard save({ $0.pausedUntil = nil }) else { return }
        }
        refresh()
        guard lockAccess == .granted else { lockFailed(); return }
        start(.idle, device: binding.device)
    }

    private func stop() {
        timer?.cancel()
        timer = nil
        system.stopObserving()
        radio.stop()
        resetSession()
        activity = .idle
        calibration = nil
        trialAway = false
        enableAfterTest = false
        scanDeadline = nil
        previousTick = nil
        bluetoothIssue = nil
        candidates = []
        history = []
    }

    private func resetSession() {
        cancelPendingLogin()
        detector = ProximityDetector()
        session = .monitoring
    }

    private func cancelPendingLogin() {
        loginTask?.cancel()
        loginTask = nil
        switch session {
        case .waitingForLogin, .readingLogin:
            session = .external
            status = L10n.text("Mac 已锁定")
        default: break
        }
    }

    private func start(_ mode: ProximityActivity, device: ProximityDevice?) {
        activity = mode
        status = L10n.text("等待设备靠近")
        radio.start(target: device?.id)
        if mode == .idle || mode == .testing {
            system.observeInterruptions { [weak self] in
                guard let self else { return }
                self.resetSession()
                if self.activity == .testing { self.lockFailed() }
            }
        }
        timer = Task { [weak self] in
            guard !Task.isCancelled else { return }
            // Keep sampling while the window is hidden, allowing normal Mac sleep.
            let token = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Recall proximity monitoring"
            )
            defer { ProcessInfo.processInfo.endActivity(token) }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    package func scan() {
        guard activity != .testing, !updatingLogin else { return }
        stop()
        result = nil
        scanDeadline = uptime() + 20
        start(.scanning, device: nil)
        status = L10n.text("正在查找附近的设备…")
    }

    package func select(_ device: ProximityDevice) {
        guard activity == .scanning, candidates.contains(where: { $0.device == device }) else { return }
        if settings.binding?.device.id != device.id {
            watch = watchAvailability()
            guard save({
                $0.binding = ProximityBinding(device: device)
                $0.login?.suspended = true
                $0.unlockOnReturn = device.watchOnly || watch != .unpaired
                $0.tested = false
                $0.enabled = false
                $0.pausedUntil = nil
            }) else { return }
        }
        result = nil
        resume()
        if !settings.enabled { refresh() }
    }

    package func prepareCalibration() {
        guard activity == .idle, !updatingLogin, let device = settings.binding?.device else { return }
        stop()
        result = nil
        start(.preparing(device), device: device)
    }

    package func restoreDefaultRange() {
        guard activity == .idle, !updatingLogin, let binding = settings.binding, binding.isCalibrated,
              save({ $0.binding = ProximityBinding(device: binding.device) }) else { return }
        result = nil
        resume()
    }

    package func calibrate() {
        guard case .preparing(let device) = activity, bluetoothIssue == nil,
              (history.last ?? nil) != nil else { return }
        activity = .calibrating(device)
        calibration = ProximityCalibration(start: uptime())
        status = L10n.text("请坐在桌前，还需 %@ 秒", "20")
        result = nil
    }

    package func trial() {
        guard activity == .idle, !updatingLogin, let binding = settings.binding else { return }
        stop()
        result = nil
        start(.trial, device: binding.device)
    }

    package func endSetup() {
        if activity.isSetup { resume() }
    }

    package func testLock(enableOnSuccess: Bool = false) {
        guard activity == .idle, !updatingLogin, let device = settings.binding?.device else { return }
        refresh()
        guard lockAccess == .granted else { lockFailed(); return }
        stop()
        enableAfterTest = enableOnSuccess
        result = nil
        start(.testing, device: device)
        sendLock(at: uptime())
    }

    private func sendLock(at now: TimeInterval) {
        guard system.screen == .unlocked, system.lockAccess == .granted, system.requestLock() else {
            lockFailed()
            return
        }
        detector = ProximityDetector()
        session = .sent(deadline: now + 3)
        result = nil
        status = L10n.text("正在确认锁屏…")
    }

    private func lockFailed() {
        stop()
        refresh()
        status = L10n.text("自动锁屏已暂停")
        var disabled = settings
        disabled.enabled = false
        disabled.tested = false
        disabled.pausedUntil = nil
        guard save({ $0 = disabled }) else {
            settings = disabled
            return
        }
        result = lockAccess == .granted ? L10n.text("未确认锁屏，请检查 ⌃⌘Q 快捷键，再测试一次。") : nil
    }

    func tick() {
        let now = uptime()
        if let previousTick, now - previousTick > 4 {
            cancelPendingLogin()
            detector = ProximityDetector()
            history = []
        }
        previousTick = now
        if activity == .scanning {
            if let scanDeadline {
                bluetoothIssue = radio.issue
                candidates = radio.candidates
                if now >= scanDeadline {
                    radio.stop()
                    self.scanDeadline = nil
                    status = L10n.text("查找结束")
                    timer?.cancel()
                }
            }
            return
        }
        let signal = radio.read()
        bluetoothIssue = radio.issue
        history.append(signal)
        if history.count > 60 { history.removeFirst() }

        switch activity {
        case .scanning, .preparing: return
        case .calibrating(let device):
            calibrate(device, signal: signal, at: now)
        case .trial:
            guard bluetoothIssue == nil else { detector = ProximityDetector(); return }
            monitor(signal, at: now)
        case .idle, .testing:
            guard activity == .testing || (settings.enabled && settings.pausedUntil == nil) else { return }
            guard system.lockAccess == .granted else { lockFailed(); return }
            if bluetoothIssue != nil { detector = ProximityDetector() }
            checkSession(system.screen, signal: signal, at: now)
        }
    }

    private func calibrate(_ device: ProximityDevice, signal: Int?, at now: TimeInterval) {
        guard let step = calibration?.sample(signal, at: now) else { return }
        switch step {
        case .desk(let seconds):
            status = L10n.text("请坐在桌前，还需 %@ 秒", String(seconds))
        case .walk(let seconds):
            status = L10n.text("带上设备走到离席位置，%@ 秒后采样", String(seconds))
        case .away(let seconds):
            status = L10n.text("请留在离席位置，还需 %@ 秒", String(seconds))
        case .insufficient, .overlap:
            activity = .preparing(device)
            calibration = nil
            result = step == .insufficient ? L10n.text("有效信号不足，请换用信号稳定的设备或重试。")
                : L10n.text("两处信号过于接近，请走远一些再试。")
        case .finished(let departure):
            guard save({ $0.binding = ProximityBinding(device: device, departure: departure) }) else {
                activity = .preparing(device)
                return
            }
            result = L10n.text("已保存校准范围。")
            resume()
        }
    }

    private func monitor(_ signal: Int?, at now: TimeInterval) {
        let decision = detector.sample(signal, at: now, settings: settings)
        if trialAway {
            if decision == .near {
                trialAway = false
                status = L10n.text("已返回")
                result = L10n.text("试运行已检测到离席和返回。")
            }
            return
        }
        switch decision {
        case .waiting: status = L10n.text("等待设备靠近")
        case .near: status = L10n.text("设备在附近")
        case .leaving(let seconds):
            status = L10n.text("%@ 秒后锁屏", String(seconds))
        case .missing(let seconds):
            status = seconds.map { L10n.text("设备失联，%@ 秒后锁屏", String($0)) } ?? L10n.text("设备失联")
        case .departed:
            if activity == .trial {
                detector = ProximityDetector()
                trialAway = true
                status = L10n.text("本次会锁屏，等待返回")
            } else {
                sendLock(at: now)
            }
        }
    }

    private func checkSession(_ screen: MacScreen, signal: Int?, at now: TimeInterval) {
        if screen == .unavailable {
            if case .sent = session { lockFailed(); return }
            resetSession()
            status = L10n.text("等待当前会话恢复")
            if activity == .testing { lockFailed() }
            return
        }
        if case .sent(let deadline) = session {
            guard now <= deadline else { lockFailed(); return }
            guard case .locked = screen else { return }
            session = .locked(deadline: now + 1800)
            status = L10n.text("Mac 已锁定")
        }
        if case .locked(let asleep) = screen {
            switch session {
            case .monitoring:
                session = .external
                status = L10n.text("Mac 已锁定")
            case .locked(let deadline):
                guard now < deadline else {
                    session = .external
                    return
                }
                guard activity == .idle, !updatingLogin,
                      settings.unlockOnReturn || settings.wakeWithoutWatch == true,
                      bluetoothIssue == nil, asleep || settings.activeLogin != nil else {
                    detector = ProximityDetector()
                    return
                }
                let decision = detector.sample(signal, at: now, settings: settings)
                guard decision == .near else { return }
                handleReturn(asleep: asleep, at: now, expires: deadline)
            case .waitingForLogin(let earliest, let deadline):
                guard checkReturn(signal, at: now, deadline: deadline) else { return }
                guard !asleep, now >= earliest, let login = settings.activeLogin,
                      radio.connectedDeviceID == login.deviceID, system.loginFieldReady else { return }
                readLogin(login, at: now, expires: deadline)
            case .readingLogin(let deadline):
                if asleep { cancelPendingLogin(); return }
                _ = checkReturn(signal, at: now, deadline: deadline)
            case .waking(let method, let deadline):
                if now >= deadline {
                    session = .external
                    status = L10n.text("Mac 已锁定")
                    if method == .watch {
                        result = L10n.text("未检测到自动解锁，请检查手表是否已佩戴并解锁。")
                    } else {
                        suspendLogin(L10n.text("未检测到 Mac 解锁，已暂停密码解锁。请重新设置登录密码。"))
                    }
                }
            case .sent, .external: break
            }
            return
        }
        if case .monitoring = session {
            if bluetoothIssue == nil { monitor(signal, at: now) }
            return
        }
        switch session {
        case .waitingForLogin, .readingLogin, .waking:
            result = L10n.text("返回后已检测到 Mac 解锁。")
        default: break
        }
        resetSession()
        if activity == .testing {
            guard save({
                $0.tested = true
                if enableAfterTest {
                    $0.enabled = true
                    $0.pausedUntil = nil
                }
            }) else { stop(); return }
            if result == nil { result = L10n.text("已确认 Mac 锁屏和解锁。") }
            resume()
        } else {
            status = L10n.text("等待设备靠近")
        }
    }

    private func handleReturn(asleep: Bool, at now: TimeInterval, expires: TimeInterval) {
        // Consume this return even if the screen changes or the wake request fails.
        session = .external
        watch = watchAvailability()
        let hasPassword = settings.activeLogin != nil
        let watchOnly = settings.binding?.device.watchOnly == true || (watch == .unavailable && !hasPassword)
        let native = settings.unlockOnReturn && (watch == .available || watchOnly)
        guard native || hasPassword || settings.wakeWithoutWatch == true,
              system.screen == .locked(displayAsleep: asleep) else { return }
        if asleep && !wake() {
            result = native ? L10n.text("未能唤醒 Mac，请检查 Apple Watch 设置。") : L10n.text("未能唤醒显示器。")
            return
        }
        if native {
            useWatch(at: now)
        } else if hasPassword {
            // A paired Watch can become usable as the display comes on.
            let grace: TimeInterval = watch == .unpaired ? 1 : 3
            session = .waitingForLogin(earliest: now + grace, deadline: min(expires, now + 8))
            status = L10n.text("正在确认解锁方式…")
        } else {
            status = L10n.text("已请求亮屏，等待解锁")
        }
    }

    private func useWatch(at now: TimeInterval) {
        cancelPendingLogin()
        session = .waking(.watch, deadline: now + 12)
        status = L10n.text("等待 Apple Watch 自动解锁")
    }

    private func checkReturn(_ signal: Int?, at now: TimeInterval, deadline: TimeInterval) -> Bool {
        guard settings.activeLogin != nil, let binding = settings.binding,
              let signal, signal >= binding.arrival, bluetoothIssue == nil else {
            cancelPendingLogin()
            return false
        }
        watch = watchAvailability()
        if watch == .available {
            useWatch(at: now)
            return false
        }
        if now >= deadline {
            cancelPendingLogin()
            result = radio.connectedDeviceID != binding.device.id
                ? L10n.text("自动输入密码需要与随身设备建立蓝牙连接。")
                : L10n.text("未能确认系统登录框，本次请手动解锁。")
            return false
        }
        return true
    }

    private func readLogin(_ login: ProximityLogin, at now: TimeInterval, expires: TimeInterval) {
        let deadline = min(expires, now + 2)
        session = .readingLogin(deadline: deadline)
        loginTask = Task { [weak self, loginStore] in
            guard !Task.isCancelled else { return }
            let password = try? await loginStore.read(login)
            guard !Task.isCancelled, let self, case .readingLogin = session else { return }
            loginTask = nil
            let current = uptime()
            guard checkReturn(history.last ?? nil, at: current, deadline: deadline) else { return }
            session = .external
            status = L10n.text("Mac 已锁定")
            guard settings.activeLogin == login, radio.issue == nil, radio.connectedDeviceID == login.deviceID,
                  system.screen == .locked(displayAsleep: false), system.lockAccess == .granted else { return }
            guard let password else {
                suspendLogin(L10n.text("无法读取登录密码，请重新设置。"))
                return
            }
            guard system.submitLoginPassword(password) else {
                result = L10n.text("未能确认系统登录框，本次请手动解锁。")
                return
            }
            session = .waking(.password, deadline: current + 12)
            status = L10n.text("等待 macOS 确认解锁")
        }
    }

    private func suspendLogin(_ reason: String) {
        if !save({ $0.login?.suspended = true }) {
            settings.login?.suspended = true
        }
        result = reason
    }
}
