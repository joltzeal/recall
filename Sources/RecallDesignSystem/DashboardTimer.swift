import SwiftUI

@MainActor package protocol CountdownScheduling: AnyObject, Sendable {
    func schedule(_ deadline: Date?, fallback: @escaping @MainActor @Sendable () -> Void)
}

extension EnvironmentValues {
    @Entry package var countdownScheduler: (any CountdownScheduling)? = nil
}

struct CountdownTimer: Codable, Equatable {
    enum Status: Codable, Equatable {
        case ready, running(until: Date), paused(remaining: TimeInterval), finished
    }

    enum Action {
        case configure(Int), start, pause, reset, checkDeadline
    }

    private(set) var duration = 300
    private(set) var status = Status.ready

    var deadline: Date? {
        if case .running(let end) = status { return end }
        return nil
    }

    var configurable: Bool { status == .ready || status == .finished }

    func remaining(at now: Date) -> TimeInterval {
        switch status {
        case .ready: TimeInterval(duration)
        case .running(let end): min(TimeInterval(duration), max(0, end.timeIntervalSince(now)))
        case .paused(let remaining): remaining
        case .finished: 0
        }
    }

    mutating func apply(_ action: Action, at now: Date) -> Bool {
        if let deadline, deadline <= now {
            status = .finished
            return true
        }
        switch action {
        case .configure(let seconds):
            guard configurable, (1...86399).contains(seconds) else { return false }
            duration = seconds
            status = .ready
        case .start:
            guard deadline == nil else { return false }
            let seconds = configurable ? TimeInterval(duration) : remaining(at: now)
            status = .running(until: now.addingTimeInterval(seconds))
        case .pause:
            if deadline != nil { status = .paused(remaining: remaining(at: now)) }
        case .reset: status = .ready
        case .checkDeadline: break
        }
        return false
    }
}

struct DashboardTimer: View {
    let model: Workbench
    let inline: Bool
    @State private var editing = false
    @State private var hours = ""
    @State private var minutes = ""
    @State private var seconds = ""

    private var configuredDuration: Int? {
        guard let h = Int(hours), (0...23).contains(h),
              let m = Int(minutes), (0...59).contains(m),
              let s = Int(seconds), (0...59).contains(s) else { return nil }
        let duration = h * 3600 + m * 60 + s
        return duration > 0 ? duration : nil
    }

    private var timer: CountdownTimer { model.dashboardTools.timer }

    var body: some View {
        let layout = inline ? AnyLayout(HStackLayout(spacing: ControlMetrics.popoverInset))
                            : AnyLayout(VStackLayout(spacing: ControlMetrics.popoverInset))
        layout {
            HStack {
                DashboardHeading(symbol: "hourglass", title: L10n.text("倒计时"), compact: inline)
                    .frame(minWidth: DashboardTheme.dragTitleWidth - DashboardTheme.inset, alignment: .leading)
                if !inline { Spacer(minLength: 0) }
                IconButton("SquarePen", L10n.text("设置时长"), size: 14) {
                    hours = String(timer.duration / 3600)
                    minutes = String(timer.duration / 60 % 60)
                    seconds = String(timer.duration % 60)
                    editing = true
                }
                .disabled(!timer.configurable)
                .recallPopover(isPresented: $editing) { editor }
            }
            Spacer(minLength: 0)
            if let end = timer.deadline {
                TimelineView(.periodic(from: end.addingTimeInterval(-Double(timer.duration)), by: 1)) {
                    clock(at: $0.date)
                }
            } else {
                clock(at: .now)
            }
            Spacer(minLength: 0)
            actions
        }
        .padding(.horizontal, DashboardTheme.inset)
        .padding(.vertical, inline ? ControlMetrics.inset : DashboardTheme.inset)
        .frame(maxHeight: .infinity)
        .disabled(model.dashboardTools.failure != nil)
    }

    private func clock(at now: Date) -> some View {
        let remaining = timer.remaining(at: now)
        let value = Int(remaining.rounded(.up))
        return VStack(spacing: ControlMetrics.labelSpacing) {
            Text(verbatim: String(format: "%02d:%02d:%02d", value / 3600, value / 60 % 60, value % 60))
                .font(inline ? DashboardTheme.number : DashboardTheme.metricNumber).monospacedDigit()
                .foregroundStyle(timer.status == .finished ? Palette.focus : Palette.ink)
            RecallProgress(value: Double(timer.duration) - remaining, total: Double(timer.duration))
                .controlSize(.small)
        }.fixedSize(horizontal: true, vertical: false)
    }

    private var actions: some View {
        let running = timer.deadline != nil
        let title = switch timer.status {
        case .ready: L10n.text("开始")
        case .paused: L10n.text("继续")
        case .running: L10n.text("暂停")
        case .finished: L10n.text("再来一次")
        }
        return HStack(spacing: ControlMetrics.inset) {
            RecallButton {
                model.updateTimer(running ? .pause : .start)
            } label: {
                RecallLabel(title, symbol: running ? "pause.fill" : "play.fill", size: 11)
            }.buttonStyle(PrimaryButton())
            IconButton("arrow.counterclockwise", L10n.text("重置倒计时"), size: 15) {
                model.updateTimer(.reset)
            }.disabled(timer.status == .ready)
        }.fixedSize()
    }

    private var editor: some View {
        RecallPopover(symbol: "hourglass", title: L10n.text("设置倒计时")) {
            IconButton("X", L10n.text("关闭"), size: 13, box: .compact) { editing = false }
        } content: {
            HStack {
                RecallTextField(L10n.text("小时"), text: $hours)
                Text(L10n.text("时"))
                RecallTextField(L10n.text("分钟"), text: $minutes)
                Text(L10n.text("分"))
                RecallTextField(L10n.text("秒"), text: $seconds)
                Text(L10n.text("秒"))
            }
            if configuredDuration == nil {
                Text(L10n.text("请输入 00:00:01 到 23:59:59 之间的时长。")).foregroundStyle(Palette.warning)
            }
            HStack {
                Spacer()
                RecallButton(L10n.text("确定")) {
                    guard let configuredDuration else { return }
                    model.updateTimer(.configure(configuredDuration))
                    if model.dashboardTools.failure == nil { editing = false }
                }
                .buttonStyle(PrimaryButton())
                .disabled(configuredDuration == nil)
            }
        }
    }
}
