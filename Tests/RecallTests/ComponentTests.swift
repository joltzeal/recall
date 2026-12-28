import AppKit
import SwiftUI
import Testing
@testable import RecallDesignSystem

private struct FocusForm: View {
    let target: Int
    @FocusState private var focused: Int?

    var body: some View {
        VStack {
            RecallTextField("名称", text: .constant("第一项")).focused($focused, equals: 1)
            RecallTextField("标签", text: .constant("第二项")).focused($focused, equals: 2)
        }
        .onChange(of: target, initial: true) { focused = target }
    }
}

@MainActor
struct ComponentTests {
    @Test func generatedTextRetractsAndTypesWholeCharacters() {
        let sequence = TextReplacement(from: "123", to: "456")
        let frames = (0...6).map { sequence.frame(at: (Double($0) + 0.1) * Motion.characterTime) }
        #expect(frames == ["123", "12", "1", "", "4", "45", "456"])
        let result = "👨‍👩‍👧‍👦中文"
        let first = TextReplacement(from: "", to: result)
        #expect(first.frame(at: 0).isEmpty)
        #expect(first.frame(at: Motion.characterTime * 1.1) == "👨‍👩‍👧‍👦")
        #expect(first.frame(at: first.duration) == result)
        let long = TextReplacement(from: String(repeating: "首", count: 500), to: String(repeating: "次", count: 500))
        #expect(long.duration == Motion.eraseTime + Motion.typeTime)
        let view = RecallGeneratedText(text: "", generated: false, loading: true)
            .frame(width: 210)
        let height = NSHostingView(rootView: view).fittingSize.height
        #expect(height == 3 * ControlMetrics.skeletonHeight + 2 * ControlMetrics.skeletonSpacing)
    }

    @Test func feedbackKeepsLayoutAndHonorsReducedMotion() {
        #expect(Motion.pressScale(pressed: false, reduceMotion: false) == 1)
        #expect(Motion.pressScale(pressed: true, reduceMotion: true) == 1)
        #expect(Motion.pressScale(pressed: true, reduceMotion: false) == 0.98)
        func size(expanded: Bool) -> CGSize {
            let view = VStack {
                DropdownButton(title: "筛选", presented: .constant(expanded))
                RecallSegmentedControl(title: "状态", selection: .constant(expanded ? 1 : 0),
                                       options: [(0, "全部"), (1, "已完成")])
                RecallCheckbox("置顶", isOn: .constant(expanded))
            }.frame(width: 280).recallAppearance()
            return NSHostingView(rootView: view).fittingSize
        }
        #expect(size(expanded: false) == size(expanded: true))
    }

    @Test func interactionSoundsAreQuietIndependentCopies() throws {
        for cue in RecallSound.allCases {
            let sound = try #require(cue.makeSound())
            #expect(sound !== NSSound(named: cue.rawValue))
            #expect(sound.duration > 0)
            #expect(sound.volume > 0 && sound.volume <= 0.2)
            #expect(!sound.isPlaying)
        }
    }

    @Test func repeatedToastsIgnoreOldDismissalsAndUndoOnlyOnce() {
        var undos = 0
        let first = RecallToast("已移到废纸篓") { undos += 1 }
        var visible: RecallToast? = first
        let current = Binding(get: { visible }, set: { visible = $0 })
        let replacement = RecallToast(first.message) {
            undos += 1
            visible = RecallToast("已恢复")
        }
        visible = replacement
        first.dismiss(from: current)
        first.dismiss(from: current, performingUndo: true)
        #expect(visible?.id == replacement.id)
        #expect(undos == 0)
        replacement.dismiss(from: current, performingUndo: true)
        replacement.dismiss(from: current, performingUndo: true)
        #expect(undos == 1)
        #expect(visible?.message == "已恢复")
        visible?.dismiss(from: current)
        #expect(visible == nil)
    }

    @Test func toastTimingRespectsActionsAndCancellation() async {
        let brief = RecallToast("已保存")
        let undo = RecallToast("已删除", undo: {})
        #expect(brief.duration.delay == .seconds(2))
        #expect(undo.duration.delay == .seconds(8))
        #expect(WebNotice(message: "已收藏", dismiss: {}).duration == brief.duration)
        #expect(WebNotice(message: "已关联", dismiss: {}, undo: {}).duration == undo.duration)
        #expect(WebNotice(message: "失败", open: {}, dismiss: {}, transient: true).duration == undo.duration)
        let suggestion = WebNotice(message: "关联？", open: {}, dismiss: {})
        #expect(suggestion.duration.delay == nil)
        var dismissed = false
        await suggestion.duration.expire { dismissed = true }
        let pending = Task { await brief.duration.expire { dismissed = true } }
        pending.cancel()
        await pending.value
        #expect(!dismissed)
    }

