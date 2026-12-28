import AppKit
import UserNotifications
import RecallContracts
import RecallDesignSystem

@MainActor
final class AssistantNotifications: NSObject, UNUserNotificationCenterDelegate {
    weak var desk: AssistantDesk?
    var open: ((BotRun?) -> Void)?
    var openCredentials: (() -> Void)?
    private var plan = [String: String]()
    private var registration: Task<Void, Never>?
    private var scheduled = Set<String>()
    private var loaded = false

    private static func identifier(_ job: UUID, _ due: Date) -> String {
        "recall.plan.\(job.uuidString).\(Int64((due.timeIntervalSince1970 * 1000).rounded()))"
    }

    var openCountdown: (() -> Void)?

    func install() {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let later = UNNotificationAction(identifier: "later", title: L10n.text("15 分钟后提醒"))
        let mute = UNNotificationAction(identifier: "mute", title: L10n.text("仅站内通知"))
        let reply = UNTextInputNotificationAction(identifier: "reply", title: L10n.text("回复"),
                                                   textInputButtonTitle: L10n.text("发送"), textInputPlaceholder: L10n.text("继续这项工作"))
        center.setNotificationCategories([
            UNNotificationCategory(identifier: "recall.reply", actions: [reply, later, mute],
                                   intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: "recall.reminder", actions: [later, mute],
                                   intentIdentifiers: [], options: [])
        ])
    }

