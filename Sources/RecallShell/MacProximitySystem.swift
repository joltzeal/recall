import AppKit
import ApplicationServices
import Carbon
import RecallContracts

@MainActor
final class MacProximitySystem: NSObject, ProximitySystem {
    private let secureVault: () -> Void
    private var interrupted: (@MainActor () -> Void)?
    private var sleeping = false
    private var inactive = false

    init(secureVault: @escaping () -> Void) {
        self.secureVault = secureVault
    }

    var lockAccess: ProximityLockAccess {
        if CGPreflightPostEventAccess() { return .granted }
        // A per-app Accessibility grant may cover only one target. It does
        // not establish that this process can send a system shortcut.
        if #available(macOS 27.3, *) {
            guard AXIsProcessTrusted() else { return .systemControlRequired }
            #if compiler(>=6.4.4)
            let options = [kAXTrustedCheckOptionTargetBundleIdentifier as String:
                           kAXTrustedCheckTargetAllApplications] as CFDictionary
            if !AXIsProcessTrustedWithOptions(options) { return .limitedToApps }
            #else
            return .systemControlRequired
            #endif
        } else if !AXIsProcessTrusted() {
            return .accessibilityRequired
        }
        return .shortcutUnavailable
    }

    var appLocation: ProximityAppLocation {
        if let id = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: {
               !$0.isTerminated && $0.processIdentifier != getpid()
           }) {
            return .multiple
        }
        return Bundle.main.bundleURL.deletingLastPathComponent().path == "/Applications" ? .applications : .other
    }

    private var console: [String: Any]? {
        guard !sleeping, !inactive,
              let info = CGSessionCopyCurrentDictionary() as? [String: Any],
              info[kCGSessionOnConsoleKey] as? Bool == true,
              info[kCGSessionLoginDoneKey] as? Bool == true,
              info[kCGSessionUserIDKey] as? uid_t == getuid() else { return nil }
        return info
    }

    var screen: MacScreen {
        guard let info = console else { return .unavailable }
        // macOS omits this compatibility key while unlocked. A missing key
        // cannot confirm a lock or authorize a subsequent display wake.
        if info["CGSSessionScreenIsLocked"] as? Bool == true {
            return .locked(displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0)
        }
        return .unlocked
    }

    private func attribute(_ key: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private var loginField: (pid: pid_t, field: AXUIElement)? {
        guard CGPreflightPostEventAccess(), AXIsProcessTrusted(), screen == .locked(displayAsleep: false),
              IsSecureEventInputEnabled(),
              let focused = attribute(kAXFocusedUIElementAttribute, of: AXUIElementCreateSystemWide()),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let field = focused as! AXUIElement
        var pid: pid_t = 0
        guard AXUIElementGetPid(field, &pid) == .success,
              let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier == "com.apple.loginwindow",
              app.executableURL?.path == "/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow",
              attribute(kAXSubroleAttribute, of: field) as? String == kAXSecureTextFieldSubrole,
              attribute(kAXEnabledAttribute, of: field) as? Bool == true else { return nil }
        return (pid, field)
    }

    private var emptyLoginField: (pid: pid_t, field: AXUIElement)? {
        guard let target = loginField,
              attribute(kAXNumberOfCharactersAttribute, of: target.field) as? Int == 0 else { return nil }
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(target.field, kAXValueAttribute as CFString, &writable) == .success,
              writable.boolValue else { return nil }
        return target
    }

    var loginFieldReady: Bool { emptyLoginField != nil }

    func submitLoginPassword(_ password: String) -> Bool {
        // Address the secure field itself. A focus change must never route password text
        // to the foreground app, the clipboard, or the global keyboard event stream.
        guard !password.isEmpty, let target = emptyLoginField,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_Return), keyDown: false),
              screen == .locked(displayAsleep: false),
              AXUIElementSetAttributeValue(target.field, kAXValueAttribute as CFString, password as CFString) == .success
        else { return false }
        guard let current = loginField, current.pid == target.pid, CFEqual(current.field, target.field) else {
            return false
        }
        for event in [down, up] {
            event.flags = []
            event.postToPid(target.pid)
        }
        return true
    }

    func observeInterruptions(_ reset: @escaping @MainActor () -> Void) {
        interrupted = reset
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(sessionChanged), name: name, object: nil)
        }
    }

    @objc private func sessionChanged(_ notification: Notification) {
        switch notification.name {
        case NSWorkspace.willSleepNotification: sleeping = true
        case NSWorkspace.didWakeNotification: sleeping = false
        case NSWorkspace.sessionDidResignActiveNotification: inactive = true
        case NSWorkspace.sessionDidBecomeActiveNotification: inactive = false
        default: return
        }
        interrupted?()
    }

    func stopObserving() {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        interrupted = nil
        sleeping = false
        inactive = false
    }

    func requestLock() -> Bool {
        guard CGPreflightPostEventAccess(), screen == .unlocked,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: false)
        else { return false }
        secureVault()
        for event in [down, up] {
            event.flags = [.maskControl, .maskCommand]
            event.post(tap: .cghidEventTap)
        }
        return true
    }

    func open(_ pane: ProximityPane) {
        let destination: String
        switch pane {
        case .accessibility:
            if CGPreflightPostEventAccess() || CGRequestPostEventAccess() { return }
            destination = "com.apple.preference.security?Privacy_Accessibility"
        case .revealApp:
            NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
            return
        case .bluetooth:
            destination = "com.apple.preference.security?Privacy_Bluetooth"
        case .watch:
            destination = "com.apple.Touch-ID-Settings.extension"
        }
        if let url = URL(string: "x-apple.systempreferences:" + destination) {
            NSWorkspace.shared.open(url)
        }
    }
}
