import AppKit
import SwiftUI
import Testing
import RecallComposition
import RecallContracts
@testable import RecallDesignSystem
@testable import RecallPlatform

private final class ProximityDefaults: UserDefaults {
    var data: Data?
    var writable = true

    override func set(_ value: Any?, forKey key: String) {
        if writable { data = value as? Data }
    }

    override func data(forKey key: String) -> Data? { data }
}

@MainActor
private final class ProximityHardware: ProximitySystem, ProximityRadio, ProximityLoginStore {
    var device = ProximityDevice(id: UUID(), name: "我的随身设备")
    let defaults = ProximityDefaults()
    var now: TimeInterval = 0
    var screen = MacScreen.unlocked
    var lockAccess = ProximityLockAccess.granted
    var appLocation = ProximityAppLocation.applications
    var watch = ProximityWatch.available
    var connected = true
    var connectedDeviceID: UUID? { connected ? target : nil }
    var loginFieldReady = true
    var submissions = 0
    var reads = 0
    var onRead: (() -> Void)?
    var items = [UUID: String]()
    var storeFails = false
    var removalFails: UUID?
    var wakeSucceeds = true
    var issue: String?
    var signal: Int?
    var locks = 0
    var wakes = 0
    var starts = 0
    var openedPane: ProximityPane?
    var target: UUID?
    var interruption: (() -> Void)?
    var candidates: [ProximityCandidate] { [.init(device: device, signal: -60)] }

    func makeService() -> ProximityService {
        ProximityService(system: self, defaults: defaults, radio: self,
                         uptime: { self.now }, watchAvailability: { self.watch }, wake: {
            self.wakes += 1
            return self.wakeSucceeds
        }, loginStore: self)
    }

    func store(_ password: String, for login: ProximityLogin) async throws {
        if storeFails { throw WorkspaceError.conflict }
        items[login.id] = password
    }

    func remove(_ login: ProximityLogin) async throws {
        if removalFails == login.id { throw WorkspaceError.conflict }
        items[login.id] = nil
    }

    func read(_ login: ProximityLogin) async throws -> String {
        reads += 1
        onRead?()
        guard let value = items[login.id] else { throw WorkspaceError.conflict }
        return value
    }

    func submitLoginPassword(_ password: String) -> Bool {
        guard loginFieldReady, screen == .locked(displayAsleep: false), items.values.contains(password) else {
            return false
        }
        submissions += 1
        return true
    }

    func start(target: UUID?) {
        starts += 1
        self.target = target
    }

    func stop() {
        target = nil
        signal = nil
    }

    func read() -> Int? { signal }
    func open(_ pane: ProximityPane) { openedPane = pane }
    func observeInterruptions(_ reset: @escaping @MainActor () -> Void) { interruption = reset }
    func stopObserving() { interruption = nil }

    func requestLock() -> Bool {
        locks += 1
        return true
    }
}

@MainActor
private final class ProximityRig {
    let hardware = ProximityHardware()
    lazy var service = hardware.makeService()

    func advance(_ seconds: Int, _ reading: Int?) {
        hardware.signal = reading
        for _ in 0..<seconds {
            hardware.now += 1
            service.tick()
        }
    }

    func bind() {
        service.scan()
        advance(1, -60)
        service.select(hardware.device)
    }

    func calibrate() {
        service.prepareCalibration()
        advance(1, -60)
        service.calibrate()
        advance(19, -60)
        advance(10, nil)
        advance(21, -84)
    }

    func enable() {
        bind()
        service.testLock()
        hardware.screen = .locked(displayAsleep: false)
        advance(1, -60)
        hardware.screen = .unlocked
        advance(1, -60)
        service.setEnabled(true)
        hardware.locks = 0
    }

    func leave() {
        advance(3, -60)
        advance(13, -84)
        hardware.screen = .locked(displayAsleep: true)
        advance(1, -84)
    }

    func configureLogin(watch: ProximityWatch = .unpaired) async throws {
        hardware.watch = watch
        enable()
        let saved = await service.updateLogin(password: "测试值 🗝️ ")
        try #require(saved)
    }

