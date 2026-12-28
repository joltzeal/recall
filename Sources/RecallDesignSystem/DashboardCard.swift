import SwiftUI
import RecallContracts

struct DashboardData {
    let today: String
    let tasks, projects, notes, bookmarks: [WorkspaceRecord]
    let byDay: [String: [WorkspaceRecord]]
    let byProject: [UUID?: [WorkspaceRecord]]
    let projectNames: [UUID: String]
    let overdue, pending: [WorkspaceRecord]
    let stageCounts: [Stage: Int]
    let recentUpdates: [FeatureLayout: [Int]]

    @MainActor init(model: Workbench, now: Date = .now) {
        let groups = Dictionary(grouping: model.rows) { model.workspace[$0.id.feature]?.layout }
        let day = LocalDay.key(now)
        today = day
        projects = groups[.projects] ?? []
        notes = groups[.notes] ?? []
        bookmarks = groups[.bookmarks] ?? []
        tasks = groups[.tasks] ?? []
        byDay = Dictionary(grouping: tasks, by: \.day)
        byProject = Dictionary(grouping: tasks, by: \.projectID)
        projectNames = Dictionary(uniqueKeysWithValues: projects.map { ($0.id.key, $0.title) })
        overdue = tasks.filter { $0.dayGroup(on: day) == .overdue }
        pending = (byDay[day] ?? []).filter { $0.stage != .completed }
        stageCounts = tasks.reduce(into: [:]) { $0[$1.stage, default: 0] += 1 }
        let calendar = Calendar(identifier: .gregorian)
        let start = calendar.startOfDay(for: now)
        let earliest = calendar.date(byAdding: .day, value: -13, to: start) ?? start
        var activity = [FeatureLayout: [Int]]()
        for layout in [FeatureLayout.tasks, .projects, .notes, .bookmarks] {
            var counts = Array(repeating: 0, count: 14)
            for row in groups[layout] ?? [] {
                guard let date = row.updated, date >= earliest, date <= now,
                      let index = calendar.dateComponents([.day], from: earliest, to: date).day,
                      counts.indices.contains(index) else { continue }
                counts[index] += 1
            }
            activity[layout] = counts
        }
        recentUpdates = activity
    }
}

extension Workbench {
    func openDashboardMetric(_ widget: DashboardWidget) {
        if let target = widget.metricLayout, let feature = workspace.feature(target) {
            select(feature, grouped: false)
            if target == .projects { route.tab = .active }
        }
    }
}

// Extend only the scroll viewport toward the resize strip. Rows retain the header inset.
extension View {
    func dashboardScrollEdge(inset: CGFloat = DashboardTheme.inset) -> some View {
        let extra = inset - DashboardTheme.scrollInset
        return contentMargins(.trailing, extra, for: .scrollContent)
            .padding(.trailing, -extra)
    }
}

struct DashboardCard: View {
    let model: Workbench
    let data: DashboardData
    let widget: DashboardWidget
    let size: CGSize
    private var tall: Bool { size.height >= DashboardTheme.tallCardHeight }

