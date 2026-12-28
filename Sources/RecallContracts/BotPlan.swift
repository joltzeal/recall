import Foundation

public extension BotJob {
    /// Parse common Chinese time requests locally. The resulting form is always reviewed before activation.
    static func suggested(_ input: String, bot: UUID, now: Date = .now, calendar: Calendar = .current) -> BotJob? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var job = BotJob(bot: bot)
        job.goal = text
        job.reminder = text.contains("提醒")
        if let match = text.firstMatch(of: /^(每隔|每|再过|过)?([0-9]{1,5})\s*(分钟|小时)(后)?[，, ]*/) {
            guard let count = Int(match.2), count > 0 else { return nil }
            let repeats = match.1 == "每" || match.1 == "每隔"
            guard repeats || match.4 != nil || match.1 != nil else { return nil }
            job.minutes = count * (match.3 == "小时" ? 60 : 1)
            job.first = now.addingTimeInterval(Double(job.minutes * 60))
            job.schedule = repeats ? .interval : .once
            job.goal = String(text[match.range.upperBound...])
        } else if let match = text.firstMatch(of: /^(每天|每日|工作日|每个工作日|每周[一二三四五六日天]|明天|今天|今晚)\s*(上午|早上|下午|晚上|中午)?\s*([0-9]{1,2})(?:点半|[:：点时]([0-9]{1,2})?分?)[，, ]*/) {
            let prefix = String(match.1)
            var hour = Int(match.3) ?? 0
            if (["下午","晚上","中午"].contains(String(match.2 ?? "")) || prefix == "今晚") && hour < 12 { hour += 12 }
            let minute = match.4.flatMap { Int($0) } ?? (match.0.contains("点半") ? 30 : 0)
            guard hour < 24, minute < 60 else { return nil }
            var parts = DateComponents(hour: hour, minute: minute)
            if prefix.hasPrefix("每周") {
                let days = Array("日一二三四五六")
                parts.weekday = (days.firstIndex(of: prefix.last ?? "日") ?? 0) + 1
                job.schedule = .weekly
            } else if prefix.contains("工作日") { job.schedule = .weekdays }
            else if prefix.hasPrefix("每") { job.schedule = .daily }
            else { job.schedule = .once }
            guard let base = calendar.date(byAdding: .day, value: prefix == "明天" ? 1 : 0, to: calendar.startOfDay(for: now)),
                  let time = calendar.nextDate(after: base.addingTimeInterval(-1), matching: parts, matchingPolicy: .nextTime) else { return nil }
            job.first = time
            job.goal = String(text[match.range.upperBound...])
        } else { return nil }
        if job.goal.hasPrefix("提醒我") { job.goal.removeFirst(3) }
        job.name = String(job.goal.prefix(26))
        return job
    }
}