    func returnWithPhone() {
        advance(3, -60)
        hardware.screen = .locked(displayAsleep: false)
        advance(hardware.watch == .unavailable ? 3 : 1, -60)
    }
}

@Suite @MainActor
struct ProximityTests {
    @Test(arguments: [ProximityWatch.unpaired, .unavailable])
    func phoneUnlockUsesBoundCredentialOnceAndRequiresSessionConfirmation(_ initial: ProximityWatch) async throws {
        let rig = ProximityRig()
        try await rig.configureLogin(watch: initial)
        rig.leave()
        rig.returnWithPhone()
        await rig.service.loginTask?.value
        #expect(rig.hardware.wakes == 1 && rig.hardware.reads == 1 && rig.hardware.submissions == 1)
        #expect(rig.service.result == nil)
        #expect(rig.service.status == L10n.text("等待 macOS 确认解锁"))
        rig.hardware.screen = .unlocked
        rig.advance(1, -60)
        #expect(rig.service.result == L10n.text("返回后已检测到 Mac 解锁。"))

        rig.hardware.watch = .available
        rig.leave()
        rig.returnWithPhone()
        #expect(rig.service.status == L10n.text("等待 Apple Watch 自动解锁"))
        rig.hardware.watch = .unavailable
        rig.advance(15, -60)
        #expect(rig.hardware.wakes == 2 && rig.hardware.reads == 1 && rig.hardware.submissions == 1)
        #expect(rig.service.settings.activeLogin != nil)
    }

    @Test func nativeUnlockTakesOverDuringWakeAndDuringKeychainRead() async throws {
        let rig = ProximityRig()
        try await rig.configureLogin(watch: .unavailable)
        rig.leave()
        rig.advance(3, -60)
        rig.hardware.screen = .locked(displayAsleep: false)
        rig.advance(2, -60)
        rig.hardware.watch = .available
        rig.advance(1, -60)
        #expect(rig.service.status == L10n.text("等待 Apple Watch 自动解锁"))
        #expect(rig.hardware.reads == 0)
        rig.hardware.screen = .unlocked
        rig.advance(1, -60)
        rig.hardware.watch = .unavailable
        rig.hardware.onRead = { [weak hardware = rig.hardware] in hardware?.watch = .available }
        rig.leave()
        rig.returnWithPhone()
        await rig.service.loginTask?.value
        #expect(rig.hardware.reads == 1 && rig.hardware.submissions == 0)
        #expect(rig.service.status == L10n.text("等待 Apple Watch 自动解锁"))
    }

    @Test func selectingAppleWatchDisablesPreviousPhoneLogin() async throws {
        let rig = ProximityRig()
        try await rig.configureLogin()
        rig.hardware.watch = .unavailable
        rig.hardware.device = ProximityDevice(id: UUID(), name: "小林的 Apple Watch")
        rig.enable()
        #expect(rig.service.settings.unlockOnReturn && rig.service.settings.activeLogin == nil)
        let saved = await rig.service.updateLogin(password: "示例")
        #expect(!saved)
        rig.leave()
        rig.returnWithPhone()
        #expect(rig.service.status == L10n.text("等待 Apple Watch 自动解锁"))
        rig.advance(15, -60)
        #expect(rig.hardware.reads == 0 && rig.hardware.submissions == 0)
    }

    @Test func changedSessionOrDroppedSignalCancelsPendingPassword() async throws {
        let rig = ProximityRig()
        try await rig.configureLogin()
        rig.leave()
        rig.advance(3, -60)
        rig.hardware.screen = .locked(displayAsleep: false)
        rig.advance(1, -83)
        rig.advance(10, -60)
        #expect(rig.hardware.reads == 0)
        rig.hardware.screen = .unlocked
        rig.advance(1, nil)
        rig.leave()
        rig.hardware.onRead = { [weak hardware = rig.hardware] in hardware?.screen = .unlocked }
        rig.returnWithPhone()
        await rig.service.loginTask?.value
        #expect(rig.hardware.reads == 1 && rig.hardware.submissions == 0)
    }

