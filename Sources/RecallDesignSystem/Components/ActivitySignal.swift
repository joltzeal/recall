import SwiftUI

struct RecallActivitySignal: View {
    enum Style: String, CaseIterable {
        case pixel, cat, dog, wave, lights
        var title: String {
            switch self {
            case .pixel: L10n.text("像素精灵")
            case .cat: L10n.text("猫咪")
            case .dog: L10n.text("小狗")
            case .wave: L10n.text("声波")
            case .lights: L10n.text("信号灯")
            }
        }
    }

    enum State {
        case idle, running, approval, done, stopped

        var color: Color {
            switch self {
            case .idle: IslandTheme.idle
            case .running: IslandTheme.running
            case .approval: IslandTheme.approval
            case .done: IslandTheme.done
            case .stopped: IslandTheme.stopped
            }
        }
    }

    let style: Style
    let state: State
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let resting = state == .idle
        let paused = reduceMotion || state == .done || state == .stopped
        TimelineView(IslandTheme.schedule(paused: paused, resting: resting)) { timeline in
            let time = paused ? 0 : timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                if style == .cat || style == .dog {
                    drawPet(in: &context, size: size, time: time)
                    return
                }
                if style == .lights {
                    let lamps: [State] = [state == .stopped ? .stopped : .approval, .running, .done]
                    for (index, lamp) in lamps.enumerated() {
                        let rect = CGRect(x: 5 + index * 13, y: 5, width: 8, height: 8)
                        let brightness = state == lamp ? 0.8 + 0.2 * cos(time * 5) : 0.19
                        context.fill(Path(ellipseIn: rect), with: .color(lamp.color.opacity(brightness)))
                    }
                    return
                }
                if style == .pixel {
                    let alternate = cos(time * 9) < 0
                    let sprite = [0b001000100, 0b011111110, 0b111111111, 0b110111011,
                                  0b111111111, 0b011111110, alternate ? 0b001000010 : 0b010000100]
                    let offset = alternate ? 1 : 3
                    for (y, line) in sprite.enumerated() {
                        for x in 0..<9 where line & (1 << x) != 0 {
                            let pixel = CGRect(x: x * 2, y: y * 2 + offset, width: 2, height: 2)
                            context.fill(Path(pixel), with: .color(state.color))
                        }
                    }
                }
                let bars = style == .wave ? 10 : 5
                for index in 0..<bars {
                    let height = state == .idle ? 3 : 4 + 11 * abs(sin(time * 4.5 + Double(index) * 0.81))
                    let rect = CGRect(x: size.width - CGFloat((bars - index) * 4), y: (size.height - height) / 2,
                                      width: 2.5, height: height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1.25), with: .color(state.color))
                }
            }
        }
        .frame(width: IslandTheme.signal.width, height: IslandTheme.signal.height)
        .accessibilityHidden(true)
    }

    private func drawPet(in context: inout GraphicsContext, size: CGSize, time: Double) {
        let dog = style == .dog
        let resting = state == .idle
        let coat = dog ? IslandTheme.puppy : IslandTheme.tabby
        let fur = IslandTheme.fur
        let beat = time * (resting ? 2 : 10)
        let step = resting ? 0 : sin(beat).rounded()
        let lift = resting ? (sin(beat) + 1) * 0.35 : abs(step)
        let unit = size.height / 12
        context.translateBy(x: (size.width - 24 * unit) / 2, y: 0)
        context.scaleBy(x: unit, y: unit)
        func block(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: Color) {
            context.fill(Path(CGRect(x: x, y: y, width: width, height: height)), with: .color(color))
        }

        // The tail and paws move independently of the head and shoulders.
        for index in 0..<5 {
            let segment = CGFloat(index)
            let sway = sin(beat - segment * 0.45) * segment * (dog ? 0.55 : 0.28)
            block(18 + min(segment, 2) + sway, 7 - segment - lift, 2, 2, index == 4 ? fur : coat)
        }
        for x: CGFloat in [6, 10, 15, 18] {
            let stride = (x == 6 || x == 15) ? step : -step
            block(x + stride, 9 - lift, 2, 3 + lift - max(0, stride), fur)
        }
        context.translateBy(x: 0, y: -lift)
        block(6, 6, 14, 4, fur)
        block(9, 5, 10, 3, coat)
        block(9, 6, 1, 4, IslandTheme.running)
        block(2, 4, 8, 5, fur)
        block(3, 3, 6, 7, fur)
        if dog {
            block(1, 3, 2, 5, coat)
            block(9, 3, 2, 5, coat)
            block(7, 3, 2, 3, coat)
            block(5, 7, 2, 1, IslandTheme.background)
            if !resting { block(5, 8, 2, 1 + abs(step), IslandTheme.nose) }
        } else {
            for x: CGFloat in [2, 8] {
                block(x, 2, 2, 3, coat)
                block(x == 2 ? 2 : 9, 1, 1, 1, coat)
            }
            block(5, 3, 2, 2, coat)
            block(5, 7, 2, 1, IslandTheme.nose)
            for x: CGFloat in [0, 9] { block(x, 8, 3, 1, fur) }
        }
        let blinking = time.truncatingRemainder(dividingBy: 3.5) > 3.18
        for x: CGFloat in [3, 8] {
            if blinking { block(x - 0.5, 6, 2, 1, IslandTheme.background) }
            else { block(x, 5, 1, 2, IslandTheme.background) }
        }
    }
}
