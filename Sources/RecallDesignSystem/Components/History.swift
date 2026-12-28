import SwiftUI

struct RecallHistoryStrip: View {
    let colors: [ThemeColor?]

    var body: some View {
        Canvas { context, size in
            let stride = size.width / CGFloat(max(1, colors.count))
            let gap = min(2, stride * 0.3)
            for (index, color) in colors.enumerated() {
                let rect = CGRect(x: stride * CGFloat(index) + gap / 2, y: 0, width: stride - gap, height: size.height)
                context.fill(Path(roundedRect: rect, cornerRadius: gap), with: .style(color ?? Palette.outline))
            }
        }.frame(height: SiteTheme.historyHeight)
    }
}

struct RecallTrend: View {
    struct Series {
        let values: [Int?]
        let tint: ThemeColor

        // Isolated samples are drawn as points. A missing value breaks the line.
        func segments(in size: CGSize, ceiling: Int) -> [[CGPoint]] {
            let step = size.width / CGFloat(max(values.count - 1, 1))
            var segments = [[CGPoint]]()
            var points = [CGPoint]()
            for (index, value) in values.enumerated() {
                if let value {
                    let ratio = CGFloat(value) / CGFloat(max(ceiling, 1))
                    points.append(CGPoint(x: CGFloat(index) * step, y: size.height * (1 - ratio)))
                } else if !points.isEmpty {
                    segments.append(points)
                    points = []
                }
            }
            if !points.isEmpty { segments.append(points) }
            return segments
        }
    }

    let series: [Series]
    var showScale = false

    var body: some View {
        let peak = series.flatMap(\.values).compactMap { $0 }.max() ?? 0
        let ceiling = max(10, ((peak + 9) / 10) * 10)
        HStack(spacing: ControlMetrics.inset) {
            if showScale {
                VStack(alignment: .trailing, spacing: 0) {
                    Text("\(ceiling)")
                    Spacer()
                    Text("\(ceiling / 2)")
                    Spacer()
                    Text("0")
                }.font(ContentFont.small).monospacedDigit().foregroundStyle(Palette.muted)
            }
            Canvas { context, size in
                if showScale {
                    for index in 0...2 {
                        let y = size.height * CGFloat(index) / 2
                        let rect = CGRect(x: 0, y: y, width: size.width, height: ControlMetrics.hairline)
                        context.fill(Path(rect), with: .style(Palette.outline))
                    }
                }
                for line in series {
                    for points in line.segments(in: size, ceiling: ceiling) {
                        if points.count == 1, let point = points.first {
                            let dot = CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)
                            context.fill(Path(ellipseIn: dot), with: .style(line.tint))
                        } else {
                            var path = Path()
                            path.addLines(points)
                            context.stroke(path, with: .style(line.tint), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                        }
                    }
                }
            }.padding(.vertical, showScale ? ControlMetrics.fieldVertical : 2).padding(.horizontal, 2)
        }
    }
}