    @Test func manualLockTestInterruptionAndExpiryExcludePassword() async throws {
        let rig = ProximityRig()
        try await rig.configureLogin()
        rig.hardware.screen = .locked(displayAsleep: false)
        rig.advance(12, -60)
        rig.hardware.screen = .unlocked
        rig.advance(1, nil)
        rig.service.testLock()
        rig.hardware.screen = .locked(displayAsleep: true)
        rig.advance(6, -60)
        rig.hardware.screen = .unlocked
        rig.advance(1, nil)
        rig.leave()
        rig.hardware.now += 1801
        rig.advance(10, -60)
        #expect(rig.hardware.wakes == 0 && rig.hardware.reads == 0)
        rig.hardware.screen = .unlocked
        rig.advance(1, nil)
        rig.leave()
        rig.hardware.onRead = { [weak hardware = rig.hardware] in hardware?.interruption?() }
        rig.returnWithPhone()
        await rig.service.loginTask?.value
        #expect(rig.hardware.reads == 1 && rig.hardware.submissions == 0)
        rig.advance(5, -60)
        #expect(rig.hardware.wakes == 1)
    }

    @Test func noPasswordForBroadcastOnlyMissingFocusOrOptOut() async throws {
        let rig = ProximityRig()
        try await rig.configureLogin()
        rig.hardware.connected = false
        rig.leave()
        rig.returnWithPhone()
        rig.advance(10, -60)
        #expect(rig.service.result == L10n.text("自动输入密码需要与随身设备建立蓝牙连接。"))
        rig.hardware.screen = .unlocked
        rig.advance(1, nil)
        rig.hardware.connected = true
        rig.hardware.loginFieldReady = false
        rig.leave()
        rig.returnWithPhone()
        rig.advance(10, -60)
        #expect(rig.service.result == L10n.text("未能确认系统登录框，本次请手动解锁。"))
        rig.hardware.screen = .unlocked
        rig.advance(1, nil)
        rig.hardware.loginFieldReady = true
        rig.leave()
        rig.advance(3, -60)
        rig.service.setUnlockOnReturn(false)
        rig.hardware.screen = .locked(displayAsleep: false)
        rig.advance(8, -60)
        #expect(rig.hardware.reads == 0 && rig.hardware.submissions == 0)
    }

    @Test(arguments: [true, false])
    func loginFailureSuspendsPasswordUntilUpdated(_ missing: Bool) async throws {
        let rig = ProximityRig()
        try await rig.configureLogin()
        if missing { rig.hardware.items.removeAll() }
        rig.leave()
        rig.hardware.screen = .locked(displayAsleep: false)
        rig.returnWithPhone()
        await rig.service.loginTask?.value
        rig.advance(20, -60)
        #expect(rig.hardware.wakes == 0 && rig.hardware.reads == 1)
        #expect(rig.hardware.submissions == (missing ? 0 : 1))
        #expect(rig.service.settings.login?.suspended == true)
        rig.hardware.screen = .unlocked
        rig.advance(1, nil)
        rig.service.restore()
        #expect(rig.service.settings.activeLogin == nil)
        rig.leave()
        rig.returnWithPhone()
        #expect(rig.hardware.reads == 1)
        rig.hardware.screen = .unlocked
        rig.advance(1, nil)
        let updated = await rig.service.updateLogin(password: "替换值")
        #expect(updated && rig.service.settings.activeLogin != nil)
    }

