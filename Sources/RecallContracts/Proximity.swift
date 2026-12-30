import Foundation

package struct ProximityDevice: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let name: String

    // A name can restrict the available methods, never authorize a login.
    package var watchOnly: Bool {
        name.filter { !$0.isWhitespace }.localizedCaseInsensitiveContains("AppleWatch")
    }

    package init(id: UUID, name: String) {
        self.id = id
        self.name = name
    }
}

package struct ProximityCandidate: Identifiable, Sendable {
    package let device: ProximityDevice
    package let signal: Int?
    package var id: UUID { device.id }

    package init(device: ProximityDevice, signal: Int?) {
        self.device = device
        self.signal = signal
    }
}

package struct ProximityBinding: Codable, Equatable, Sendable {
    package let device: ProximityDevice
    package let departure: Int
    // Older bindings only stored the calibrated departure threshold.
    private let defaultArrival: Int?
    package var arrival: Int { defaultArrival ?? departure + 6 }
    package var isCalibrated: Bool { defaultArrival == nil }

    package init(device: ProximityDevice) {
        self.device = device
        departure = -80
        defaultArrival = -60
    }

    package init(device: ProximityDevice, departure: Int) {
        self.device = device
        self.departure = departure
        defaultArrival = nil
    }
}

package enum ProximityWatch: Sendable {
    case unpaired, unavailable, available
}

/// Only the reference is persisted in preferences. Access is scoped to this device.
package struct ProximityLogin: Codable, Equatable, Sendable {
    package let deviceID: UUID
    package let id: UUID
    package var suspended = false

    package init(deviceID: UUID) {
        self.deviceID = deviceID
        id = UUID()
    }
}

package struct ProximitySettings: Codable, Equatable, Sendable {
    package static let delays = [5, 10, 15, 30]
    package static let timeouts = [30, 45, 60, 0]

    package var binding: ProximityBinding?
    package var delay = 10
    package var timeout = 30
    package var unlockOnReturn = false
    // Older configurations only opted in to waking for Watch authentication.
    package var wakeWithoutWatch: Bool?
    package var login: ProximityLogin?
    package var tested = false
    package var enabled = false
    package var pausedUntil: Date?

    package var configuredLogin: ProximityLogin? {
        guard let device = binding?.device, !device.watchOnly, let login,
              !login.suspended, login.deviceID == device.id else { return nil }
        return login
    }

    package var activeLogin: ProximityLogin? { unlockOnReturn ? configuredLogin : nil }

    package init() {}
}

package enum ProximityActivity: Equatable, Sendable {
    case idle, scanning, preparing(ProximityDevice), calibrating(ProximityDevice), trial, testing

    package var isSetup: Bool {
        switch self {
        case .scanning, .preparing, .calibrating, .trial: true
        case .idle, .testing: false
        }
    }
}

package enum ProximityPane: Sendable {
    case bluetooth, accessibility, watch, revealApp
}

package enum ProximityLockAccess: Sendable {
    case granted, accessibilityRequired, systemControlRequired, limitedToApps, shortcutUnavailable
}

package enum ProximityAppLocation: Sendable {
    case applications, other, multiple
}

package enum MacScreen: Equatable, Sendable {
    case unavailable, unlocked, locked(displayAsleep: Bool)
}

@MainActor
package protocol ProximitySystem: AnyObject {
    var screen: MacScreen { get }
    var lockAccess: ProximityLockAccess { get }
    var appLocation: ProximityAppLocation { get }
    var loginFieldReady: Bool { get }
    func submitLoginPassword(_ password: String) -> Bool
    func observeInterruptions(_ reset: @escaping @MainActor () -> Void)
    func stopObserving()
    func requestLock() -> Bool
    func open(_ pane: ProximityPane)
}

@MainActor
package protocol ProximityServing: AnyObject, Sendable {
    var settings: ProximitySettings { get }
    var activity: ProximityActivity { get }
    var candidates: [ProximityCandidate] { get }
    var history: [Int?] { get }
    var status: String { get }
    var result: String? { get }
    var lockAccess: ProximityLockAccess { get }
    var appLocation: ProximityAppLocation { get }
    var watch: ProximityWatch { get }
    var updatingLogin: Bool { get }
    var bluetoothIssue: String? { get }

    func restore()
    func refresh()
    func open(_ pane: ProximityPane)
    func scan()
    func select(_ device: ProximityDevice)
    func prepareCalibration()
    func restoreDefaultRange()
    func calibrate()
    func trial()
    func endSetup()
    func testLock(enableOnSuccess: Bool)
    func setEnabled(_ enabled: Bool)
    func setTiming(delay: Int, timeout: Int)
    func setUnlockOnReturn(_ enabled: Bool)
    func updateLogin(password: String?) async -> Bool
    func setWakeWithoutWatch(_ enabled: Bool)
    func togglePause()
}
