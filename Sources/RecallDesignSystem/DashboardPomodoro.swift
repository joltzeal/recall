import SwiftUI
import RecallContracts

struct Pomodoro: Codable, Equatable {
    static let preference = "recall.dashboard.pomodoro.v1"

    enum Phase: String, Codable, CaseIterable {
        case focus, shortBreak, longBreak

        var title: String {
            switch self {
            case .focus: L10n.text("专注")
            case .shortBreak: L10n.text("短休")
            case .longBreak: L10n.text("长休")
            }
        }

        var duration: TimeInterval {
            switch self {
            case .focus: 25 * 60
            case .shortBreak: 5 * 60
            case .longBreak: 15 * 60
            }
        }
    }

    enum Status: Codable, Equatable {
        case ready, running(until: Date), paused(remaining: TimeInterval)
    }

    enum Action {
        case select(Phase), start, pause, reset, checkDeadline
    }

    private(set) var phase = Phase.focus
    private(set) var status = Status.ready
    private var completionDay = ""
    private var completed = 0

    init(defaults: UserDefaults) {
        if let data = defaults.data(forKey: Self.preference),
           let saved = try? JSONDecoder().decode(Self.self, from: data) {
            self = saved
        }
    }

    var deadline: Date? {
        if case .running(let end) = status { return end }
        return nil
    }

    func count(on day: String) -> Int {
        completionDay == day ? completed : 0
    }

    func remaining(at now: Date) -> TimeInterval {
        switch status {
        case .ready: phase.duration
        case .running(let end): min(phase.duration, max(0, end.timeIntervalSince(now)))
        case .paused(let seconds): seconds
        }
    }

    func nextPhase(completed: Int) -> Phase {
        guard phase == .focus else { return .focus }
        return completed.isMultiple(of: 4) ? .longBreak : .shortBreak
    }

    // A late click and a wake-up may arrive together. Settle the expired phase just once.
    mutating func apply(_ action: Action, at now: Date) -> Phase? {
        if let deadline, deadline <= now {
            let finished = phase
            status = .ready
            if finished == .focus {
                let day = LocalDay.key(deadline)
                completed = count(on: day) + 1
                completionDay = day
            }
            phase = nextPhase(completed: completed)
            return finished
        }
        switch action {
        case .select(let selection):
            if status == .ready { phase = selection }
        case .start:
            if deadline == nil { status = .running(until: now.addingTimeInterval(remaining(at: now))) }
        case .pause:
            if deadline != nil { status = .paused(remaining: remaining(at: now)) }
        case .reset:
            status = .ready
        case .checkDeadline:
            break
        }
        return nil
    }
}

struct DashboardPomodoro: View {
    let model: Workbench
    let today: String
    let size: CGSize

    private var timer: Pomodoro { model.pomodoro }

    private var accent: ThemeColor { timer.phase == .focus ? DashboardTheme.rose : DashboardTheme.mint }
    enum Arrangement { case inline, split, stacked, compact }

    var arrangement: Arrangement {
        if size.height <= DashboardTheme.inlineTimerHeight { return .inline }
        if size.width >= DashboardTheme.timerColumn * 2 + DashboardTheme.inset * 2 && size.width > size.height {
            return .split
        }
        return size.height >= DashboardTheme.tallCardHeight ? .stacked : .compact
    }

    private var statusLabel: String {
        switch timer.status {
        case .ready: timer.phase.title
        case .running: timer.phase.title + L10n.text("中")
        case .paused: L10n.text("已暂停")
        }
    }

    var body: some View {
        if arrangement == .inline {
            HStack(spacing: ControlMetrics.popoverInset) {
                VStack(alignment: .leading, spacing: 5) {
                    title
                    tally
                }
                Spacer(minLength: 0)
                phases
                Spacer(minLength: 0)
                countdown
                actions
            }
            .padding(.horizontal, DashboardTheme.inset)
            .frame(maxHeight: .infinity)
        } else {
            VStack(spacing: ControlMetrics.popoverInset) {
                HStack {
                    DashboardHeading(symbol: "timer", title: L10n.text("番茄钟"))
                    Spacer(minLength: 0)
                    tally
                }
                if arrangement == .split {
                    HStack(spacing: ControlMetrics.popoverInset) {
                        countdown.frame(maxWidth: .infinity)
                        Palette.divider.frame(width: 1).padding(.vertical, DashboardTheme.inset)
                        VStack(spacing: DashboardTheme.inset) {
                            phases
                            nextPhase
                            actions
                        }.frame(maxWidth: .infinity)
                    }
                    .frame(maxWidth: DashboardTheme.timerRingLimit * 2)
                } else {
                    phases
                    countdown.frame(maxHeight: .infinity)
                    if arrangement == .stacked { nextPhase }
                    actions
                }
            }
            .padding(DashboardTheme.inset)
        }
    }