    @Test func loginReferencePersistsWithoutSecretAndChangesAreReversible() async throws {
        let rig = ProximityRig()
        try await rig.configureLogin()
        let previous = rig.service.settings
        let stored = try #require(rig.hardware.defaults.data)
        #expect(!String(decoding: stored, as: UTF8.self).contains("测试值"))
        rig.service.restore()
        #expect(rig.service.settings == previous && rig.hardware.reads == 0)
        rig.hardware.storeFails = true
        let storeFailed = await rig.service.updateLogin(password: "修订")
        #expect(!storeFailed && rig.service.settings == previous)
        rig.hardware.storeFails = false
        rig.hardware.defaults.writable = false
        let writeFailed = await rig.service.updateLogin(password: "修订")
        #expect(!writeFailed && rig.service.settings == previous && rig.hardware.items.count == 1)
        rig.hardware.defaults.writable = true
        rig.hardware.removalFails = previous.login?.id
        let removalFailed = await rig.service.updateLogin(password: "修订")
        #expect(!removalFailed && rig.service.settings == previous && rig.hardware.items.count == 1)
        rig.hardware.removalFails = nil
        rig.hardware.device = ProximityDevice(id: UUID(), name: rig.hardware.device.name)
        rig.bind()
        #expect(rig.service.settings.login?.suspended == true)
        #expect(rig.service.settings.activeLogin == nil && !rig.service.settings.tested)
        let removed = await rig.service.updateLogin(password: nil)
        #expect(removed && rig.hardware.items.isEmpty && rig.service.settings.login == nil)
    }

    @Test func oldWatchOnlyPreferencesNeverAuthorizePhonePasswords() throws {
        let rig = ProximityRig()
        rig.enable()
        let data = try #require(rig.hardware.defaults.data)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["login"] == nil && json["wakeWithoutWatch"] == nil)
        rig.hardware.watch = .unpaired
        rig.service.restore()
        rig.leave()
        rig.returnWithPhone()
        #expect(rig.hardware.reads == 0 && rig.hardware.wakes == 0)
    }

    @Test func phoneUnlockSwitchStartsSetupAndRespectsOptOut() async throws {
        let rig = ProximityRig()
        rig.hardware.watch = .unpaired
        let page = ProximitySettingsPage(service: rig.service)
        page.changeUnlock(true)
        #expect(rig.service.activity == .scanning)
        rig.service.endSetup()
        try await rig.configureLogin()
        page.changeUnlock(false)
        #expect(rig.service.settings.activeLogin == nil && rig.hardware.items.count == 1)
        page.changeUnlock(true)
        #expect(rig.service.settings.activeLogin != nil && rig.hardware.reads == 0)
    }

    @Test func lockSwitchGuidesSetupAndEnablesOnlyAfterConfirmedTest() {
        let rig = ProximityRig()
        rig.hardware.watch = .unpaired
        rig.hardware.lockAccess = .accessibilityRequired
        let page = ProximitySettingsPage(service: rig.service)
        #expect(page.activationStep == .chooseDevice)
        page.changeEnabled(true)
        #expect(rig.service.activity == .scanning)
        rig.service.endSetup()
        rig.bind()
        #expect(page.activationStep == .grantAccess)
        page.changeEnabled(true)
        page.changeEnabled(true)
        #expect(rig.hardware.openedPane == nil)
        rig.service.open(.accessibility)
        #expect(rig.hardware.openedPane == .accessibility)
        #expect(rig.hardware.locks == 0 && !rig.service.settings.enabled)
        rig.hardware.lockAccess = .granted
        page.changeEnabled(true)
        #expect(page.activationStep == .testLock)
        #expect(rig.hardware.locks == 0)
        rig.service.testLock(enableOnSuccess: true)
        rig.hardware.screen = .locked(displayAsleep: true)
        rig.advance(1, -60)
        #expect(!rig.service.settings.enabled)
        rig.hardware.screen = .unlocked
        rig.advance(1, -60)
        #expect(page.activationStep == .ready && rig.service.settings.enabled)
        page.changeEnabled(false)
        #expect(!rig.service.settings.enabled && rig.hardware.target == nil)
        page.changeEnabled(true)
        #expect(rig.service.settings.enabled && rig.hardware.locks == 1)
    }

