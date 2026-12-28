import SwiftUI

struct RecallSkeleton: View {
    @Environment(\.recallTheme) private var theme
    var lines = 3
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        bars.foregroundStyle(Palette.action)
            .overlay {
                if !reduceMotion {
                    TimelineView(.periodic(from: .now, by: Motion.shimmerFrame)) { timeline in
                        let time = timeline.date.timeIntervalSinceReferenceDate / Motion.shimmerPeriod
                        let phase = CGFloat(time - floor(time)) * 2 - 0.5
                        LinearGradient(colors: [.clear, theme.secondary.opacity(0.24), .clear],
                                       startPoint: UnitPoint(x: phase - 0.45, y: 0),
                                       endPoint: UnitPoint(x: phase + 0.45, y: 0.7))
                    }.mask(bars)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L10n.text("正在加载摘要"))
    }

    private var bars: some View {
        VStack(alignment: .leading, spacing: ControlMetrics.skeletonSpacing) {
            ForEach(0..<lines, id: \.self) { index in
                GeometryReader { bounds in
                    Capsule()
                        .frame(width: bounds.size.width * (index == lines - 1 ? ControlMetrics.skeletonEnd : 1))
                }
                .frame(height: ControlMetrics.skeletonHeight)
            }
        }
    }
}

struct TextReplacement {
    let original: String
    let result: String
    private let erase: TimeInterval
    private let type: TimeInterval

    init(from original: String, to result: String) {
        self.original = original
        self.result = result
        erase = min(Motion.eraseTime, Double(original.count) * Motion.characterTime)
        type = min(Motion.typeTime, Double(result.count) * Motion.characterTime)
    }

    var duration: TimeInterval { erase + type }

    func frame(at elapsed: TimeInterval) -> String {
        if elapsed >= duration { return result }
        if elapsed < erase {
            let count = Int(Double(original.count) * max(0, elapsed) / erase)
            return String(original.dropLast(count))
        }
        return String(result.prefix(Int(Double(result.count) * (elapsed - erase) / type)))
    }
}

/// Keep the destination's layout throughout the animation. Only subsequent generated changes type in.
struct RecallGeneratedText: View {
    let text: String
    let generated: Bool
    let loading: Bool
    var lines = 3
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var displayed: String?
    @State private var animating = false

    private struct Update: Equatable {
        let text: String
        let animate: Bool
    }

    var body: some View {
        let update = Update(text: text, animate: generated && !reduceMotion)
        let replacing = update.animate && displayed != nil && (animating || displayed != text)
        ZStack(alignment: .topLeading) {
            if loading && text.isEmpty {
                RecallSkeleton(lines: min(3, lines))
            } else if !text.isEmpty {
                Text(verbatim: text)
                    .opacity(replacing ? 0 : 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .topLeading) {
                        if replacing, let displayed {
                            (Text(verbatim: displayed) + Text("▏").foregroundStyle(Palette.focus))
                                .accessibilityHidden(true)
                        }
                    }
                    .lineLimit(lines)
                    .clipped()
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: text))
            } else {
                Color.clear.frame(height: 0).accessibilityHidden(true)
            }
        }
        .task(id: update) {
            defer {
                if !Task.isCancelled {
                    displayed = text
                    animating = false
                }
            }
            guard update.animate, let prior = displayed, prior != text, !text.isEmpty else { return }
            let transition = TextReplacement(from: prior, to: text)
            let start = ContinuousClock.now
            animating = true
            while !Task.isCancelled {
                let elapsed = start.duration(to: .now)
                guard elapsed < .seconds(transition.duration) else { return }
                let parts = elapsed.components
                displayed = transition.frame(at: Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
                do { try await Task.sleep(for: Motion.textFrame) } catch { return }
            }
        }
        .onDisappear { displayed = nil; animating = false }
    }
}