    func install(_ desk: AssistantDesk) {
        self.desk = desk
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        desk.askPermission = {
            (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.badge, .alert, .sound])) == true
        }
        desk.settingsChanged = { [weak self] snapshot in self?.sync(snapshot) }
        desk.handled = { run in
            var ids = [run.id.uuidString]
            if let due = run.scheduledFor { ids.append(Self.identifier(run.job, due)) }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
        }
    }

    func sync(_ snapshot: BotSnapshot) {
        let settings = snapshot.book.settings
        let jobs = snapshot.book.jobs.filter { settings.desktop && $0.reminder && !$0.paused && $0.delivery != .silent }
        let upcoming = Dictionary(uniqueKeysWithValues: jobs.compactMap { job in
            snapshot.next[job.id].map { (Self.identifier(job.id, $0), job.name) }
        })
        guard settings.desktop || !plan.isEmpty else { return }
        guard upcoming != plan || (!loaded && registration == nil) else { return }
        registration?.cancel()
        let previous = registration
        plan = upcoming
        registration = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let center = UNUserNotificationCenter.current()
            let pending = await center.pendingNotificationRequests()
            if Task.isCancelled { return }
            let removed = pending.compactMap { request -> String? in
                let key = request.identifier
                guard key.hasPrefix("recall.plan."), upcoming[key] == nil else { return nil }
                if settings.desktop, let time = request.content.userInfo["due"] as? Double,
                   time <= Date().timeIntervalSince1970 { return nil }
                return key
            }
            center.removePendingNotificationRequests(withIdentifiers: removed)
            scheduled.subtract(removed)
            if !settings.desktop { scheduled.removeAll() }
            for job in jobs {
                guard let date = snapshot.next[job.id], date > Date(), !Task.isCancelled else { continue }
                let key = Self.identifier(job.id, date)
                if pending.contains(where: { $0.identifier == key && $0.content.title == job.name }) {
                    scheduled.insert(key)
                    continue
                }
                let content = UNMutableNotificationContent()
                content.title = job.name
                content.body = L10n.text("提醒时间到了，打开 Recall 查看。")
                content.categoryIdentifier = "recall.reminder"
                content.threadIdentifier = job.id.uuidString
                content.userInfo = ["job": job.id.uuidString, "due": date.timeIntervalSince1970]
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, date.timeIntervalSinceNow), repeats: false)
                do {
                    try await center.add(UNNotificationRequest(identifier: key, content: content, trigger: trigger))
                    scheduled.insert(key)
                } catch { desk?.issue = L10n.text("系统提醒登记失败，请检查通知权限。") }
            }
            loaded = !Task.isCancelled
        }
    }

    func alert(_ run: BotRun, job: BotJob) async {
        guard Bundle.main.bundleURL.pathExtension == "app", let desk else { return }
        if job.reminder, let due = run.scheduledFor {
            let key = Self.identifier(job.id, due)
            if scheduled.remove(key) != nil { return }
            let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
            if delivered.contains(where: { $0.request.identifier == key }) { return }
        }
        if NSApp.isActive, desk.viewingConversation, desk.selected == job.id, !job.reminder { return }
        let content = UNMutableNotificationContent()
        content.title = job.temporary ? L10n.text("Recall · 临时对话") : job.name
        content.body = job.reminder ? L10n.text("提醒时间到了，打开 Recall 查看。") :
            (run.needsMe ? L10n.text("有一件事需要你处理。") : L10n.text("有新成果，打开 Recall 查看。"))
        content.categoryIdentifier = job.reminder || run.advisory ? "recall.reminder" : "recall.reply"
        content.threadIdentifier = job.id.uuidString
        content.userInfo = ["job": job.id.uuidString, "run": run.id.uuidString]
        do {
            try await UNUserNotificationCenter.current().add(UNNotificationRequest(
                identifier: run.id.uuidString, content: content, trigger: nil))
        } catch { desk.issue = L10n.text("系统通知投递失败，可在助手中查看消息。") }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                             willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        if notification.request.identifier == CountdownNotifications.identifier { return [.banner, .list, .sound] }
        if notification.request.identifier.hasPrefix(CredentialSession.reminderPrefix) { return [.banner, .list] }
        let id = notification.request.content.userInfo["job"] as? String
        return await MainActor.run {
            let reading = desk?.viewingConversation == true && desk?.selected.uuidString == id
            return reading ? [.list] : [.banner, .list]
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.notification.request.identifier == CountdownNotifications.identifier {
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                await MainActor.run { openCountdown?() }
            }
            return
        }
        if response.notification.request.identifier.hasPrefix(CredentialSession.reminderPrefix) {
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
                await MainActor.run { openCredentials?() }
            }
            return
        }
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText
        let job = (info["job"] as? String).flatMap(UUID.init(uuidString:))
        let identifier = (info["run"] as? String).flatMap(UUID.init(uuidString:))
        let due = info["due"] as? Double
        guard let job else { return }
        await respond(action: action, job: job, text: text, identifier: identifier, due: due)
    }

    private func respond(action: String, job: UUID, text: String?, identifier: UUID?, due: Double?) async {
        guard let desk else { return }
        do {
            var run = identifier
            if let due {
                try await desk.service.perform(.wake)
                let rows = try await desk.service.history(job: job, query: "", before: nil)
                run = rows.first { row in
                    guard let date = row.scheduledFor else { return false }
                    return abs(date.timeIntervalSince1970 - due) < 0.001
                }?.id
            }
            await desk.reload()
            let item = desk.notifications.first { $0.id == run }
            switch action {
            case "later":
                if let run { try await desk.service.perform(.snooze(run, Date().addingTimeInterval(900))) }
                else { desk.issue = L10n.text("这条提醒已过期，请在助手中重新安排。") }
            case "mute":
                var book = try await desk.service.snapshot().book
                if let index = book.jobs.firstIndex(where: { $0.id == job }) {
                    book.jobs[index].delivery = .silent
                    try await desk.service.perform(.save(book, token: nil))
                }
            case "reply":
                if let text {
                    try await desk.service.perform(.send(BotRun(job: job, text: text)))
                    if let run { try await desk.service.perform(.read(run)) }
                }
            default:
                if item == nil { desk.selectNotification(job: job, run: run) }
                open?(item)
            }
        } catch { desk.issue = L10n.text("通知操作失败，请在助手中查看。") }
    }
}