    @Test(arguments: [ProximityLockAccess.accessibilityRequired, .systemControlRequired,
                      .limitedToApps, .shortcutUnavailable])
    func deniedShortcutCanBeRecheckedWithoutOpeningSettings(_ denied: ProximityLockAccess) {
        let rig = ProximityRig()
        rig.enable()
        rig.hardware.appLocation = .multiple
        rig.hardware.lockAccess = denied
        let restored = rig.hardware.makeService()
        restored.restore()
        let page = ProximitySettingsPage(service: restored)
        #expect(page.activationStep == .grantAccess)
        #expect(restored.lockAccess == denied && restored.appLocation == .multiple)
        #expect(!restored.settings.enabled && !restored.settings.tested)
        #expect(restored.settings.binding == rig.service.settings.binding)
        page.changeEnabled(true)
        page.changeEnabled(true)
        restored.testLock(enableOnSuccess: true)
        #expect(rig.hardware.openedPane == nil && rig.hardware.locks == 0)
        rig.hardware.appLocation = .applications
        restored.refresh()
        #expect(restored.appLocation == .applications)
        rig.hardware.lockAccess = .granted
        restored.refresh()
        #expect(page.activationStep == .testLock && rig.hardware.locks == 0)
        restored.testLock(enableOnSuccess: true)
        #expect(rig.hardware.locks == 1)
        rig.hardware.lockAccess = denied
        restored.tick()
        #expect(!restored.settings.enabled && !restored.settings.tested)
    }

    @Test func optionalCalibrationPreservesOldBindingsAndCanBeReset() throws {
        let rig = ProximityRig()
        rig.enable()
        rig.calibrate()
        let calibrated = try #require(rig.service.settings.binding)
        #expect(calibrated.isCalibrated && calibrated.departure == -72 && calibrated.arrival == -66)
        #expect(rig.service.settings.enabled && rig.service.settings.tested)
        let oldData = try #require(rig.hardware.defaults.data)
        let json = try #require(JSONSerialization.jsonObject(with: oldData) as? [String: Any])
        let binding = try #require(json["binding"] as? [String: Any])
        #expect(Set(binding.keys) == ["device", "departure"])
        rig.service.restore()
        rig.bind()
        #expect(rig.service.settings.binding == calibrated)
        rig.hardware.defaults.writable = false
        rig.service.restoreDefaultRange()
        #expect(rig.service.settings.binding == calibrated)
        rig.hardware.defaults.writable = true
        rig.service.restoreDefaultRange()
        rig.service.restore()
        #expect(rig.service.settings.binding == ProximityBinding(device: rig.hardware.device))
        #expect(rig.service.settings.enabled && rig.service.settings.tested)
    }

    @Test func changingDeviceRequiresFreshSelectionAndSuccessfulWrite() {
        let rig = ProximityRig()
        rig.enable()
        let previous = rig.service.settings
        let page = ProximitySettingsPage(service: rig.service)
        rig.service.scan()
        rig.hardware.device = ProximityDevice(id: UUID(), name: "另一台 iPhone")
        page.select(rig.hardware.device)
        #expect(rig.service.settings == previous && rig.service.activity == .scanning)
        rig.advance(1, nil)
        rig.hardware.defaults.writable = false
        page.select(rig.hardware.device)
        #expect(rig.service.settings == previous && rig.service.activity == .scanning)
        rig.hardware.defaults.writable = true
        page.select(rig.hardware.device)
        #expect(rig.service.settings.binding == ProximityBinding(device: rig.hardware.device))
        #expect(!rig.service.settings.enabled && !rig.service.settings.tested)
        #expect(page.activationStep == .testLock && rig.hardware.locks == 0)
    }

    @Test func weakSignalMustStayBelowDefaultDepartureForTheEntireDelay() {
        let rig = ProximityRig()
        rig.enable()
        rig.advance(4, -65)
        rig.advance(15, -85)
        #expect(rig.hardware.locks == 0)
        rig.advance(3, -60)
        rig.advance(9, -83)
        rig.advance(5, -72)
        rig.advance(9, -81)
        #expect(rig.hardware.locks == 0)
        rig.advance(4, -81)
        #expect(rig.hardware.locks == 1)
    }

