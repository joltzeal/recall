import Foundation
import RecallContracts

enum DashboardWidget: Hashable, Codable {
    case dueCount, projectCount, noteCount, bookmarkCount
    case pomodoro, schedule, progress, projects, notes, bookmarks
    case worldClock, countdown, timer, habits, sticky
    case plugin(String)

    static let builtins: [Self] = [
        .dueCount, .projectCount, .noteCount, .bookmarkCount,
        .pomodoro, .timer, .worldClock, .countdown, .habits, .sticky,
        .schedule, .progress, .projects, .notes, .bookmarks
    ]

    var isMetric: Bool { metricLayout != nil }

    var metricLayout: FeatureLayout? {
        switch self {
        case .dueCount: .today
        case .projectCount: .projects
        case .noteCount: .notes
        case .bookmarkCount: .bookmarks
        default: nil
        }
    }

    var widths: ClosedRange<Int> {
        isMetric ? 3...12 : 4...12
    }

    func title(plugins: [InstalledPlugin]) -> String {
        switch self {
        case .dueCount: L10n.text("待处理")
        case .projectCount: L10n.text("进行中项目")
        case .noteCount: L10n.text("笔记总数")
        case .bookmarkCount: L10n.text("收藏总数")
        case .pomodoro: L10n.text("番茄钟")
        case .worldClock: L10n.text("世界时钟")
        case .countdown: L10n.text("倒数日")
        case .timer: L10n.text("倒计时")
        case .habits: L10n.text("打卡")
        case .sticky: L10n.text("便利贴")
        case .schedule: L10n.text("日程")
        case .progress: L10n.text("任务进度")
        case .projects: L10n.text("项目")
        case .notes: L10n.text("笔记")
        case .bookmarks: L10n.text("收藏")
        case .plugin(let id): plugins.first { $0.id == id }?.manifest.displayName ?? id
        }
    }
}

struct DashboardLayout: Codable, Equatable {
    private var order = [DashboardWidget]()
    var hidden = Set<DashboardWidget>()
    private var widths = [DashboardWidget: Int]()