    private var nextPhase: some View {
        let end = timer.deadline ?? Date.now.addingTimeInterval(timer.remaining(at: .now))
        let next = timer.nextPhase(completed: timer.count(on: LocalDay.key(end)) + 1)
        return Text(L10n.text("接下来 · %@ %@ 分钟", "\(next.title)", "\(Int(next.duration / 60))"))
            .font(ContentFont.caption).foregroundStyle(Palette.secondary)
    }

    private var title: some View {
        DashboardHeading(symbol: "timer", title: L10n.text("番茄钟"), compact: true)
    }

    private var tally: some View {
        Text(L10n.text("今日专注 %@ 轮", "\(timer.count(on: today))"))
            .font(ContentFont.caption).monospacedDigit().foregroundStyle(Palette.muted)
    }

    private var phases: some View {
        RecallSegmentedControl(title: L10n.text("番茄钟阶段"), selection: Binding(
            get: { timer.phase },
            set: { model.updatePomodoro(.select($0)) }
        ), options: Pomodoro.Phase.allCases.map { ($0, $0.title) })
        .fixedSize()
        .disabled(timer.status != .ready)
        .recallHelp(L10n.text("专注 25 分钟，短休 5 分钟，每 4 轮长休 15 分钟。重置后可切换阶段。"))
    }

    @ViewBuilder private var countdown: some View {
        if let end = timer.deadline {
            TimelineView(.periodic(from: end.addingTimeInterval(-timer.phase.duration), by: 1)) { context in
                clock(at: context.date)
            }
        } else {
            clock(at: .now)
        }
    }

    private func clock(at now: Date) -> some View {
        let remaining = timer.remaining(at: now)
        let seconds = Int(remaining.rounded(.up))
        let digits = Text(verbatim: String(format: "%02d:%02d", seconds / 60, seconds % 60)).monospacedDigit()
        return Group {
            switch arrangement {
            case .inline:
                VStack(spacing: 4) {
                    digits.font(DashboardTheme.number)
                    RecallProgress(value: timer.phase.duration - remaining, total: timer.phase.duration)
                }.fixedSize(horizontal: true, vertical: false)
            case .split, .stacked:
                GeometryReader { proxy in
                    let diameter = min(proxy.size.width, proxy.size.height, DashboardTheme.timerRingLimit)
                    let stroke = DashboardTheme.timerStroke
                    ZStack {
                        Circle().stroke(Palette.action, lineWidth: stroke)
                        Circle().trim(from: 0, to: remaining / timer.phase.duration)
                            .stroke(accent, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        VStack(spacing: ControlMetrics.labelSpacing) {
                            digits.font(DashboardTheme.timerDigits(diameter * 0.23))
                            Text(statusLabel).font(ContentFont.heading).foregroundStyle(accent)
                        }
                    }
                    .padding(stroke / 2)
                    .frame(width: diameter, height: diameter)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            case .compact:
                VStack(spacing: ControlMetrics.inset) {
                    digits.font(DashboardTheme.timerDigits(min(size.width / 5, size.height / 5)))
                    RecallProgress(value: timer.phase.duration - remaining, total: timer.phase.duration)
                        .frame(width: DashboardTheme.timerColumn)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("%@剩余 %@ 分 %@ 秒", "\(timer.phase.title)", "\(seconds / 60)", "\(seconds % 60)"))
    }

    private var actions: some View {
        let running = timer.deadline != nil
        let label = running ? L10n.text("暂停") : timer.status == .ready ? L10n.text("开始") : L10n.text("继续")
        return HStack(spacing: 6) {
            RecallButton {
                model.updatePomodoro(running ? .pause : .start)
            } label: {
                RecallLabel(label, symbol: running ? "pause.fill" : "play.fill", size: 11)
            }.buttonStyle(PrimaryButton())
            IconButton("arrow.counterclockwise", L10n.text("重置当前阶段"), size: 15) {
                model.updatePomodoro(.reset)
            }.disabled(timer.status == .ready)
        }.fixedSize()
    }
}