    @Test func phoneReturnWakesOnceWithoutReportingWatchAuthentication() {
        let rig = ProximityRig()
        rig.hardware.watch = .unpaired
        rig.service.setWakeWithoutWatch(true)
        rig.enable()
        #expect(!rig.service.settings.unlockOnReturn)
        rig.leave()
        rig.advance(2, -60)
        #expect(rig.hardware.wakes == 0)
        rig.advance(20, -60)
        #expect(rig.hardware.wakes == 1)
        #expect(rig.service.status == L10n.text("已请求亮屏，等待解锁"))
        rig.hardware.screen = .unlocked
        rig.advance(1, -60)
        #expect(rig.service.result == nil)
        rig.hardware.screen = .locked(displayAsleep: true)
        rig.advance(6, -60)
        #expect(rig.hardware.wakes == 1)
        let restored = rig.hardware.makeService()
        restored.restore()
        #expect(restored.settings.wakeWithoutWatch == true)
    }

    @Test func failedActivationTestDoesNotArmOnSubsequentStandaloneTest() {
        let rig = ProximityRig()
        rig.bind()
        rig.service.testLock(enableOnSuccess: true)
        rig.advance(4, nil)
        #expect(!rig.service.settings.enabled)
        rig.service.testLock()
        rig.hardware.screen = .locked(displayAsleep: false)
        rig.advance(1, -60)
        rig.hardware.screen = .unlocked
        rig.advance(1, -60)
        #expect(rig.service.settings.tested && !rig.service.settings.enabled)
    }

    @Test func twoPointCalibrationHandlesOutliersAndInsufficientSeparation() {
        func calibrate(near: Int?, far: Int) -> ProximityCalibration.Step {
            var calibration = ProximityCalibration(start: 0)
            for second in 0..<50 {
                let value = second < 20 ? near : far
                _ = calibration.sample(second == 3 ? -100 : value, at: TimeInterval(second))
            }
            return calibration.sample(nil, at: 50)
        }
        #expect(calibrate(near: -60, far: -84) == .finished(-72))
        #expect(calibrate(near: -60, far: -71) == .overlap)
        #expect(calibrate(near: nil, far: -84) == .insufficient)
    }

    @Test func selectingDeviceSkipsCalibrationButStillRequiresConfirmedLock() throws {
        let rig = ProximityRig()
        let service = rig.service
        service.restore()
        #expect(rig.hardware.starts == 0)
        service.setEnabled(true)
        #expect(!service.settings.enabled)
        rig.bind()
        let binding = try #require(service.settings.binding)
        #expect(service.activity == .idle && !binding.isCalibrated)
        #expect(binding.device == rig.hardware.device && binding.departure == -80 && binding.arrival == -60)
        #expect(ProximitySettingsPage(service: service).activationStep == .testLock)
        let restored = rig.hardware.makeService()
        restored.restore()
        #expect(restored.settings.binding == binding)
        service.setEnabled(true)
        #expect(!service.settings.enabled)
        service.testLock()
        rig.advance(4, -60)
        #expect(!service.settings.tested && !service.settings.enabled)
        #expect(rig.hardware.locks == 1 && rig.hardware.wakes == 0)
        rig.hardware.screen = .locked(displayAsleep: true)
        rig.advance(10, -60)
        #expect(rig.hardware.wakes == 0)
    }

    @Test func onlyFreshNearReadingsAfterConfirmedAutomaticLockCanWakeOnce() {
        let rig = ProximityRig()
        rig.enable()
        #expect(rig.service.settings.unlockOnReturn && rig.service.settings.enabled)
        rig.advance(20, -90)
        #expect(rig.hardware.locks == 0)
        rig.leave()
        #expect(rig.hardware.locks == 1)
        rig.advance(2, -60)
        rig.advance(1, nil)
        rig.advance(2, -60)
        #expect(rig.hardware.wakes == 0)
        rig.advance(4, -60)
        #expect(rig.hardware.wakes == 1)
        #expect(rig.service.status == L10n.text("等待 Apple Watch 自动解锁"))
        rig.hardware.screen = .unlocked
        rig.advance(1, -60)
        #expect(rig.service.result == L10n.text("返回后已检测到 Mac 解锁。"))
        rig.advance(40, nil)
        #expect(rig.hardware.locks == 1)
        rig.leave()
        #expect(rig.hardware.locks == 2)
    }