    @Test func mountedToastAndCollectionNoticeExpireTogether() async throws {
        _ = NSApplication.shared
        var visible: RecallToast? = RecallToast("已保存")
        let current = Binding(get: { visible }, set: { visible = $0 })
        var expired = false
        var snoozed = false
        let notice = WebNotice(message: "已收藏", dismiss: { snoozed = true }, expire: { expired = true })
        let host = NSHostingView(rootView: Color.clear.frame(width: 760, height: 540).recallToast(current, suggestion: notice).recallAppearance())
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let deadline = ContinuousClock.now + .seconds(8)
        while (visible != nil || !expired) && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(visible == nil)
        #expect(expired)
        #expect(!snoozed)
    }

    @Test func toastsFollowTheWindowBottomTrailingCorner() throws {
        _ = NSApplication.shared
        let message = RecallToast("已保存")
        for width: CGFloat in [760, 1280] {
            let view = Color.clear.frame(width: width, height: 540)
                .recallToast(.constant(message)).recallAppearance()
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            func alpha(_ right: CGFloat, _ bottom: CGFloat) throws -> CGFloat {
                let point = host.convert(NSPoint(x: width - right, y: bottom), from: nil)
                let area = CGRect(x: point.x, y: point.y, width: 4, height: 4)
                let image = try #require(host.bitmapImageRepForCachingDisplay(in: area))
                host.cacheDisplay(in: area, to: image)
                return try #require(image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)).alphaComponent
            }
            #expect(try alpha(48, 45) > 0.9)
            #expect(try alpha(16, 45) == 0)
            #expect(try alpha(48, 16) == 0)
            #expect(try alpha(width / 2, 45) == 0)
        }
    }

    @Test func toastOverlayPreservesTheHostSize() {
        let message = RecallToast(String(repeating: "这是一条较长的操作提示", count: 5), undo: {})
        for width: CGFloat in [320, 538, 980] {
            let host = NSHostingView(rootView: Color.clear.frame(width: width, height: 280)
                .recallToast(.constant(message)).recallAppearance())
            #expect(host.fittingSize == CGSize(width: width, height: 280))
        }
    }

    @Test func dropdownUsesTrailingEdgesAndAvoidsTheDockOnEitherDisplay() {
        let size = CGSize(width: 304, height: 282)
        for origin: CGFloat in [0, -1280] {
            let screen = CGRect(x: origin, y: 50, width: 1280, height: 750)
            let button = CGRect(x: origin + 700, y: 560, width: 65, height: 30)
            let frame = DropdownPlacement.frame(trigger: button, size: size, screen: screen)
            #expect(frame.maxX == button.maxX)
            #expect(frame.maxY == button.minY - ControlMetrics.dropdownGap)
            let corner = CGRect(x: origin + 4, y: 55, width: 65, height: 30)
            let flipped = DropdownPlacement.frame(trigger: corner, size: size, screen: screen)
            #expect(flipped.minX == screen.minX)
            #expect(flipped.minY == corner.maxY + ControlMetrics.dropdownGap)
            #expect(screen.contains(flipped))
        }
    }

    @Test func dateAndTimeKeepTheOtherComponentAndIncludeBoundaryDays() throws {
        let calendar = DateInput.calendar
        let initial = try #require(calendar.date(from: DateComponents(year: 2024, month: 1, day: 31, hour: 18, minute: 5)))
        let leap = try #require(calendar.date(from: DateComponents(year: 2024, month: 2, day: 29)))
        let changed = DateInput.day(leap, keepingTimeOf: initial)
        #expect(DateInput.label(changed, components: [.date, .hourAndMinute]) == "2024-02-29  18:05")
        let late = try #require(DateInput.time(changed, hour: 23, minute: 59))
        #expect(DateInput.label(late, components: .hourAndMinute) == "23:59")
        #expect(DateInput.label(late, components: .date) == "2024-02-29")
        #expect(RecallCalendar.Bounds.through(leap).allows(late))
        #expect(RecallCalendar.Bounds.from(late).allows(leap))
        #expect(!RecallCalendar.Bounds.from(late).allows(initial))
        #expect(!RecallCalendar.Bounds.through(initial).allows(leap))
    }

