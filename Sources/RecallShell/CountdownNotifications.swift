import RecallContracts
import AppKit
import RecallDesignSystem
import UserNotifications

@MainActor
final class CountdownNotifications: CountdownScheduling {
    nonisolated static let identifier = "recall.countdown"
    private var registration: Task<Void, Never>?

    static func request(deadline: Date, now: Date = .now) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = L10n.text("倒计时结束")
        content.body = L10n.text("设定的时间到了。")
        content.sound = .default
        let remaining = deadline.timeIntervalSince(now)
        let trigger = remaining > 0 ? UNTimeIntervalNotificationTrigger(timeInterval: remaining, repeats: false) : nil
        return UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
    }

    func schedule(_ deadline: Date?, fallback: @escaping @MainActor @Sendable () -> Void) {
        // A restored timer may already have alerted while Recall was closed.
        if let deadline, deadline <= .now { return }
        let previous = registration
        previous?.cancel()
        registration = Task {
            // A pause or restart must also supersede an in-flight center.add.
            await previous?.value
            guard !Task.isCancelled else { return }
            if Bundle.main.bundleURL.pathExtension == "app" {
                let center = UNUserNotificationCenter.current()
                guard let deadline else {
                    center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
                    return
                }
                let granted = try? await center.requestAuthorization(options: [.alert, .sound])
                guard !Task.isCancelled else { return }
                if granted == true {
                    do {
                        try await center.add(Self.request(deadline: deadline))
                        return
                    } catch {
                        center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
                    }
                }
            }
            guard let deadline else { return }
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            if !Task.isCancelled { fallback() }
        }
    }

    deinit { registration?.cancel() }
}