    @Test func manualLockAndInterruptedSessionsNeverWake() {
        let rig = ProximityRig()
        rig.enable()
        rig.advance(5, -60)
        rig.hardware.screen = .locked(displayAsleep: true)
        rig.advance(5, -60)
        #expect(rig.hardware.wakes == 0)
        rig.hardware.screen = .unlocked
        rig.advance(1, nil)
        rig.leave()
        rig.hardware.interruption?()
        rig.advance(6, -60)
        #expect(rig.hardware.wakes == 0)
        rig.hardware.screen = .unlocked
        rig.advance(1, nil)
        rig.leave()
        rig.hardware.now += 1801
        rig.advance(5, -60)
        #expect(rig.hardware.locks == 2 && rig.hardware.wakes == 0)
    }

    @Test func missingWatchOrOptOutAndActiveDisplayPreventWake() {
        let rig = ProximityRig()
        rig.enable()
        rig.leave()
        rig.hardware.screen = .locked(displayAsleep: false)
        rig.advance(5, -60)
        #expect(rig.hardware.wakes == 0)
        rig.hardware.watch = .unpaired
        rig.hardware.screen = .locked(displayAsleep: true)
        rig.advance(5, -60)
        #expect(rig.hardware.wakes == 0)
        rig.hardware.screen = .unlocked
        rig.advance(1, nil)
        rig.hardware.watch = .available
        rig.service.setUnlockOnReturn(false)
        rig.leave()
        rig.advance(5, -60)
        #expect(rig.hardware.wakes == 0)
    }

    @Test(arguments: [true, false])
    func failedOrUnconfirmedWakeHasNoRetries(_ accepted: Bool) {
        let rig = ProximityRig()
        rig.hardware.wakeSucceeds = accepted
        rig.enable()
        rig.leave()
        rig.advance(30, -60)
        rig.advance(15, -84)
        rig.advance(6, -60)
        #expect(rig.hardware.wakes == 1)
        let issue = accepted ? L10n.text("未检测到自动解锁，请检查手表是否已佩戴并解锁。")
            : L10n.text("未能唤醒 Mac，请检查 Apple Watch 设置。")
        #expect(rig.service.result == issue)
        rig.hardware.screen = .unlocked
        rig.advance(2, -60)
        #expect(rig.service.result == issue)
    }

    @Test func signalLossAndLocalFailureAreDifferent() {
        let rig = ProximityRig()
        rig.enable()
        rig.advance(5, -60)
        rig.advance(1, -100)
        rig.advance(6, -60)
        rig.advance(9, -84)
        rig.advance(6, -60)
        #expect(rig.hardware.locks == 0)
        rig.hardware.issue = "offline"
        rig.advance(60, nil)
        rig.hardware.issue = nil
        rig.advance(60, nil)
        #expect(rig.hardware.locks == 0)
        rig.service.setTiming(delay: 10, timeout: 0)
        rig.advance(5, -60)
        rig.advance(61, nil)
        #expect(rig.hardware.locks == 0)
        #expect(rig.service.history.count == 60)
        rig.service.setTiming(delay: 10, timeout: 30)
        rig.advance(3, -60)
        rig.advance(29, nil)
        #expect(rig.hardware.locks == 0)
        rig.advance(1, nil)
        #expect(rig.hardware.locks == 1)
    }