    static func restore(_ data: Data) -> Self {
        (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    func visible(in available: [DashboardWidget]) -> [DashboardWidget] {
        var remaining = Set(available).subtracting(hidden)
        return (order + available).filter { remaining.remove($0) != nil }
    }

    mutating func move(_ widget: DashboardWidget, to target: DashboardWidget, in available: [DashboardWidget]) {
        let visible = visible(in: available)
        guard widget != target, visible.contains(widget), visible.contains(target) else { return }
        // Keep hidden and temporarily unavailable plugins in the saved order.
        var seen = Set<DashboardWidget>()
        order = (order + available).filter { seen.insert($0).inserted }
        guard let source = order.firstIndex(of: widget), let destination = order.firstIndex(of: target) else { return }
        order.insert(order.remove(at: source), at: destination)
    }

    mutating func resize(_ widget: DashboardWidget, to columns: Int) {
        guard widget.widths.contains(columns) else { return }
        widths[widget] = columns
    }

    func span(_ widget: DashboardWidget, width: CGFloat) -> Int {
        let allowed = DashboardGrid.allowed(widget, width: width)
        if let preferred = widths[widget], allowed.contains(preferred) { return preferred }
        if widget == .pomodoro || widget == .timer || widget == .worldClock { return 12 }
        if widget.isMetric {
            if allowed.contains(3) { return 3 }
            return allowed.contains(6) ? 6 : 12
        }
        let wide = DashboardGrid.cellWidth(8, width: width) >= DashboardGrid.splitScheduleWidth
        if widget == .sticky && !wide { return 12 }
        if widget == .schedule { return wide ? 8 : 12 }
        if wide { return 4 }
        return allowed.contains(6) ? 6 : 12
    }
}

struct DashboardGrid {
    static let gap: CGFloat = 12
    static let splitScheduleWidth: CGFloat = 550
    static let inlineTimerWidth: CGFloat = 500

    struct Cell: Identifiable {
        let id: DashboardWidget
        let span: Int
        let width: CGFloat
    }

    struct Row: Identifiable {
        var id: DashboardWidget { cells[0].id }
        let cells: [Cell]

        var metricStrip: Bool { cells.count > 1 && cells.allSatisfy { $0.id.isMetric } }

        func height(for cell: Cell) -> CGFloat {
            if cell.id.isMetric { return DashboardTheme.metricHeight }
            if (cell.id == .pomodoro || cell.id == .timer) && cell.span == 12 && cell.width >= DashboardGrid.inlineTimerWidth {
                return DashboardTheme.inlineTimerHeight
            }
            if cells.contains(where: { $0.id == .schedule && $0.width < DashboardGrid.splitScheduleWidth }) { return 524 }
            if cells.contains(where: { $0.id == .schedule || $0.id == .progress }) { return 336 }
            if let clock = cells.first(where: { $0.id == .worldClock }) {
                return cells.count == 1 && clock.width >= DashboardGrid.clockGridWidth ? 226 : 268
            }
            if cells.contains(where: { $0.id == .plugin(HostPlugin.sites.rawValue) }) {
                return DashboardTheme.tallCardHeight
            }
            if cells.contains(where: { $0.id == .habits }) { return 264 }
            return 240
        }
    }

    static let clockGridWidth = DashboardTheme.clockColumn * 4 + DashboardTheme.inset * 2

    static func allowed(_ widget: DashboardWidget, width: CGFloat) -> [Int] {
        let minimum: CGFloat = widget.isMetric ? 144 : 246
        return widget.widths.filter { span in
            span == 12 || cellWidth(span, width: width) >= minimum
        }
    }

    static func cellWidth(_ span: Int, width: CGFloat) -> CGFloat {
        max(0, (width + gap) * CGFloat(span) / 12 - gap)
    }

    static func resizedSpan(_ cell: Cell, translation: CGFloat, width: CGFloat) -> Int {
        let step = (width + gap) / 12
        let columns = CGFloat(cell.span) + (translation / step).rounded()
        let minimum = allowed(cell.id, width: width).first ?? 12
        return Int(min(12, max(CGFloat(minimum), columns)))
    }

    static func rows(_ widgets: [DashboardWidget], layout: DashboardLayout, width: CGFloat) -> [Row] {
        var rows = [Row]()
        var cells = [Cell]()
        var used = 0
        for widget in layout.visible(in: widgets) {
            let span = layout.span(widget, width: width)
            if used + span > 12 {
                rows.append(Row(cells: cells))
                used = 0
                cells = []
            }
            cells.append(Cell(id: widget, span: span, width: cellWidth(span, width: width)))
            used += span
        }
        if !cells.isEmpty { rows.append(Row(cells: cells)) }
        return rows
    }
}

/// Hit testing uses the original rows for the entire drag. A gap is an insertion
/// boundary in the visible order, before removing the dragged item.
struct DashboardPlacement {
    struct Tile: Identifiable {
        var id: DashboardWidget { cell.id }
        let cell: DashboardGrid.Cell
        let frame: CGRect
        let joinedLeft: Bool
        let joinedRight: Bool
    }

    struct Insertion: Equatable {
        let index: Int
        let marker: CGRect
    }

    let tiles: [Tile]
    let width: CGFloat
    let height: CGFloat
    private let bands: [CGRect]

    init(_ rows: [DashboardGrid.Row], width: CGFloat) {
        self.width = width
        var tiles = [Tile]()
        var bands = [CGRect]()
        var y: CGFloat = 0
        for row in rows {
            let joined = row.metricStrip
            let gaps = CGFloat(row.cells.count - 1) * DashboardGrid.gap
            let extra = joined ? gaps / CGFloat(row.cells.count) : 0
            let rowHeight = row.cells.map { row.height(for: $0) }.max() ?? 0
            bands.append(CGRect(x: 0, y: y, width: width, height: rowHeight))
            var x: CGFloat = 0
            for cell in row.cells {
                let frame = CGRect(x: x, y: y, width: cell.width + extra, height: row.height(for: cell))
                tiles.append(Tile(cell: cell, frame: frame,
                                  joinedLeft: joined && cell.id != row.cells.first?.id,
                                  joinedRight: joined && cell.id != row.cells.last?.id))
                x = frame.maxX + (joined ? 0 : DashboardGrid.gap)
            }
            y += rowHeight + DashboardGrid.gap
        }
        self.tiles = tiles
        self.bands = bands
        height = max(0, y - DashboardGrid.gap)
    }

    func insertion(at point: CGPoint, moving widget: DashboardWidget) -> Insertion? {
        let gap = DashboardGrid.gap
        guard let source = tiles.firstIndex(where: { $0.id == widget }),
              CGRect(x: 0, y: 0, width: width, height: height).insetBy(dx: -gap, dy: -2 * gap).contains(point)
        else { return nil }

        guard let band = bands.last(where: { $0.minY <= point.y }) ?? bands.first,
              let start = tiles.firstIndex(where: { $0.frame.minY == band.minY }) else { return nil }
        let end = tiles[start...].firstIndex { $0.frame.minY > band.minY } ?? tiles.count
        let index: Int
        let marker: CGRect
        let singleFullRow = end - start == 1 && tiles[start].cell.span == 12
        if point.y < 0 || point.y >= band.maxY || singleFullRow {
            let before = point.y < band.midY
            index = before ? start : end
            let line = before ? band.minY - gap / 2 : band.maxY + gap / 2
            marker = CGRect(x: 0, y: line, width: width, height: 0)
        } else {
            index = tiles[start..<end].firstIndex { point.x < $0.frame.midX } ?? end
            let line: CGFloat
            if index == end {
                line = tiles[end - 1].frame.maxX + gap / 2
            } else {
                line = tiles[index].frame.minX - (tiles[index].joinedLeft ? 0 : gap / 2)
            }
            marker = CGRect(x: line, y: band.minY, width: 0, height: band.height)
        }
        let destination = index > source ? index - 1 : index
        return destination == source ? nil : Insertion(index: destination, marker: marker)
    }
}