    var body: some View {
        switch widget {
        case .dueCount:
            metric(.today, L10n.text("待处理"), data.overdue.count + data.pending.count, DashboardTheme.mint,
                   L10n.text("逾期 %@", "\(data.overdue.count)"), detailColor: data.overdue.isEmpty ? Palette.muted : Palette.warning)
        case .projectCount:
            metric(.projects, L10n.text("进行中项目"), data.projects.count(where: \.active), DashboardTheme.lilac,
                   L10n.text("共 %@ 个", "\(data.projects.count)"))
        case .noteCount:
            metric(.notes, L10n.text("笔记"), data.notes.count, DashboardTheme.amber, L10n.text("置顶 %@", "\(data.notes.count(where: \.pinned))"))
        case .bookmarkCount:
            metric(.bookmarks, L10n.text("收藏"), data.bookmarks.count, DashboardTheme.cyan,
                   L10n.text("未归类 %@", "\(data.bookmarks.count { $0.resourceProjects.isEmpty })"))
        case .pomodoro:
            DashboardPomodoro(model: model, today: data.today, size: size)
        case .timer:
            DashboardTimer(model: model, inline: size.height <= DashboardTheme.inlineTimerHeight)
        case .worldClock:
            DashboardClocks(tools: model.dashboardTools)
        case .countdown:
            DashboardCountdowns(tools: model.dashboardTools, today: data.today, tall: tall)
        case .habits:
            DashboardHabits(tools: model.dashboardTools, today: data.today, tall: tall)
        case .sticky:
            DashboardSticky(tools: model.dashboardTools)
        case .schedule:
            DashboardSchedule(model: model, data: data, width: size.width)
        case .progress:
            progress
        case .projects:
            library(.projects, data.projects, empty: L10n.text("新建项目"))
        case .notes:
            library(.notes, data.notes, empty: L10n.text("写笔记"))
        case .bookmarks:
            library(.bookmarks, data.bookmarks, empty: L10n.text("添加收藏"))
        case .plugin(let id):
            if let plugin = model.installedPlugins.first(where: { $0.id == id }) {
                if plugin.manifest.hostPlugin == .credentials {
                    RecallButton { model.openPlugin(plugin) } label: {
                        HStack {
                            DashboardHeading(symbol: "key", title: plugin.manifest.displayName)
                            Spacer()
                            Glyph("arrow.up.right", 13).foregroundStyle(Palette.muted)
                        }.padding(DashboardTheme.inset).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }.buttonStyle(FlatButton(.quiet)).recallHelp(L10n.text("打开插件"))
                } else {
                    pluginCard(plugin).id(plugin.revision)
                }
            }
        }
    }

    private func metric(_ layout: FeatureLayout, _ title: String, _ count: Int, _ color: ThemeColor,
                        _ detail: String, detailColor: ThemeColor = Palette.muted) -> some View {
        let updates = data.recentUpdates[layout == .today ? .tasks : layout] ?? []
        let total = updates.reduce(0, +)
        let activity = L10n.text("近 14 天更新 %@", "\(total)")
        return RecallButton {
            model.openDashboardMetric(widget)
        } label: {
            VStack(alignment: .leading, spacing: ControlMetrics.inset) {
                DashboardHeading(symbol: model.workspace.feature(layout)?.glyph ?? "LayoutDashboard",
                                 title: title, compact: true)
                    .foregroundStyle(Palette.secondary)
                HStack(alignment: .bottom, spacing: ControlMetrics.inset) {
                    VStack(alignment: .leading, spacing: ControlMetrics.labelSpacing) {
                        Text(count, format: .number).font(DashboardTheme.metricNumber)
                            .minimumScaleFactor(0.6)
                        Text(detail).font(ContentFont.caption).foregroundStyle(detailColor).recallHelp(detail)
                    }.layoutPriority(1)
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: ControlMetrics.inset) {
                        activityChart(updates, color: color)
                        ViewThatFits(in: .horizontal) {
                            Text(activity)
                            Text(L10n.text("近 14 天"))
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .font(ContentFont.small).foregroundStyle(Palette.muted)
                    }
                    .frame(maxWidth: DashboardTheme.chartSize.width, alignment: .trailing)
                    .recallHelp(L10n.text("%@ 条，按最后更新时间统计", "\(activity)"))
                    .accessibilityLabel(L10n.text("%@ 条", "\(activity)"))
                }.monospacedDigit()
            }
            .padding(.horizontal, DashboardTheme.inset).lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }.buttonStyle(FlatButton(.fitted))
    }

    private func activityChart(_ updates: [Int], color: ThemeColor) -> some View {
        let peak = max(1, updates.max() ?? 0)
        return Canvas { context, size in
            let step = size.width / CGFloat(max(1, updates.count))
            let bar = step * 0.64
            for (index, value) in updates.enumerated() {
                let level = CGFloat(value) / CGFloat(peak)
                let height = max(bar, size.height * level)
                let rect = CGRect(x: CGFloat(index) * step + (step - bar) / 2,
                                  y: size.height - height, width: bar, height: height)
                let tint = value == 0 ? color.opacity(0.22) : color.opacity(0.6 + 0.4 * level)
                context.fill(Path(roundedRect: rect, cornerRadius: bar / 2), with: .style(tint))
            }
        }
        .frame(height: DashboardTheme.chartSize.height)
    }