    @Test func trialCancelFailureAndPauseRestoreThePreviousBinding() {
        let rig = ProximityRig()
        rig.enable()
        let service = rig.service
        let existing = service.settings
        service.trial()
        rig.advance(5, -60)
        rig.advance(16, -84)
        rig.advance(3, -60)
        #expect(rig.hardware.locks == 0 && rig.hardware.wakes == 0)
        #expect(service.result == L10n.text("试运行已检测到离席和返回。"))
        service.endSetup()
        service.prepareCalibration()
        rig.advance(2, -60)
        service.calibrate()
        rig.advance(51, -60)
        #expect(service.settings == existing)
        service.endSetup()
        #expect(rig.hardware.target == rig.hardware.device.id)
        rig.hardware.defaults.writable = false
        service.setTiming(delay: 5, timeout: 45)
        #expect(service.settings == existing)
        rig.hardware.defaults.writable = true
        service.togglePause()
        #expect(service.history.isEmpty && rig.hardware.target == nil)
        let restored = rig.hardware.makeService()
        restored.restore()
        #expect(restored.settings.pausedUntil != nil && rig.hardware.target == nil)
        restored.togglePause()
        #expect(restored.settings == existing && rig.hardware.target == rig.hardware.device.id)
        restored.setEnabled(false)
        #expect(rig.hardware.target == nil && restored.history.isEmpty)
    }

    @Test func restoredMonitoringRequiresFreshPresenceAndPermission() {
        let rig = ProximityRig()
        rig.enable()
        rig.service.setTiming(delay: 5, timeout: 45)
        let restored = rig.hardware.makeService()
        restored.restore()
        #expect(restored.settings == rig.service.settings && rig.hardware.target == rig.hardware.device.id)
        rig.hardware.signal = -90
        for _ in 0..<12 {
            rig.hardware.now += 1
            restored.tick()
        }
        #expect(rig.hardware.locks == 0)
        rig.hardware.lockAccess = .accessibilityRequired
        restored.tick()
        #expect(!restored.settings.enabled && !restored.settings.tested)
        #expect(rig.hardware.target == nil)
    }

    @Test func permissionLossStopsMonitoringEvenWhenDefaultsAreReadOnly() {
        let rig = ProximityRig()
        rig.enable()
        rig.hardware.defaults.writable = false
        rig.hardware.lockAccess = .limitedToApps
        rig.advance(1, -60)
        #expect(!rig.service.settings.enabled && !rig.service.settings.tested)
        #expect(rig.hardware.target == nil && rig.service.settings.binding != nil)
        #expect(rig.service.result == L10n.text("离席设置保存失败，请重试。"))
    }

    @Test(arguments: [true, false])
    func settingsSearchAndWindowWidths(_ authorized: Bool) throws {
        _ = NSApplication.shared
        let workspace = try Composition.assemble([], file: nil)
        let pages = SettingsPage.pages(in: workspace, hasAssistant: false)
        for query in ["蓝牙 锁屏", "手表 自动解锁", "watch", "BLE lock"] {
            #expect(pages.filter { $0.matches(query) }.map(\.id) == [.proximity])
        }
        #expect(pages.first { $0.matches("BLE") }?.id == .proximity)
        let rig = ProximityRig()
        rig.enable()
        if !authorized {
            rig.calibrate()
            rig.hardware.appLocation = .multiple
            rig.hardware.lockAccess = .limitedToApps
        }
        rig.advance(5, -60)
        for size in [CGSize(width: 760, height: 540), CGSize(width: 1015, height: 800), CGSize(width: 1280, height: 800)] {
            let metrics = Metrics(size: size)
            let panel = WorkspaceSheet(item: .preferences(.proximity), model: Workbench(workspace),
                                       grouped: .constant(false), shortcutAvailable: true,
                                       clipAvailable: false, metrics: metrics, desk: nil)
                .environment(\.proximity, rig.service).recallAppearance()
            let view = NSHostingView(rootView: panel)
            #expect(view.fittingSize == metrics.settingsSize)
            view.frame.size = metrics.settingsSize
            view.layoutSubtreeIfNeeded()
            func check(_ child: NSView) {
                if let scroll = child as? NSScrollView, let doc = scroll.documentView {
                    #expect(doc.bounds.width <= scroll.contentSize.width + 1)
                }
                child.subviews.forEach(check)
            }
            check(view)
        }
    }
}