    @Test func stepperClampsPartialStepsAndCheckboxHasStableGeometry() {
        _ = NSApplication.shared
        let nearEnd = RecallStepper("数量", value: .constant(9), in: 0...10, step: 4)
        #expect(nearEnd.next(increasing: true) == 10)
        #expect(nearEnd.next(increasing: false) == 5)
        let width = RecallStepper("宽度", value: .constant(190.0), in: 182.0...382.0, step: 40)
        #expect(width.next(increasing: false) == 182)
        #expect(width.next(increasing: true) == 230)
        let checked = RecallCheckbox("选择", isOn: .constant(true), showsLabel: false)
        let unchecked = RecallCheckbox("选择", isOn: .constant(false), showsLabel: false)
        let size = NSHostingView(rootView: checked.recallAppearance()).fittingSize
        #expect(size.height == ControlMetrics.compactHeight)
        #expect(size == NSHostingView(rootView: unchecked.disabled(true).recallAppearance()).fittingSize)
    }

    @Test func formFocusCanMoveBetweenStyledFields() {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: FocusForm(target: 1))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 280, height: 120),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        // Drive AppKit focus transactions on the main run loop for this window.
        for (index, value) in [(1, "第一项"), (2, "第二项")] {
            host.rootView = FocusForm(target: index)
            let deadline = ContinuousClock.now + .seconds(1)
            repeat {
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            } while (window.firstResponder as? NSTextView)?.string != value && ContinuousClock.now < deadline
            #expect((window.firstResponder as? NSTextView)?.string == value)
        }
    }

    @Test func fieldSizesStayStableWhenDisabledOrInvalid() {
        _ = NSApplication.shared
        func size(_ control: some View) -> CGSize {
            NSHostingView(rootView: control.frame(width: 260).recallAppearance()).fittingSize
        }
        for density in [FieldSize.standard, .compact, .quick, .inline] {
            let field = RecallTextField("名称", text: .constant("中文输入"), size: density)
            let expected = CGSize(width: 260, height: density.height)
            #expect(size(field) == expected)
            #expect(size(field.disabled(true)) == expected)
        }
        let secure = RecallSecureField("密文", text: .constant(""))
        #expect(size(secure).height == ControlMetrics.fieldHeight)
        #expect(size(secure.disabled(true)) == size(secure))
        let search = RecallSearchField("搜索", text: .constant("查询"), size: .compact)
        #expect(size(search).height == ControlMetrics.toolbarHeight)
        #expect(size(search) == size(RecallSearchField("搜索", text: .constant(""), size: .compact, loading: true)))
        let invalid = RecallTextField("名称", text: .constant(""), error: "请填写名称")
        #expect(size(invalid).height > ControlMetrics.fieldHeight)
        #expect(size(invalid.disabled(true)) == size(invalid))
    }

    @Test func choicesUseStableValuesAndPreserveUnavailableSelections() {
        let options = [(value: 1, title: "同名"), (value: 2, title: "同名")]
        let choice = RecallSelect(title: "项目", selection: .constant(2), options: options)
        #expect(choice.current == "同名")
        let missing = RecallSelect(title: "项目", selection: .constant(9), options: options, placeholder: "已失效")
        #expect(missing.current == "已失效")
        #expect(missing.selection == 9)
        let optional = RecallSelect<Int?>(title: "项目", selection: .constant(nil), options: [(nil, "未归类")])
        #expect(optional.current == "未归类")
        let multiple = RecallMultiSelect(title: "项目", selection: .constant([1, 2]), options: options)
        #expect(multiple.summary == "同名、同名")
        let removed = RecallMultiSelect(title: "项目", selection: .constant([2]), options: [])
        #expect(removed.summary == L10n.text("不可用"))
        #expect(removed.selection == [2])
    }

    @Test func sharedCommandsKeepMenuLabelsShortcutsAndActions() throws {
        guard #available(macOS 14.4, *) else { return }
        _ = NSApplication.shared
        var performed = false
        let menu = NSHostingMenu(rootView: Group {
            RecallButton("导入") { performed = true }.keyboardShortcut("i")
            RecallButton("移到废纸篓", systemImage: "trash", role: .destructive) {}
            RecallSubmenu("更多") { RecallButton("导出") {} }
        })
        menu.update()
        #expect(menu.items.map(\.title) == ["导入", "移到废纸篓", "更多"])
        let first = try #require(menu.items.first)
        #expect(first.keyEquivalent == "i")
        #expect(first.keyEquivalentModifierMask.contains(.command))
        #expect(menu.items.last?.submenu != nil)
        menu.performActionForItem(at: 0)
        #expect(performed)
    }

    @Test func sharedChipAndChoiceFitTheCollectionAndDropdownRows() {
        _ = NSApplication.shared
        let chip = RecallTagChip(title: "设计", open: {}, removeTitle: "移除设计") {}
        let size = NSHostingView(rootView: chip.recallAppearance()).fittingSize
        #expect(size.height == ControlMetrics.compactHeight)
        #expect(size.width <= CollectionStrip.labelWidth("设计") + ControlMetrics.chipInset + ControlMetrics.chipRemoveWidth)
        for selected in [true, false] {
            let row = PopoverChoice(title: "测试", selected: selected, multiple: true) {}
            let host = NSHostingView(rootView: row.frame(width: 160).recallAppearance())
            #expect(host.fittingSize.height == ControlMetrics.toolbarHeight)
        }
    }

    @Test func sixWeekCalendarFitsTheCompactDashboard() throws {
        _ = NSApplication.shared
        let date = try #require(DateInput.calendar.date(from: DateComponents(year: 2026, month: 8, day: 1)))
        for lunar in [false, true] {
            let calendar = RecallCalendar(title: "日程", selection: .constant(date), showsLunarDates: lunar,
                                          onMonthChange: { _ in }) { day in
                (true, DateInput.label(day, components: .date))
            }
            let size = NSHostingView(rootView: calendar.padding(14).recallAppearance()).fittingSize
            #expect(size.height <= 292)
            #expect(size.width <= 246)
        }
    }

    @Test func menuTriggersMatchToolbarAndCompactControls() {
        _ = NSApplication.shared
        let options = [(value: 0, title: "收集箱"), (value: 1, title: "工作台")]
        func size(_ control: some View) -> CGSize {
            NSHostingView(rootView: control.recallAppearance()).fittingSize
        }
        let single = RecallSelect(title: "分类", selection: .constant(0), options: options)
        let compact = RecallSelect(title: "分类", selection: .constant(0), options: options, compact: true)
        let multiple = RecallMultiSelect(title: "分类", selection: .constant([0]), options: options)
        let menu = RecallMenu("更多") { RecallButton("导入") {} }
        let icon = RecallIconMenu(title: "更多") { RecallButton("导入") {} }
        #expect(size(single).height == ControlMetrics.toolbarHeight)
        #expect(size(multiple).height == size(single).height)
        #expect(size(menu).height == size(single).height)
        #expect(size(compact).height == ControlMetrics.height)
        #expect(size(icon) == CGSize(width: ControlMetrics.height, height: ControlMetrics.height))
        #expect(size(menu.disabled(true)) == size(menu))
    }

    @Test func searchNavigationResetsOnFilterAndStopsAtBothEnds() {
        let all = SearchChoices(term: "", values: [1, 2, 3])
        #expect(all.initialIndex(for: 2) == 1)
        #expect(all.initialIndex(for: 4) == 0)
        let filtered = SearchChoices(term: "同名", values: [1, 2])
        #expect(filtered.initialIndex(for: 2) == 0)
        #expect(filtered.move(from: 0, by: -1) == 0)
        #expect(filtered.move(from: 0, by: 1) == 1)
        #expect(filtered.move(from: 1, by: 1) == 1)
        #expect(filtered.move(from: 1, by: -1) == 0)
        #expect(SearchChoices<Int>(term: "无匹配", values: []).move(from: 1, by: 1) == 0)
    }

    @Test func markedTextBelongsToTheActiveEditor() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 280, height: 80),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let editor = NSTextView(frame: window.contentLayoutRect)
        window.contentView = editor
        defer { window.contentView = nil }
        #expect(window.makeFirstResponder(editor))
        #expect(!isComposingText(in: window))
        editor.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(isComposingText(in: window))
        editor.unmarkText()
        #expect(!isComposingText(in: window))
    }
}