    private var progress: some View {
        let diameter = tall ? DashboardTheme.tallProgressDiameter : DashboardTheme.progressDiameter
        let total = data.tasks.count
        let ratio = Double(data.stageCounts[.completed, default: 0]) / Double(max(1, total))
        let due = data.overdue + data.pending
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                DashboardHeading(symbol: "chart.pie", title: L10n.text("任务进度"))
                Spacer()
                openButton(.tasks)
            }
            HStack(spacing: 18) {
                ZStack {
                    Circle().strokeBorder(Palette.action, lineWidth: 8)
                    Canvas { context, size in
                        var start = -90.0
                        let center = CGPoint(x: size.width / 2, y: size.height / 2)
                        for stage in Stage.allCases {
                            guard let count = data.stageCounts[stage] else { continue }
                            let end = start + 360 * Double(count) / Double(total)
                            let gap = total == count ? 0 : min(1.5, (end - start) / 4)
                            var segment = Path()
                            segment.addArc(center: center, radius: size.width / 2 - 4,
                                           startAngle: .degrees(start + gap), endAngle: .degrees(end - gap),
                                           clockwise: false)
                            context.stroke(segment, with: .style(stage.dashboardColor), lineWidth: 8)
                            start = end
                        }
                    }
                    Text(ratio, format: .percent.precision(.fractionLength(0)))
                        .font(tall ? ContentFont.display : ContentFont.panelTitle).monospacedDigit()
                }.frame(width: diameter, height: diameter).accessibilityLabel(L10n.text("完成率"))
                VStack(spacing: tall ? ControlMetrics.popoverInset : ControlMetrics.labelSpacing) {
                    ForEach(Stage.allCases, id: \.self) { stage in
                        tally(stage.localizedLabel, data.stageCounts[stage, default: 0], stage.dashboardColor)
                    }
                }
            }
            Palette.divider.frame(height: 1)
            HStack {
                Text(L10n.text("逾期与今日待办")).font(ContentFont.heading)
                Spacer()
                IconButton("Plus", L10n.text("添加今日待办"), size: 14, box: .compact) { model.create(.tasks) }
            }
            if due.isEmpty {
                Text(L10n.text("暂无到期待办")).font(ContentFont.caption).foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(due) { task in
                            HStack(spacing: 4) {
                                TaskStageButton(model: model, task: task)
                                RecallButton { model.open(task) } label: {
                                    HStack {
                                        Text(task.title).lineLimit(1)
                                        Spacer(minLength: 0)
                                        if task.day < data.today {
                                            Text(task.day.suffix(5)).font(ContentFont.caption)
                                                .foregroundStyle(Palette.warning).fixedSize().recallHelp(task.day)
                                        }
                                    }.frame(height: 28)
                                }.buttonStyle(FlatButton(.row)).recallHelp(task.title)
                            }
                        }
                    }
                }
                .dashboardScrollEdge()
            }
        }.padding(DashboardTheme.inset)
    }

    private func tally(_ label: String, _ count: Int, _ color: ThemeColor) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(label).foregroundStyle(Palette.secondary)
            Spacer(minLength: 2)
            Text(count, format: .number).monospacedDigit()
        }.font(ContentFont.caption).lineLimit(1)
    }

    private func openButton(_ layout: FeatureLayout) -> some View {
        IconButton("arrow.up.right", L10n.text("查看全部") + (model.workspace.feature(layout)?.label ?? ""),
                   size: 13, box: .compact) {
            if let feature = model.workspace.feature(layout) { model.select(feature, grouped: false) }
        }
    }

    private func library(_ layout: FeatureLayout, _ rows: [WorkspaceRecord], empty: String) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                DashboardHeading(symbol: model.workspace.feature(layout)?.glyph ?? "FileText",
                                 title: widget.title(plugins: model.installedPlugins))
                Text(rows.count, format: .number).font(ContentFont.caption).foregroundStyle(Palette.muted)
                Spacer(minLength: 0)
                IconButton("Plus", empty, size: 14, box: .compact) { model.create(layout) }
                openButton(layout)
            }.padding(.horizontal, 5)
            Palette.divider.frame(height: 1)
            if rows.isEmpty {
                AddAction(title: empty) { model.create(layout) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { row in
                            RecallButton { model.open(row) } label: {
                                record(row, layout: layout)
                            }.buttonStyle(FlatButton(.row)).recallHelp(row.title)
                                .recallContextMenu {
                                    RecallButton(L10n.text("编辑")) { model.edit(row) }
                                    if layout == .projects || layout == .notes {
                                        RecallButton(row.pinned ? L10n.text("取消置顶") : L10n.text("置顶")) { model.toggle(row, key: "pinned") }
                                    }
                                    if layout == .notes {
                                        RecallButton(L10n.text("转为待办…")) { model.proposeTask(row.title, project: row.projectID) }
                                    }
                                    MoveToTrashButton(model: model, row: row)
                                }
                        }
                    }
                }
                .dashboardScrollEdge(inset: ControlMetrics.popoverInset)
            }
        }.padding(ControlMetrics.popoverInset)
    }

    private func record(_ row: WorkspaceRecord, layout: FeatureLayout) -> some View {
        HStack(spacing: 10) {
            if layout == .projects {
                Glyph.mark(row.glyph, 17)
            } else if layout == .bookmarks {
                Glyph.mark(row.collectionKind.symbol, 15)
            } else {
                Glyph(row.pinned ? "pin.fill" : "FileText", 15)
                    .foregroundStyle(row.pinned ? Palette.gold : Palette.icon)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(layout == .bookmarks ? row.displayCollectionTitle : row.title)
                Group {
                    if layout == .projects {
                        let tasks = data.byProject[row.id.key] ?? []
                        Text(tasks.isEmpty ? row.projectStage.localizedLabel :
                            L10n.text("%@ · %@ / %@ 已完成", "\(row.projectStage.localizedLabel)", "\(tasks.count { $0.stage == .completed })", "\(tasks.count)"))
                    } else if layout == .bookmarks {
                        Text(row.collectionCaption == row.displayCollectionTitle ? row.collectionKind.label : row.collectionCaption)
                    } else {
                        Text(row.subtitle.isEmpty ? L10n.text("笔记") : row.subtitle)
                    }
                }.foregroundStyle(Palette.muted).font(ContentFont.caption)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if layout == .projects {
                ProjectStageMark(stage: row.projectStage)
            } else if let updated = row.updated {
                Text(updated, format: .relative(presentation: .named))
                    .font(ContentFont.small).foregroundStyle(Palette.muted).fixedSize()
            }
        }.lineLimit(1).padding(.horizontal, 6).frame(height: 54)
    }

    private func pluginCard(_ plugin: InstalledPlugin) -> some View {
        VStack(spacing: 10) {
            HStack {
                DashboardHeading(symbol: "puzzlepiece.extension", title: plugin.manifest.displayName)
                    .recallHelp(plugin.manifest.displayName)
                Spacer()
                IconButton("arrow.up.right", L10n.text("打开插件"), size: 13, box: .compact) { model.openPlugin(plugin) }
            }
            Palette.divider.frame(height: 1)
            if plugin.manifest.hostPlugin == .sites, let service = model.sites {
                DashboardSites(model: model, service: service)
            } else if plugin.id == "dev.ameno.nexus-vault", let host = model.workspace.externalPlugins {
                DashboardVaults(model: model, plugin: plugin, host: host)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(plugin.manifest.pages) { page in
                            RecallButton {
                                model.openPlugin(plugin, action: PluginAction(page.id))
                            } label: {
                                HStack {
                                    Text(page.title).lineLimit(1)
                                    Spacer()
                                    Glyph("ChevronRight", 12).foregroundStyle(Palette.muted)
                                }
                            }.buttonStyle(FlatButton()).recallHelp(page.title)
                        }
                    }
                }.dashboardScrollEdge()
            }
        }.padding(DashboardTheme.inset)
    }
}

extension Stage {
    var dashboardColor: ThemeColor {
        switch self {
        case .waiting: Palette.focus
        case .review: Palette.tones[0]
        case .active: Palette.gold
        case .completed: Palette.tones[2]
        }
    }
}
