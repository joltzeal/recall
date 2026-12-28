import AppKit
import UserNotifications
import RecallContracts
import RecallDesignSystem

@MainActor
final class CredentialSession: NSObject {
    nonisolated static let reminderPrefix = "recall.credentials.due."
    let desk: VaultDesk
    private var scheduling: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var monitor: Any?
    private var lastActivity = ContinuousClock.now

    init(vault: any CredentialVault, projects: (any RecordReader)?) {
        desk = VaultDesk(vault: vault, projects: projects, clipboard: VaultClipboard())
        super.init()
        desk.reminders = { [weak self] dates in self?.schedule(dates) }
        desk.didOpen = { [weak self] in self?.observeActivity() }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(secure), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(secure),
            name: Notification.Name("com.apple.screenIsLocked"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(secure),
            name: NSApplication.willTerminateNotification, object: nil)
    }

    private func observeActivity() {
        lastActivity = .now
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            MainActor.assumeIsolated {
                if self?.desk.isPresented == true { self?.lastActivity = .now }
            }
            return event
        }
        timeout = Task { [weak self] in
            while !Task.isCancelled {
                guard let deadline = self?.lastActivity.advanced(by: .seconds(300)) else { return }
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !Task.isCancelled, let self else { return }
                if self.lastActivity.duration(to: .now) >= .seconds(300) {
                    self.secure()
                    return
                }
            }
        }
    }

    @objc private func secure() {
        timeout?.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        desk.lock()
    }

    func shutdown() {
        desk.isPresented = false
        secure()
        schedule([])
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        DistributedNotificationCenter.default().removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    private func schedule(_ dates: [Date]) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let previous = scheduling
        previous?.cancel()
        scheduling = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            let prefix = Self.reminderPrefix
            let upcoming = Set(dates.flatMap { date in
                [7, 1, 0].compactMap { offset -> Date? in
                    let calendar = Calendar.current
                    guard let day = calendar.date(byAdding: .day, value: -offset, to: date),
                          let time = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day),
                          time > Date() else { return nil }
                    return time
                }
            })
            let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
            guard !Task.isCancelled else { return }
            center.removePendingNotificationRequests(withIdentifiers: pending)
            guard !upcoming.isEmpty,
                  (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
            for date in upcoming.sorted().prefix(24) {
                guard !Task.isCancelled else { return }
                let content = UNMutableNotificationContent()
                content.title = L10n.text("Recall · 凭据到期提醒")
                content.body = L10n.text("有凭据需要检查，请打开凭据库。")
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour], from: date)
                let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
                try? await center.add(UNNotificationRequest(identifier: prefix + LocalDay.key(date),
                                                            content: content, trigger: trigger))
            }
        }
    }
}
