import AppKit
import SwiftUI
import Testing
import UserNotifications
import RecallContracts
import RecallComposition
@testable import RecallDesignSystem
@testable import RecallShell

@Test @MainActor func countdownRegistersOneAudibleNotificationAndCancelsFallback() async throws {
    let now = Date.now
    let request = CountdownNotifications.request(deadline: now.addingTimeInterval(45), now: now)
    #expect(request.identifier == CountdownNotifications.identifier)
    #expect(request.content.sound != nil)
    let trigger = try #require(request.trigger as? UNTimeIntervalNotificationTrigger)
    #expect(!trigger.repeats && trigger.timeInterval == 45)
    #expect(CountdownNotifications.request(deadline: now, now: now).trigger == nil)
    // SwiftPM runs outside an app bundle and takes the local audio path.
    let scheduler = CountdownNotifications()
    var cues = [String]()
    scheduler.schedule(.now.addingTimeInterval(0.1)) { cues.append("已暂停") }
    await Task.yield()
    scheduler.schedule(nil) { cues.append("取消") }
    scheduler.schedule(.now.addingTimeInterval(0.05)) { cues.append("已完成") }
    for _ in 0..<100 where cues.isEmpty {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(cues == ["已完成"])
}

@Test @MainActor func collectionMessagesStayInsideTheWindowAndReplaceExpiredNotices() throws {
    _ = NSApplication.shared
    let notices = WebNotices()
    let windows = Set(NSApp.windows.map(ObjectIdentifier.init))
    notices.message("后台提示")
    notices.setVisible(true)
    #expect(notices.current == nil)
    notices.message("已收藏")
    let first = try #require(notices.current)
    notices.message("已收藏")
    let second = try #require(notices.current)
    #expect(first.id != second.id)
    notices.setVisible(false)
    notices.setVisible(true)
    #expect(notices.current == nil)
    #expect(Set(NSApp.windows.map(ObjectIdentifier.init)) == windows)
}

@Test @MainActor func soundFeedbackRequiresOptInAndSuccessfulChanges() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    var cues = [RecallSound]()
    let model = Workbench(workspace, defaults: defaults, playSound: { cues.append($0) })
    let tasks = try #require(workspace.feature(.tasks))
    let first = try await workspace.save(tasks.draft(text: "整理资料"))
    let second = try await workspace.save(tasks.draft(text: "归档资料"))

    func complete(_ task: WorkspaceRecord) async throws {
        model.commit(task.changingStage(to: .completed), previousStage: task.stage)
        while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    }

    try await complete(first)
    #expect(cues.isEmpty)
    defaults.set(true, forKey: WorkspacePreferences.soundsKey)
    try await complete(first)
    #expect(model.error != nil && cues.isEmpty)
    try await complete(second)
    #expect(cues == [.completion])
    let completed = try #require(try await workspace.list(tasks.id, query: "").first { $0.id == second.id })
    try await complete(completed)
    #expect(cues == [.completion])
    let latest = try #require(try await workspace.list(tasks.id, query: "").first { $0.id == second.id })
    let entries = try await workspace.moveToTrash([latest])
    try await model.restore(entries)
    await #expect(throws: WorkspaceError.conflict) { try await model.restore(entries) }
    #expect(cues == [.completion, .recovery])
}

@Test @MainActor func addActionKeepsItsOwnInsets() {
    _ = NSApplication.shared
    let label = HStack(spacing: 6) { Glyph("Plus"); Text("添加待办") }
    let labelSize = NSHostingView(rootView: label.font(.system(size: 13))).fittingSize
    let action = AddAction(title: "添加待办", action: {}).font(.system(size: 13))
    let size = NSHostingView(rootView: action).fittingSize
    #expect(abs(size.width - labelSize.width - 16) <= 1)
    #expect(size.height == 28)
    #expect(NSHostingView(rootView: action.disabled(true)).fittingSize == size)
    for selected in [true, false] {
        let button = Button {} label: { label }.buttonStyle(FlatButton(selected: selected))
        #expect(NSHostingView(rootView: button.font(.system(size: 13))).fittingSize == size)
    }
}

@MainActor private func descendants<T: NSView>(_ view: NSView, of type: T.Type) -> [T] {
    var result = [T]()
    if let match = view as? T { result.append(match) }
    for child in view.subviews { result += descendants(child, of: type) }
    return result
}

@MainActor private func settleScrolling(in host: NSView) async throws {
    host.layoutSubtreeIfNeeded()
    // The first queue turn can precede SwiftUI's next layout transaction.
    // Drain actual installation work independently of the scroller assertions.
    let anchor = try #require(descendants(host, of: ScrollStyle.Anchor.self).first)
    // Other windows may occupy the main actor for seconds between two passes.
    // Bound the number of actual layout passes and drain ScrollStyle's main-queue callback.
    try await Task.sleep(for: .milliseconds(10))
    for _ in 0..<16 {
        try Task.checkCancellation()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        host.layoutSubtreeIfNeeded()
        CATransaction.flush()
        if !anchor.updateScheduled { break }
    }
    #expect(!anchor.updateScheduled)
}

@Test @MainActor func nestedScrollingKeepsFullContentWidth() async throws {
    _ = NSApplication.shared
    let root = ScrollView {
        VStack {
            ScrollView(.horizontal) { Color.clear.frame(width: 1200, height: 40) }
            TextEditor(text: .constant(String(repeating: "中文正文\n", count: 80))).frame(height: 100)
            Color.clear.frame(height: 900)
        }
    }.frame(width: 400, height: 300).recallAppearance()
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settleScrolling(in: host)
    let views = descendants(host, of: NSScrollView.self)
    #expect(views.count >= 3)
    #expect(views.filter(\.hasVerticalScroller).count >= 2)
    #expect(views.filter(\.hasHorizontalScroller).count >= 1)
    for view in views where view.hasVerticalScroller || view.hasHorizontalScroller {
        #expect(view.scrollerStyle == .overlay)
        #expect(view.contentSize == view.bounds.size)
    }
}

@MainActor private func waitForCollectionDrop(_ model: Workbench) async throws {
    // Bound actual turns on the main actor. Other windows can occupy it during a save.
    for _ in 0..<200 {
        if !model.busy { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!model.busy)
}

@Test(arguments: CollectionLayout.allCases, [false, true])
@MainActor func collectionDraggingBetweenCardsOrganizesFolder(_ layout: CollectionLayout, existing: Bool) async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [])
    let model = Workbench(workspace)
    model.select(try #require(workspace.feature(.bookmarks)), grouped: false)
    let first = try await workspace.save(workspace.collectionDraft(.text("茶杯")))
    let second = try await workspace.save(workspace.collectionDraft(.text("茶盘")))
    let folder = existing ? "茶具" : L10n.text("新建文件夹")
    let destination = existing ? try await workspace.organizeCollection(CollectionChange.folder(folder).drafts([second])) : [second]
    model.rows = [first] + destination
    let groups = CollectionGroup.make(model.rows, all: model.rows, browsing: "")
    var frames = [RecordID: CGRect]()
    let grid = CollectionGrid(model: model, groups: groups, layout: layout, inset: 18)
        .transaction { $0.disablesAnimations = true }
        .onPreferenceChange(CollectionCardFrames.self) { frames = $0 }
        .collectionDrop(.constant(false)) { _ in Issue.record("卡片拖动触发了外部导入"); return false }
    let host = NSHostingView(rootView: grid.recallAppearance())
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 758, height: 540),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settleScrolling(in: host)
    let scroll = try #require(descendants(host, of: NSScrollView.self).first)
    let document = try #require(scroll.documentView)
    func position(_ id: RecordID) throws -> NSPoint {
        let frame = try #require(frames[id])
        return document.convert(NSPoint(x: frame.midX, y: frame.minY + 22), to: nil)
    }
    let start = try position(first.id)
    let end = try position(second.id)
    let container = try #require(host.superview)
    let hit = try #require(host.hitTest(container.convert(start, from: nil)))
    let surface = try #require(hit as? RecallDragArea.Surface)
    func send(_ type: NSEvent.EventType, at point: NSPoint) throws {
        let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        switch type {
        case .leftMouseDown: surface.mouseDown(with: event)
        case .leftMouseDragged: surface.mouseDragged(with: event)
        case .leftMouseUp: surface.mouseUp(with: event)
        default: break
        }
    }
    // Drag into empty space, where changing only the source opacity or
    // highlighting a drop target cannot produce a card under the pointer.
    let empty = NSPoint(x: start.x, y: 104)
    func pixelUnderPointer() throws -> NSColor? {
        host.layoutSubtreeIfNeeded()
        let point = host.convert(empty, from: nil)
        let area = CGRect(x: point.x, y: point.y, width: 4, height: 4)
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: area))
        host.cacheDisplay(in: area, to: image)
        return image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)
    }
    let background = try pixelUnderPointer()
    try send(.leftMouseDown, at: start)
    try send(.leftMouseDragged, at: empty)
    try await settleScrolling(in: host)
    #expect(try pixelUnderPointer() != background)
    try send(.leftMouseDragged, at: end)
    surface.cancelOperation(nil)
    try send(.leftMouseUp, at: end)
    #expect(!model.busy && model.collectionUndo.isEmpty)
    try send(.leftMouseDown, at: start)
    try send(.leftMouseDragged, at: NSPoint(x: start.x + 10, y: start.y))
    try send(.leftMouseDragged, at: end)
    host.layoutSubtreeIfNeeded()
    #expect(!model.busy)
    try send(.leftMouseUp, at: end)
    try await waitForCollectionDrop(model)
    let saved = try await workspace.list("bookmarks", query: "")
    #expect(saved.count == 2 && saved.allSatisfy { $0.value("collectionFolder") == folder })
}

@Test @MainActor func collectionDropsOnTwoFoldersAfterTheirCoversChange() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [])
    let model = Workbench(workspace)
    model.select(try #require(workspace.feature(.bookmarks)), grouped: false)
    var cards = [WorkspaceRecord]()
    for (order, text) in ["茶具", "咖啡", "茶杯", "滤纸", "茶壶"].enumerated() {
        var draft = try await workspace.collectionDraft(.text(text))
        draft.values["batchDate"] = String(order + 10)
        if order < 2 { draft.values["collectionFolder"] = text }
        cards.append(try await workspace.save(draft))
    }
    model.rows = cards
    var frames = CollectionCardFrames.Value()
    let metrics = Metrics(size: CGSize(width: 1280, height: 800))
    let host = NSHostingView(rootView: CollectionLibrary(model: model, metrics: metrics)
        .onPreferenceChange(CollectionCardFrames.self) { frames = $0 }.recallAppearance())
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 740),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    for (source, folder) in [(2, "茶具"), (3, "咖啡"), (4, "茶具")] {
        try await settleScrolling(in: host)
        let scroll = try #require(descendants(host, of: NSScrollView.self).first)
        let document = try #require(scroll.documentView)
        let container = try #require(host.superview)
        let card = try #require(frames[cards[source].id])
        let tile = try #require(model.rows.filter { $0.filingPath == folder }.compactMap { frames[$0.id] }.first)
        let start = document.convert(CGPoint(x: card.midX, y: card.minY + 21), to: nil)
        let end = document.convert(CGPoint(x: tile.midX, y: tile.midY), to: nil)
        let area = try #require(host.hitTest(container.convert(start, from: nil)) as? RecallDragArea.Surface)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        area.mouseDown(with: try event(.leftMouseDown, start))
        area.mouseDragged(with: try event(.leftMouseDragged, end))
        area.mouseUp(with: try event(.leftMouseUp, end))
        try await waitForCollectionDrop(model)
        #expect(model.rows.first { $0.id == cards[source].id }?.filingPath == folder)
    }
}

@Test @MainActor func collectionLibrarySeparatesFoldersFromSingleCardsAndStacks() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [])
    let model = Workbench(workspace)
    model.select(try #require(workspace.feature(.bookmarks)), grouped: false)
    func bookmark(_ title: String, folder: String? = nil, order: Int? = nil) -> WorkspaceRecord {
        var values = ["collectionKind": "text", "body": title]
        values["collectionFolder"] = folder
        if let order {
            values["stackID"] = "茶具"
            values["stackOrder"] = String(order)
        }
        return WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: title, subtitle: "", values: values)
    }
    let single = bookmark("桌布")
    let stack = bookmark("茶杯", order: 0)
    let member = bookmark("茶盘", order: 1)
    let direct = bookmark("相机", folder: "摄影")
    let nested = bookmark("取景", folder: "摄影/构图")
    model.rows = [single, stack, member, direct, nested]
    let metrics = Metrics(size: CGSize(width: 1180, height: 800))
    var frames = CollectionCardFrames.Value()
    let library = CollectionLibrary(model: model, metrics: metrics)
        .transaction { $0.disablesAnimations = true }
        .onPreferenceChange(CollectionCardFrames.self) { frames = $0 }
        .recallAppearance()
    let host = NSHostingView(rootView: library)
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: metrics.mainWidth, height: 740),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settleScrolling(in: host)
    let folder = try #require(frames[direct.id] ?? frames[nested.id])
    let card = try #require(frames[single.id])
    let stackCard = try #require(frames[stack.id])
    #expect(frames.count == 3)
    #expect(folder.maxY < min(card.minY, stackCard.minY))

    model.route.collectionFilters.folder = "摄影"
    try await settleScrolling(in: host)
    let subfolder = try #require(frames[nested.id])
    let inside = try #require(frames[direct.id])
    #expect(frames.count == 2 && subfolder.maxY < inside.minY)

    model.route.collectionFilters.folder = ""
    try await settleScrolling(in: host)
    #expect(Set(frames.keys) == [single.id, stack.id])
}

@Test @MainActor func collectionScrollThumbReceivesMouseDrags() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [])
    let model = Workbench(workspace)
    model.select(try #require(workspace.feature(.bookmarks)), grouped: false)
    let rows = (1...20).map { index in
        WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "收藏 \(index)", subtitle: "",
                        values: ["collectionKind": "text"])
    }
    model.rows = rows
    let grid = CollectionGrid(model: model, groups: CollectionGroup.make(rows, all: rows), layout: .list, inset: 18)
    let host = NSHostingView(rootView: grid.recallAppearance())
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 360),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settleScrolling(in: host)
    let scroll = try #require(descendants(host, of: NSScrollView.self).first)
    let bar = try #require(scroll.verticalScroller)
    let knob = bar.rect(for: .knob)
    let start = bar.convert(NSPoint(x: knob.midX, y: knob.midY), to: nil)
    let container = try #require(host.superview)
    #expect(host.hitTest(container.convert(start, from: nil)) === bar)
    #expect(bar.testPart(start) == .knob)
    #expect(bar.isEnabled && bar.target != nil && bar.action != nil)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 500))
    scroll.reflectScrolledClipView(scroll.contentView)
    try await settleScrolling(in: host)
    let moved = bar.rect(for: .knob)
    #expect(moved.midY > knob.midY)
    let point = bar.convert(NSPoint(x: moved.midX, y: moved.midY), to: container)
    #expect(host.hitTest(point) === bar)
}

@Test(arguments: CollectionLayout.allCases)
@MainActor func collectionGridAddsPagesOnlyAtTheBottomAndResetsOnFilter(_ layout: CollectionLayout) async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [])
    let model = Workbench(workspace)
    model.select(try #require(workspace.feature(.bookmarks)), grouped: false)
    let rows = (0..<(CollectionGrid.pageSize * 2 + 6)).map { index in
        WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "文档 \(index)", subtitle: "",
                        values: ["collectionKind": "text", "rating": "5"])
    }
    model.rows = rows
    let groups = CollectionGroup.make(rows, all: rows)
    let grid = CollectionGrid(model: model, groups: groups, layout: layout, inset: 18)
    let host = NSHostingView(rootView: grid.recallAppearance())
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 758, height: 360),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settleScrolling(in: host)
    let scroll = try #require(descendants(host, of: NSScrollView.self).first)
    let document = try #require(scroll.documentView)
    let initial = document.frame.height
    func scrollToBottom() async throws {
        let bottom = document.frame.height - scroll.contentSize.height
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settleScrolling(in: host)
        try await settleScrolling(in: host)
    }
    try await scrollToBottom()
    let second = document.frame.height
    #expect(second > initial * 1.8 && second < initial * 2.1)
    #expect(scroll.contentView.bounds.minY > initial / 2)
    try await scrollToBottom()
    let last = document.frame.height
    #expect(last > second && last < second * 1.25)
    try await scrollToBottom()
    #expect(abs(document.frame.height - last) < 2)
    model.route.collectionFilters.rating = 4
    try await settleScrolling(in: host)
    try await settleScrolling(in: host)
    let reset = try #require(descendants(host, of: NSScrollView.self).first)
    #expect(abs((reset.documentView?.frame.height ?? 0) - initial) < 2)
    #expect(reset.contentView.bounds.minY == 0)

    let target = rows[CollectionGrid.pageSize + 4].id
    model.route.scroll = target
    var restoredFrame: CGRect?
    let returned = NSHostingView(rootView: grid
        .onPreferenceChange(CollectionCardFrames.self) { restoredFrame = $0[target] }
        .recallAppearance())
    returned.sizingOptions = []
    window.contentView = returned
    try await settleScrolling(in: returned)
    try await settleScrolling(in: returned)
    let restored = try #require(descendants(returned, of: NSScrollView.self).first)
    #expect(restored.contentView.bounds.minY > initial)
    let frame = try #require(restoredFrame)
    #expect(restored.contentView.bounds.intersects(frame))
}

@Test @MainActor func textAreaScrollsWithoutTracks() async throws {
    _ = NSApplication.shared
    let text = String(repeating: "中文正文\n", count: 80)
    let root = VStack {
        RecallTextArea(title: "正文", text: .constant(text)).frame(height: 90)
        RecallTextField("输入", text: .constant(text), axis: .vertical).lineLimit(2...3)
    }.frame(width: 320).recallAppearance()
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settleScrolling(in: host)
    let scrolls = descendants(host, of: NSScrollView.self)
    #expect(!scrolls.isEmpty)
    for scroll in scrolls {
        let document = try #require(scroll.documentView)
        #expect(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller)
        #expect(document.frame.height > scroll.contentSize.height)
        document.scrollToEndOfDocument(nil)
        #expect(scroll.documentVisibleRect.minY > 0)
    }
}

@Test(arguments: [760, 1440], [false, true])
@MainActor func assistantScrollbarStaysOutsideTheMessageColumn(_ width: Int, jump: Bool) async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble([], file: nil, embedding: nil)
    let desk = AssistantDesk(workspace: workspace, service: try #require(workspace.assistant))
    desk.history = (0..<8).map { index in
        var run = BotRun(job: desk.selected, text: "清理系统盘垃圾 \(index)")
        run.status = .question
        run.result = """
            **统计结果**

            | 类别 | 项目 | 文件 | 来源 | 位置 | 内容 |
            | --- | --- | --- | --- | --- | --- |
            | 缓存 | \(String(repeating: "项目", count: 30)) | 图片 | 笔记 | \(String(repeating: "目录", count: 30)) | \(String(repeating: "文件", count: 30)) |

            ```text
            \(String(repeating: "日志", count: 80))
            ```
            """
        return run
    }
    if jump { desk.focusRun = desk.history[4].id }
    let metrics = Metrics(size: CGSize(width: width, height: 540))
    let size = CGSize(width: metrics.mainWidth, height: metrics.size.height)
    let root = AssistantView(desk: desk, metrics: metrics, open: { _ in }, refresh: {})
        .frame(width: size.width, height: size.height).recallAppearance()
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settleScrolling(in: host)
    let scroll = try #require(descendants(host, of: NSScrollView.self).first { $0.hasVerticalScroller })
    let bar = try #require(scroll.verticalScroller)
    let track = bar.convert(bar.bounds, to: host)
    #expect(abs(scroll.convert(scroll.bounds, to: host).maxX - size.width) < 1)
    let deadline = ContinuousClock.now + .seconds(3)
    while !descendants(scroll, of: NSTextView.self).contains(where: { $0.string.contains("统计结果") }),
          ContinuousClock.now < deadline {
        try await settleScrolling(in: host)
    }
    let paragraph = try #require(descendants(scroll, of: NSTextView.self).first { $0.string.contains("统计结果") })
    let body = paragraph.convert(paragraph.bounds, to: host)
    #expect(abs(body.minX - metrics.conversationInset) < 1)
    let columnRight = size.width - metrics.conversationInset
    #expect(columnRight - body.minX <= AssistantTheme.conversationWidth + 1)
    #expect(body.maxX <= columnRight + 1 && columnRight <= track.minX)
    let horizontal = descendants(scroll, of: NSScrollView.self).filter { $0.hasHorizontalScroller }
    try #require(!horizontal.isEmpty)
    for block in horizontal {
        let frame = block.convert(block.bounds, to: host)
        #expect(abs(frame.midX - size.width / 2) < 1)
        #expect(frame.minX >= body.minX - 1 && frame.maxX <= columnRight + 1)
    }
}

@Test @MainActor func assistantStreamingMarkdownRendersOnlyTheLatestSnapshot() async throws {
    _ = NSApplication.shared
    let size = CGSize(width: 540, height: 300)
    func reply(_ text: String, streaming: Bool) -> some View {
        RecallAIResponse(text: text, streaming: streaming)
            .frame(width: size.width, height: size.height).recallAppearance()
    }
    let host = NSHostingView(rootView: reply("**正在生", streaming: true))
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }

    func waitForText(_ text: String) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            try await settleScrolling(in: host)
            if descendants(host, of: NSTextView.self).contains(where: { $0.string == text }) { return }
        } while ContinuousClock.now < deadline
        Issue.record("Expected the rendered Markdown paragraph to update")
    }
    try await waitForText("正在生")
    host.rootView = reply(String(repeating: "中间内容\n\n", count: 200), streaming: true)
    host.layoutSubtreeIfNeeded()
    host.rootView = reply("**最终结果**", streaming: false)
    try await waitForText("最终结果")
    try await settleScrolling(in: host)
    #expect(descendants(host, of: NSTextView.self).map(\.string) == ["最终结果"])
}

@Test @MainActor func markdownRemoteImagesLoadInNotesAndAssistant() async throws {
    _ = NSApplication.shared
    // Both renderers own their URLSession. Seed the HTTP cache before creating either view.
    let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 120,
                                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                              colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    let url = try #require(URL(string: "https://markdown-image.invalid/\(UUID()).png"))
    let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "image/png", "Cache-Control": "max-age=600"]))
    let request = URLRequest(url: url)
    URLCache.shared.storeCachedResponse(CachedURLResponse(response: response, data: data, storagePolicy: .allowedInMemoryOnly),
                                        for: request)
    defer { URLCache.shared.removeCachedResponse(for: request) }
    let files = NoteFiles(record: RecordID("notes"), archive: nil)
    let source = "![插图](\(url.absoluteString))"
    let size = CGSize(width: 300, height: 640)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    defer { window.contentView = nil }

    func check(_ view: some View, expectedHeight: CGFloat) async throws {
        let host = NSHostingView(rootView: view.frame(width: size.width).fixedSize(horizontal: false, vertical: true)
            .recallAppearance())
        window.contentView = host
        let deadline = ContinuousClock.now + .seconds(3)
        repeat {
            try await settleScrolling(in: host)
            if abs(host.fittingSize.height - expectedHeight) < 15 { return }
        } while ContinuousClock.now < deadline
        Issue.record("Rendered image height \(host.fittingSize.height), expected \(expectedHeight)")
    }
    try await check(NoteMarkdownPreview(document: NoteMarkdown(source), files: files), expectedHeight: 120)
    try await check(RecallAIResponse(text: source), expectedHeight: size.width)
}

@Test @MainActor func dashboardScrollbarClearsTheResizeHandle() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var layout = DashboardLayout()
    layout.hidden = Set(DashboardWidget.builtins).subtracting([.worldClock])
    layout.resize(.worldClock, to: 6)
    defaults.set(try JSONEncoder().encode(layout), forKey: DashboardLayout.preference)
    let model = Workbench(try Composition.assemble(Composition.builtins, file: nil), defaults: defaults)
    model.dashboardTools.addCity("Europe/Paris")
    model.dashboardTools.addCity("Asia/Seoul")
    let size = CGSize(width: 800, height: 540)
    let view = DashboardView(model: model, metrics: Metrics(size: size), quickEntry: EmptyView())
        .frame(width: size.width, height: size.height).defaultAppStorage(defaults).recallAppearance()
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settleScrolling(in: host)
    let handle = try #require(descendants(host, of: RecallDragArea.Surface.self).first { $0.mode == .resize })
    let clock = try #require(descendants(host, of: NSScrollView.self).first { $0.hasVerticalScroller })
    let bar = try #require(clock.verticalScroller)
    let thumb = bar.convert(bar.rect(for: .knob), to: handle)
    #expect(thumb.midX < 0 && thumb.midX > -DashboardTheme.inset)
    #expect(abs(handle.bounds.maxX - clock.convert(clock.bounds, to: handle).maxX - DashboardTheme.scrollInset) < 1)
}

@Test @MainActor func dashboardStickyScrollsInsideTheCardWithoutTracks() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let tools = DashboardTools(defaults: defaults)
    tools.writeNote(try #require(tools.notes.first?.id), text: String(repeating: "便利贴正文\n", count: 80))
    let root = ScrollView {
        DashboardSticky(tools: tools).frame(height: 240)
        Color.clear.frame(height: 600)
    }.frame(width: 320, height: 340).recallAppearance()
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 340),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settleScrolling(in: host)
    let scrolls = descendants(host, of: NSScrollView.self)
    let note = try #require(scrolls.first { $0.documentView is NSTextView })
    let board = try #require(scrolls.first { $0 !== note })
    #expect(board.hasVerticalScroller && !note.hasVerticalScroller && !note.hasHorizontalScroller)
    let editor = try #require(note.documentView as? PlainNoteView)
    let width = note.bounds.width
    for input in ["输入", "\n", "新的长行", "🙂"] {
        editor.insertText(input, replacementRange: NSRange(location: (editor.string as NSString).length, length: 0))
        #expect(!note.hasVerticalScroller && !note.hasHorizontalScroller)
        #expect(note.contentSize.width == width)
        try await settleScrolling(in: host)
        #expect(note.contentSize.width == width)
        #expect(tools.notes.first?.text == editor.string)
    }
    editor.scrollToEndOfDocument(nil)
    #expect(note.documentVisibleRect.minY > 0 && board.documentVisibleRect.minY == 0)
}

@Test @MainActor func quickCaptureLeavesItsCornersTransparent() throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let panel = CapturePanel(workspace: workspace, dismiss: {}, saved: {})
    defer { panel.contentView = nil }
    let host = try #require(panel.contentView)
    host.layoutSubtreeIfNeeded()
    #expect(panel.hasShadow && !panel.isOpaque && panel.backgroundColor.alphaComponent == 0)
    #expect(host.bounds.width == 640 && host.bounds.height < 540)
    let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: image)
    let width = image.pixelsWide
    let height = image.pixelsHigh
    #expect(image.colorAt(x: width / 2, y: height / 2)?.alphaComponent == 1)
    for x in [0, width - 1] {
        for y in [0, height - 1] {
            #expect(image.colorAt(x: x, y: y)?.alphaComponent == 0)
        }
    }
}

@Test @MainActor func explicitQuickCaptureSurvivesLinkEdits() throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    var input = QuickCaptureInput()
    input.text = "https://example.org/资料"
    #expect(input.kind == .bookmarks)
    input.text = ""
    #expect(input.kind == .tasks)
    input.selection = .notes
    input.text = "观察记录\nhttps://example.org/资料"
    #expect(input.kind == .notes)
    let draft = try workspace.capture(input.text, kind: input.kind)
    #expect(draft.values["body"] == input.text)
    input.text = "观察记录"
    #expect(input.kind == .notes)
}

private struct CaptureStub: ImageRecognition {
    let duringCapture: @MainActor @Sendable () -> Void

    func captureRegion() async throws -> Data? {
        await duringCapture()
        return Data([1])
    }

    func recognize(_ image: Data) async throws -> String { "" }
}

@Test @MainActor func lateScreenshotRespectsNewerPresentation() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    func capture(_ action: @escaping @MainActor @Sendable () -> Void) async {
        let request = UUID()
        model.screenshotRequest = request
        await model.captureRegion(request, using: CaptureStub(duringCapture: action))
    }
    await capture { model.create(.tasks) }
    #expect(model.overlay != nil && model.noteSession == nil)
    model.sheet = nil
    await capture {
        model.sheet = .settings
        model.sheet = nil
    }
    #expect(model.sheet == nil)
    await capture { model.searching = true }
    #expect(model.searching && model.sheet == nil)
    model.searching = false
    await capture {}
    let session = try #require(model.noteSession)
    #expect(session.draft.image == Data([1]))
    #expect(session.takeAutomaticRecognition())
    #expect(!session.takeAutomaticRecognition())
}

@Test @MainActor func unchangedNoteAndConflictReloadDoNotWriteHistory() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let archive = try #require(workspace.noteArchive)
    let first = try await workspace.save(workspace.capture("初稿", kind: .notes))
    let session = NoteEditSession(Draft(editing: first))
    session.draft.values["title"] = ""
    session.draft.values["pinned"] = "0"
    #expect(!session.canSave)
    #expect(await session.save(in: workspace) == nil)
    #expect(try await archive.revisions(for: first.id, before: 10, limit: 10).isEmpty)
    var other = Draft(editing: first)
    other.values["body"] = "另一个窗口"
    let second = try await workspace.save(other)
    session.draft.values["body"] = "本地草稿\nhttps://example.org"
    #expect(await session.save(in: workspace) == nil)
    #expect(session.conflicted && session.draftText == "本地草稿\nhttps://example.org")
    let empty = try Composition.assemble(Composition.builtins, file: nil)
    await session.reload(in: empty)
    #expect(session.conflicted && session.draft.expectedRevision == first.revision)
    #expect(session.draft.values["body"] == "本地草稿\nhttps://example.org")
    await session.reload(in: workspace)
    #expect(!session.conflicted && !session.dirty && !session.canSave)
    #expect(session.draft.expectedRevision == second.revision && session.draft.values == second.values)
    let restore = NoteEditSession(try second.restoring(first), restoredFrom: first.revision, current: second)
    #expect(restore.canSave)
    restore.draft.values = second.values
    #expect(!restore.canSave)
    #expect(try await archive.revisions(for: first.id, before: 10, limit: 10).map(\.revision) == [1])
}

@Test @MainActor func conflictedNoteKeepsBodyViewport() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let first = try await workspace.save(workspace.capture("初稿", kind: .notes))
    var other = Draft(editing: first)
    other.values["body"] = "另一窗口已保存"
    _ = try await workspace.save(other)
    let session = NoteEditSession(Draft(editing: first))
    session.draft.values["body"] = String(repeating: "本地草稿\n", count: 80)
    _ = await session.save(in: workspace)
    try #require(session.conflicted)

    for (size, minimum) in [(CGSize(width: 760, height: 540), 280.0),
                            (CGSize(width: 1015, height: 800), 500.0)] {
        let metrics = Metrics(size: size)
        let editor = NoteEditorHost(workspace: workspace, session: session, projects: [],
                                    metrics: metrics, cancel: {}, didSave: { _ in })
            .frame(width: metrics.mainWidth, height: size.height).recallAppearance()
        let host = NSHostingView(rootView: editor)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: metrics.mainWidth, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let scroll = try #require(descendants(host, of: NSScrollView.self).first { $0.documentView is NSTextView })
        #expect(scroll.contentView.bounds.height >= minimum)
    }
}

@Test @MainActor func sidebarShowsWorkspaceBeforePluginDestinations() async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let workspace = try Composition.assemble(Composition.builtins, file: folder.appending(path: "test.sqlite"))
    let declaration = """
    {"id":"dev.example.reader","name":"阅读","version":"0.1.0","protocol":{"major":2,"minor":0},
    "runtime":{"kind":"executable","entry":"bin/reader","platform":"macos","arch":"arm64"},
    "permissions":["extension.page"],"contributes":{"pages":[{"id":"home","title":"阅读"}]}}
    """
    let plugin = InstalledPlugin(manifest: try PluginManifest(data: Data(declaration.utf8)),
                                 revision: UUID(), enabled: true, server: "", grants: [])
    let pluginHost = try #require(workspace.externalPlugins)
    let vaultPlugin = try await pluginHost.install(pluginHost.inspect(hostPluginFile(.credentials)), replacing: nil)
    let layouts: [FeatureLayout] = [.projects, .plan, .notes, .bookmarks]
    let expected = try layouts.map { layout in SidebarTarget.feature(try #require(workspace.feature(layout)).id) }
    for size in [CGSize(width: 760, height: 540), CGSize(width: 1015, height: 800), CGSize(width: 1280, height: 800)] {
        let model = Workbench(workspace)
        model.select(try #require(workspace.feature(.board)), grouped: false)
        let metrics = Metrics(size: size)
        var frames = SidebarFrames.Value()
        let panel = NavigationPanel(model: model, metrics: metrics, grouped: .constant(false), commandHeld: false)
            .onPreferenceChange(SidebarFrames.self) { frames = $0 }
            .recallAppearance()
        let host = NSHostingView(rootView: panel)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: metrics.sidebarWidth, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let visible = SidebarTarget.numbers(frames.rows, height: frames.height)
        #expect(expected.compactMap { visible[$0] } == [5, 6, 7, 8])
        let backdrop = descendants(host, of: NSVisualEffectView.self).first { $0.material == .underWindowBackground }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            #expect(backdrop?.bounds.size == window.contentView?.bounds.size)
        }

        model.select(try #require(workspace.feature(.notes)), grouped: false)
        model.updatePlugins([plugin, vaultPlugin])
        host.layoutSubtreeIfNeeded()
        if let backdrop { #expect(backdrop.isDescendant(of: host)) }
        #expect(frames.rows[.plugin(plugin.id)] == nil)
        #expect(frames.rows[.plugin(VaultDesk.pluginID)] == nil)

        model.openPlugin(plugin)
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        } while frames.rows[.plugin(plugin.id)] == nil && ContinuousClock.now < deadline
        let last = try #require(frames.rows[expected[3]])
        let vault = try #require(frames.rows[.plugin(VaultDesk.pluginID)])
        let reader = try #require(frames.rows[.plugin(plugin.id)])
        #expect(last.midY < min(vault.midY, reader.midY))
    }
}

@Test func shortcutsFollowVisibleSidebarOrder() {
    var frames = [SidebarTarget: CGRect]()
    let project = SidebarTarget.project(RecordID("projects"))
    frames[project] = CGRect(x: 0, y: 15, width: 90, height: 30)
    for index in 0...10 {
        let target = SidebarTarget.feature(FeatureID("item-\(index)"))
        frames[target] = CGRect(x: 0, y: index == 0 ? -20 : 30 * index + 15, width: 90, height: 30)
    }
    let small = SidebarTarget.numbers(frames, height: 90)
    #expect(small == [project: 1, .feature("item-1"): 2])
    let large = SidebarTarget.numbers(frames, height: 400)
    #expect(large.count == 9)
    #expect(large[.feature("item-8")] == 9)
    frames[project] = nil
    #expect(SidebarTarget.numbers(frames, height: 400)[.feature("item-1")] == 1)
    let id = RecordID("projects")
    frames[.section(id, .tasks)] = CGRect(x: 24, y: 0, width: 70, height: 30)
    #expect(SidebarTarget.numbers(frames, height: 90) == [.section(id, .tasks): 1, .feature("item-1"): 2])
}

@Test @MainActor func menuBarPanelKeepsActionsInReachWithLongAssistantMessages() {
    _ = NSApplication.shared
    let item = MenuBarPanel.Item(String(repeating: "新成果", count: 80), "Feather", hint: "需要你") {}
    func size(_ count: Int) -> CGSize {
        let groups = [5, 2, count, 1].map { Array(repeating: item, count: $0) }
        let view = MenuBarPanel(groups: groups, open: {}, settings: {}, quit: {}, dismiss: {})
        return NSHostingView(rootView: view).fittingSize
    }
    let expanded = size(8)
    #expect(expanded.width == ControlMetrics.popoverWidth)
    #expect(expanded.height < 540)
    #expect(expanded == size(6))
}

@Test @MainActor func nativeWindowControlsAppearAboveTheSidebarOnHover() throws {
    _ = NSApplication.shared
    let host = NSHostingView(rootView: Color.clear.recallWindowChrome())
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 760, height: 540),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    let anchor = try #require(descendants(host, of: WindowChrome.Anchor.self).first)
    let tracking = try #require(anchor.trackingAreas.first)
    #expect(tracking.rect == anchor.bounds)
    let area = anchor.convert(tracking.rect, to: nil)
    #expect(area.minX == 0 && area.maxY == window.frame.height)
    #expect(area.height == ControlMetrics.windowButtonHeight)
    let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(window.standardWindowButton)
    #expect(buttons.count == 3)
    anchor.voiceOver = false
    #expect(buttons.allSatisfy { $0.isHidden })
    let event = try #require(NSEvent.enterExitEvent(with: .mouseEntered, location: CGPoint(x: area.midX, y: area.midY),
        modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
        eventNumber: 0, trackingNumber: 0, userData: nil))
    anchor.mouseEntered(with: event)
    for button in buttons {
        #expect(!button.isHidden)
        #expect(area.contains(button.convert(button.bounds, to: nil)))
    }
    anchor.mouseExited(with: event)
    #expect(buttons.allSatisfy { $0.isHidden })
    anchor.voiceOver = true
    #expect(buttons.allSatisfy { !$0.isHidden })
}

@Test func sidebarKeepsRoomForContentAndSearch() {
    for width in [760, 901, 1015, 1051, 1280, 1837] {
        let metrics = Metrics(size: CGSize(width: width, height: 800))
        #expect(metrics.sidebarWidth == metrics.rail + metrics.menu)
        #expect(metrics.mainWidth >= 530)
        #expect(metrics.menu > metrics.rail * 3)
        #expect(metrics.menu - 2 * metrics.navInset - ControlMetrics.inset >= 120)
        #expect(metrics.rail - ControlMetrics.railButton >= 20)
        #expect(metrics.navRow == 34)
    }
    let large = Metrics(size: CGSize(width: 1837, height: 1329))
    #expect(large.rail == 60 && large.menu == 240)
    #expect(large.navRow == ControlMetrics.railButton)
}

@Test @MainActor func projectTreePreservesTabsAndBackHistory() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let owner = try #require(workspace.feature(.projects))
    let first = try await workspace.save(owner.draft(text: "资料库"))
    let second = try await workspace.save(owner.draft(text: "工作台"))
    let home = model.route.feature
    model.searching = true
    model.showProject(first, tab: .tasks)
    await model.load(model.request)
    #expect(model.project?.id == first.id && model.route.tab == .tasks)
    #expect(!model.searching)
    model.route.scroll = first.id
    model.showProject(first, tab: .resources)
    #expect(model.route.scroll == nil && model.route.tab == .resources)
    model.showProject(second, tab: .document)
    await model.load(model.request)
    #expect(model.project?.id == second.id && model.route.tab == .document)
    model.back()
    #expect(model.route.detail == first.id && model.route.tab == .resources)
    model.back()
    #expect(model.route.detail == nil && model.route.feature == home)
}

@Test @MainActor func renameKeepsOriginalRevisionAndFailedInput() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let tasks = try #require(workspace.feature(.tasks))
    let field = try #require(tasks.titleField)
    let task = try await workspace.save(tasks.draft(text: "等待评审"))
    let edit = TitleEdit(task, field: field)
    edit.text = "  "
    let emptySaved = await edit.save(in: model)
    #expect(!emptySaved && edit.failure != nil)
    let newer = try await workspace.save(task.changingStage(to: .review))
    model.current = newer
    edit.text = "待提交的中文修改"
    let staleSaved = await edit.save(in: model)
    #expect(!staleSaved)
    #expect(edit.failure == WorkspaceError.conflict.localizedDescription)
    #expect(edit.text == "待提交的中文修改")
    #expect(model.current == newer)
    #expect(try await workspace.list(tasks.id, query: "") == [newer])
}

@Test @MainActor func inlineTitlesPreserveContentAndFallbacksAcrossRestart() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "rename.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: file, providers: [])
    let model = Workbench(workspace)
    let projects = try #require(workspace.feature(.projects))
    let project = try await workspace.save(projects.draft(text: "原项目"))
    let edit = TitleEdit(project, field: try #require(projects.titleField))
    model.current = project
    edit.text = "  春季交付  "
    let saved = await edit.save(in: model)
    #expect(saved)
    #expect(model.current?.title == "春季交付")
    for (layout, text) in [(FeatureLayout.notes, "正文首行\n第二行"), (.bookmarks, "https://example.com/article")] {
        let feature = try #require(workspace.feature(layout))
        let field = try #require(feature.titleField)
        let row = try await workspace.save(feature.draft(text: text, project: project.id.key))
        let rename = TitleEdit(row, field: field)
        #expect(rename.text.isEmpty)
        rename.text = "独立标题"
        let changed = await rename.save(in: model)
        #expect(changed)
        let matches = try await workspace.list(feature.id, query: "独立标题")
        let updated = try #require(matches.first { $0.id == row.id })
        #expect(updated.projectID == project.id.key)
        #expect(updated.values[layout == .notes ? "body" : "url"] == text)
        let reset = TitleEdit(updated, field: field)
        reset.text = ""
        let cleared = await reset.save(in: model)
        #expect(cleared)
        #expect(try await workspace.list(feature.id, query: "").first?.title == row.title)
    }
    let reopened = try Composition.assemble(Composition.builtins, file: file)
    #expect(try await reopened.list(projects.id, query: "春季交付").first?.id == project.id)
}

@Test func mainContentUsesAvailableWidthAndStableInsets() {
    let layouts: [(CGSize, CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (CGSize(width: 760, height: 540), 538, 16, 36, 51),
        (CGSize(width: 1015, height: 800), 758, 16, 40, 56),
        (CGSize(width: 1280, height: 800), 980, 22, 40, 56)
    ]
    for (size, width, inset, row, note) in layouts {
        let metrics = Metrics(size: size)
        #expect(metrics.mainWidth == width)
        #expect(metrics.narrow == (width < 640))
        #expect(metrics.inset == inset)
        #expect(metrics.rowMargin + ControlMetrics.inset == inset)
        #expect(metrics.row == row && metrics.noteRow == note)
        let focus = Metrics(size: size, noteFocus: true)
        #expect(focus.noteEditorWidth == size.width)
    }
    let tabsBottom = ControlMetrics.titleBar + ControlMetrics.tabBar
    #expect(tabsBottom + ControlMetrics.contentTop + ControlMetrics.sectionHeight == 148)
}

@Test func compactTaskDatesKeepTheYearAcrossNewYear() throws {
    let today = try #require(LocalDay.date("2026-12-31"))
    #expect(dayLabel("", compact: true, now: today) == L10n.text("未安排"))
    #expect(dayLabel("2026-12-31", compact: true, now: today) == L10n.text("今天"))
    #expect(dayLabel("2027-01-01", compact: true, now: today) == L10n.text("明天"))
    #expect(dayLabel("2027-01-02", compact: true, now: today) == "2027-01-02")
    #expect(dayLabel("2026-12-20", compact: true, now: today) == "12/20")
    #expect(dayLabel("2026-12-20", now: today) == "2026-12-20")
}

@Test func collectionCardsFillTheViewportBesideTheSidebar() {
    #expect(CollectionCardSize.allCases.map(\.minimum) == [220, 280, 360])
    #expect(!Metrics(size: CGSize(width: 1180, height: 800)).fitsCollectionList)
    #expect(Metrics(size: CGSize(width: 1280, height: 800)).fitsCollectionList)
    for (width, expected) in [(760, 1), (1015, 2), (1280, 3), (1440, 3), (1600, 4)] {
        let metrics = Metrics(size: CGSize(width: width, height: 800))
        let available = metrics.mainWidth - 2 * metrics.inset
        #expect(CollectionLayout.waterfall.columns(availableWidth: available).count == expected)
        for size in CollectionCardSize.allCases {
            for layout in [CollectionLayout.waterfall, .grid, .list] {
                let columns = layout.columns(availableWidth: available, cardSize: size)
                #expect(columns.width >= size.minimum)
                let gap = ControlMetrics.collectionCardGap
                let total = CGFloat(columns.count) * columns.width + CGFloat(columns.count - 1) * gap
                #expect(abs(total - available) < 0.01)
                if layout == .list {
                    #expect(columns.count == 1)
                } else {
                    #expect(available < CGFloat(columns.count + 1) * (size.minimum + gap) - gap)
                }
            }
        }
    }
    #expect(CollectionLayout.waterfall.columns(availableWidth: 160).width == 160)
    #expect(CollectionLayout.grid.columns(availableWidth: 0).count == 1)
}

@Test @MainActor func collectionWaterfallReflowsInTheSameWindow() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [])
    let model = Workbench(workspace)
    model.select(try #require(workspace.feature(.bookmarks)), grouped: false)
    model.rows = (1...16).map { index in
        WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "中文收藏 \(index)", subtitle: "",
                        values: ["collectionKind": "text", "body": "中文收藏 \(index)", "tags": "示例"])
    }
    let metrics = Metrics(size: CGSize(width: 760, height: 540))
    let groups = CollectionGroup.make(model.rows, all: model.rows)
    var frames = CollectionCardFrames.Value()
    let content = CollectionGrid(model: model, groups: groups, layout: .waterfall, inset: metrics.inset)
        .transaction { $0.disablesAnimations = true }
        .onPreferenceChange(CollectionCardFrames.self) { frames = $0 }
        .recallAppearance()
    let host = NSHostingView(rootView: content)
    host.sizingOptions = []
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: metrics.mainWidth, height: 360),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    for (width, count) in [(538, 1), (758, 2), (980, 3), (538, 1)] {
        window.setContentSize(CGSize(width: width, height: 360))
        try await settleScrolling(in: host)
        let first = try #require(frames[groups[0].id])
        let top = frames.values.filter { abs($0.minY - first.minY) < 1 }
        #expect(top.count == count)
        #expect(abs(first.minX - metrics.inset) < 1)
        let right = try #require(top.map(\.maxX).max())
        #expect(abs(right + metrics.inset - CGFloat(width)) < 1)
        let scroll = try #require(descendants(host, of: NSScrollView.self).first)
        #expect(!scroll.hasHorizontalScroller)
    }
}

@Test @MainActor func collectionReaderContinuesFromPreviewAcrossWindowWidths() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [])
    let model = Workbench(workspace)
    let text = String(repeating: "海岸湿地的观察记录，潮汐与植被。", count: 10)
    let row = WorkspaceRecord(id: RecordID("bookmarks"), revision: 1, title: "观察记录", subtitle: "",
        values: ["url": "https://x.com/Lin/status/123", "sourceTitle": "林", "meta.author": "@Lin",
                 "sourceText": String(repeating: text + "\n", count: 28), "insight": "湿地观察",
                 "annotation": "秋季继续观察", "tags": "自然"])
    let size = CGSize(width: 808, height: 440)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: .borderless, backing: .buffered, defer: false)
    defer { window.contentView = nil }
    var position: CollectionReadingPosition?
    var ready = false
    let preview = CollectionViewerPreview(model: model, row: row, report: { position = $0 }, ready: { ready = true })
    let host = NSHostingView(rootView: preview.recallAppearance())
    host.sizingOptions = []
    window.contentView = host
    let deadline = ContinuousClock.now + .seconds(4)
    repeat {
        try await settleScrolling(in: host)
    } while !ready && ContinuousClock.now < deadline
    let scroll = try #require(descendants(host, of: NSScrollView.self).first)
    let height = try #require(scroll.documentView?.frame.height)
    #expect(height > 1600 && !scroll.hasHorizontalScroller)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: (height - scroll.contentSize.height) * 0.6))
    scroll.reflectScrolledClipView(scroll.contentView)
    repeat {
        try await settleScrolling(in: host)
    } while (position?.fraction ?? 0) < 0.5 && ContinuousClock.now < deadline
    let resume = try #require(position)
    #expect(abs(resume.fraction - 0.6) < 0.01)
    model.open(row)
    model.current = row
    model.collectionResume = resume
    let feature = try #require(workspace.feature(.bookmarks))
    let metrics = Metrics(size: CGSize(width: 760, height: 540))
    let detail = PageContent(model: model, feature: feature, metrics: metrics)
    let destination = NSHostingView(rootView: detail.recallAppearance())
    destination.sizingOptions = []
    window.setContentSize(CGSize(width: metrics.mainWidth, height: 480))
    window.contentView = destination
    let restored = ContinuousClock.now + .seconds(4)
    repeat {
        try await settleScrolling(in: destination)
    } while model.collectionResume != nil && ContinuousClock.now < restored
    let page = try #require(descendants(destination, of: NSScrollView.self).first)
    let pageHeight = try #require(page.documentView?.frame.height)
    #expect(model.collectionResume == nil && !page.hasHorizontalScroller)
    #expect(pageHeight > height)
    #expect(abs(page.contentView.bounds.minY / (pageHeight - page.contentSize.height) - 0.6) < 0.03)
}

@Test func boardAndNoteColumnsAdaptToTheAvailableWidth() {
    for width in [760, 1015, 1180, 1280] {
        let metrics = Metrics(size: CGSize(width: width, height: 800))
        #expect(metrics.noteListWidth >= 184)
        #expect(metrics.noteEditorWidth >= 350)
        if width >= 1180 { #expect(metrics.splitNote) }
        let available = metrics.mainWidth - 2 * metrics.inset
        let card = metrics.boardColumnWidth(available: available, columns: 4)
        #expect(card >= ControlMetrics.boardMinColumn)
        if width >= 1015 {
            #expect(abs(4 * card + 3 * metrics.boardGap - available) < 1)
        } else {
            let next = available - 2 * (card + metrics.boardGap)
            #expect(next > 0 && next < card)
        }
        let threshold = 4 * ControlMetrics.boardMinColumn + 3 * metrics.boardGap
        let before = metrics.boardColumnWidth(available: threshold - 1, columns: 4)
        #expect(abs(before - ControlMetrics.boardMinColumn) <= 1)
    }
}

@Test @MainActor func projectOverviewUsesTheAvailableWidthAndStartsWithCollapsedSidebar() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let feature = try #require(workspace.feature(.projects))
    let project = WorkspaceRecord(id: RecordID(feature.id), revision: 1, title: "项目", subtitle: "", values: [:])
    let model = Workbench(workspace)
    model.projects = [project]
    model.showProject(project, tab: .all)
    model.current = project
    let metrics = Metrics(size: CGSize(width: 1600, height: 900))
    var frames = SidebarFrames.Value()
    let root = HStack(spacing: 0) {
        NavigationPanel(model: model, metrics: metrics, grouped: .constant(false), commandHeld: false)
            .frame(width: metrics.sidebarWidth)
            .onPreferenceChange(SidebarFrames.self) { frames = $0 }
        PageContent(model: model, feature: feature, metrics: metrics)
            .frame(width: metrics.mainWidth)
    }.recallAppearance()
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: metrics.size),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settleScrolling(in: host)
    #expect(frames.rows[.feature(feature.id)] != nil)
    #expect(frames.rows[.project(project.id)] == nil)
    #expect(frames.rows[.section(project.id, .all)] == nil)
    let fields = descendants(host, of: TracklessScrollMarker.Marker.self)
    let captureWidth = try #require(fields.map { $0.bounds.width }.max())
    #expect(captureWidth > metrics.mainWidth - 2 * metrics.inset - 220)
}

@Test @MainActor func compactProjectTreeRevealsActiveSection() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let feature = try #require(workspace.feature(.projects))
    let model = Workbench(workspace)
    model.projects = (0..<40).map { index in
        WorkspaceRecord(id: RecordID(feature.id), revision: 1, title: "项目 \(index)", subtitle: "", values: [:])
    }
    let project = try #require(model.projects.last)
    model.showProject(project, tab: .activity)
    let metrics = Metrics(size: CGSize(width: 760, height: 540))
    var frames = SidebarFrames.Value()
    let panel = NavigationPanel(model: model, metrics: metrics, grouped: .constant(false), commandHeld: false)
        .onPreferenceChange(SidebarFrames.self) { frames = $0 }
        .frame(width: metrics.sidebarWidth, height: metrics.size.height).recallAppearance()
    let host = NSHostingView(rootView: panel)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: metrics.sidebarWidth, height: metrics.size.height),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    let target = SidebarTarget.section(project.id, .activity)
    // A cold AppKit layout on CI can take longer than the expansion and scroll combined.
    let deadline = ContinuousClock.now + .seconds(10)
    repeat {
        try await settleScrolling(in: host)
        if let frame = frames.rows[target], frame.minY >= 0, frame.maxY <= frames.height { break }
    } while ContinuousClock.now < deadline
    let scroll = try #require(descendants(host, of: NSScrollView.self).first)
    #expect(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller)
    let visible = try #require(frames.rows[target])
    #expect(visible.minY >= 0)
    #expect(visible.maxY <= frames.height)
}

@Test @MainActor func longProjectFormScrollsBelowTheSaveBar() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let feature = try #require(workspace.feature(.projects))
    let longValue = String(repeating: "访谈记录与本周的进展\n", count: 30)
    let values = ["name": "访谈", "tool": longValue, "goal": longValue, "last": longValue,
                  "next": longValue, "document": longValue]
    let fields = RecordFields(feature: feature, projects: [], values: .constant(values),
                              provider: nil, generating: .constant(false), writeOnCreate: .constant(false),
                              includeReference: .constant(false), editing: true, failure: "请检查项目名称",
                              reviewDocument: {}, submit: {})
        .frame(width: 640).recallAppearance()
    let host = NSHostingView(rootView: fields)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 440),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    // Drive AppKit focus before yielding to other windows. ScrollStyle installs on the next queue turn.
    func checkInitialFocus() {
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        } while (window.firstResponder as? NSTextView)?.string != values["name"] && ContinuousClock.now < deadline
        #expect((window.firstResponder as? NSTextView)?.string == values["name"])
    }
    checkInitialFocus()
    try await settleScrolling(in: host)
    let scroll = try #require(descendants(host, of: NSScrollView.self).first)
    #expect(host.fittingSize.height + ControlMetrics.panelHeader < 540)
    #expect(scroll.contentSize.height <= ControlMetrics.formHeight)
    #expect(scroll.hasVerticalScroller)
    #expect(!scroll.hasHorizontalScroller)
}

@Test @MainActor func assistantOpensFromNotesAndReturningRestoresTheSelection() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, embedding: nil, providers: [])
    let notes = try #require(workspace.feature(.notes))
    let service = try #require(workspace.assistant)
    let saved = try await workspace.save(notes.draft(text: "要继续读的笔记"))
    let desk = AssistantDesk(workspace: workspace, service: service)
    let model = Workbench(workspace)
    model.select(notes, grouped: false)
    await model.load(model.request)
    let metrics = Metrics(size: CGSize(width: 1015, height: 800))
    let root = NoteLibrary(model: model, feature: notes, metrics: metrics)
        .frame(width: metrics.mainWidth, height: metrics.size.height).recallAppearance()
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: metrics.size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    try await settleScrolling(in: host)
    let session = try #require(model.noteSession)
    #expect(session.original.id == saved.id)
    session.draft.values["body"] = "还在编辑"
    model.showDesk(desk)
    #expect(session.confirming && !desk.visible)
    session.resolveLeave(discard: false)
    #expect(model.noteSession === session && session.dirty)
    model.showDesk(desk)
    session.resolveLeave(discard: true)
    try await settleScrolling(in: host)
    #expect(desk.visible && !model.inNoteLibrary && model.noteSession == nil)
    desk.visible = false
    try await settleScrolling(in: host)
    #expect(model.noteSession?.original.id == saved.id)
    model.showDesk(desk)
    try await settleScrolling(in: host)
    #expect(desk.visible && model.noteSession == nil)
}

@Test @MainActor func noteLibraryKeepsBothColumnsWithLegacySidebarPreferences() async throws {
    _ = NSApplication.shared
    let builtins = try Composition.assemble(Composition.builtins, file: nil)
    let notes = try #require(builtins.feature(.notes))
    let workspace = try Workspace([notes])
    let body = "访谈记录"
    var draft = notes.draft(text: body)
    draft.values["title"] = "中文访谈"
    _ = try await workspace.save(draft)
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    for (width, height, previouslyCollapsed) in [(760, 540, false), (760, 540, true), (1015, 800, true),
                                               (1280, 800, true), (1600, 900, false)] {
        defaults.set(true, forKey: "recall.sidebar.collapsed")
        defaults.set(previouslyCollapsed, forKey: "recall.notes.sidebar.collapsed")
        let size = CGSize(width: width, height: height)
        let metrics = Metrics(size: size)
        let root = WorkspaceView(workspace: workspace, quickEntry: .constant(false))
            .defaultAppStorage(defaults).frame(width: size.width, height: size.height).recallAppearance()
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        // SwiftUI installs the editor on the same main actor as the other window tests.
        let deadline = ContinuousClock.now + .seconds(15)
        var editor: NSTextView?
        repeat {
            try await Task.sleep(for: .milliseconds(10))
            host.layoutSubtreeIfNeeded()
            CATransaction.flush()
            editor = descendants(host, of: NoteSourceView.self).first { $0.bounds.width > 0 }
        } while editor == nil && ContinuousClock.now < deadline
        let textView = try #require(editor)
        #expect(textView.string == body && !textView.isEditable)
        let edit = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "e",
            charactersIgnoringModifiers: "e", isARepeat: false, keyCode: 14))
        try #require(host.performKeyEquivalent(with: edit))
        host.layoutSubtreeIfNeeded()
        try #require(textView.isEditable)
        let scroll = try #require(textView.enclosingScrollView)
        let initialFrame = scroll.convert(scroll.bounds, to: host)
        #expect(abs(initialFrame.width - metrics.noteEditorWidth) <= 1)
        #expect(textView.textContainerInset.width == metrics.inset)
        #expect(textView.textContainer?.lineFragmentPadding == 0)
        #expect(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller)
        #expect(scroll.contentSize.width == scroll.bounds.width)
        #expect(abs(initialFrame.midX - (size.width - metrics.noteEditorWidth / 2)) <= 2)
        #expect(initialFrame.height >= size.height - 250)
        #expect(initialFrame.minY >= ControlMetrics.noteToolbarHeight)
        #expect(initialFrame.maxY <= size.height - ControlMetrics.noteToolbarHeight)
        textView.insertText("写下第一行", replacementRange: textView.selectedRange())
        host.layoutSubtreeIfNeeded()
        #expect(scroll.convert(scroll.bounds, to: host) == initialFrame)
        textView.insertText(String(repeating: "中文正文和换行\n", count: 100), replacementRange: textView.selectedRange())
        try await settleScrolling(in: host)
        #expect(textView.frame.height > scroll.contentSize.height)
        #expect(!scroll.hasVerticalScroller && !scroll.hasHorizontalScroller)
        #expect(scroll.contentSize.width == initialFrame.width)
        textView.scrollToEndOfDocument(nil)
        #expect(scroll.contentView.bounds.minY > 0)
        #expect(defaults.bool(forKey: "recall.sidebar.collapsed"))
        #expect(defaults.bool(forKey: "recall.notes.sidebar.collapsed") == previouslyCollapsed)
    }
}

@Test func noteSectionsKeepPinsUniqueAndUseLocalCalendarDays() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 9, hour: 0, minute: 15)))
    func row(_ days: Int, pinned: Bool = false) -> WorkspaceRecord {
        WorkspaceRecord(id: RecordID("notes"), revision: 1, title: "片段", subtitle: "",
                        values: ["pinned": pinned ? "1" : "0"],
                        updated: calendar.date(byAdding: .day, value: -days, to: now))
    }
    let notes = [row(0), row(1), row(2), row(6), row(7), row(9, pinned: true)]
    let result = NoteGroup.sections(notes, now: now, calendar: calendar)
    #expect(result[.pinned] == [notes[5]])
    #expect(result[.today] == [notes[0]])
    #expect(result[.yesterday] == [notes[1]])
    #expect(result[.lastWeek] == [notes[2], notes[3]])
    #expect(result[.older] == [notes[4]])
}

@Test @MainActor func noteLibraryTypeFilterIncludesLegacyArticlesAndProtectsDrafts() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let notes = try #require(workspace.feature(.notes))
    let model = Workbench(workspace)
    model.select(notes, grouped: false)
    await model.load(model.request)
    model.selectLibraryNote(from: [])
    #expect(model.noteSession?.original.expectedRevision == nil)
    model.filterNotes { $0.noteKind = .article }
    model.create(.notes)
    let session = try #require(model.noteSession)
    #expect(session.draft.values["kind"] == "article")
    session.draft.values["body"] = "笔记检索"
    model.filterNotes { $0.noteKind = .quick }
    #expect(session.confirming && model.route.noteKind == .article)
    session.resolveLeave(discard: false)
    let saved = try #require(await session.save(in: workspace, organize: false))
    model.finishNote(session, saved: saved)
    let quick = try await workspace.save(notes.draft(text: "笔记检索"))
    let legacy = WorkspaceRecord(id: RecordID(notes.id), revision: 1, title: "旧记录", subtitle: "", values: [:])
    let found = try await notes.reader.list(query: "检索")
    #expect(model.route.filtered(found + [legacy]) == [saved, legacy])
    model.filterNotes { $0.noteKind = .quick }
    #expect(model.route.filtered(found + [legacy]) == [quick])
    model.filterNotes { $0.clearFilters() }
    #expect(model.route.filtered(found).count == 2)
}

@Test @MainActor func notePreviewTasksTargetExactSourceAndPreserveUndo() throws {
    _ = NSApplication.shared
    let source = "中文📷\r\n\r\n- [ ] 重复\r\n- [ ] 重复\r\n- \\[ ] 文字\r\n\r\n~~~\r\n- [x] 代码\r\n~~~"
    let document = NoteMarkdown(source)
    let markers = document.preview.runs.compactMap { run in
        run.link.flatMap { document.tasks[$0]?.range }
    }
    try #require(markers.count == 2)
    let editor = NoteSourceView(frame: .zero)
    let coordinator = NoteTextEditor.Coordinator()
    editor.delegate = coordinator
    editor.allowsUndo = true
    editor.string = source
    editor.isEditable = false
    let commands = NoteCommands()
    commands.editor = editor
    commands.setTask(in: source, marker: markers[1], done: true)
    let updated = source.replacingOccurrences(of: "重复\r\n- [ ]", with: "重复\r\n- [x]")
    #expect(editor.string == updated && !editor.isEditable)
    commands.setTask(in: source, marker: markers[0], done: true)
    #expect(editor.string == updated)
    editor.isEditable = true
    coordinator.undo.undo()
    #expect(editor.string == source)
    #expect(NoteThumbnail.firstImageKey(in: "[文件](recall-file:000000000001) ![图\\]片](recall-file:ABCDEF123456)") == "ABCDEF123456")
    #expect(NoteThumbnail.firstImageKey(in: "![网络图片](https://example.org/photo.jpg)") == nil)
}

@Test @MainActor func noteMathKeepsCodeAndTaskSourcePositions() throws {
    let source = #"""
    速度 $v$，行内代码 `$v$`，价格 $12 到 $20。

    $$
    v = \frac{\Delta s}{\Delta t}
    $$

    - [ ] 复核结果
    """#
    let document = NoteMarkdown(source)
    let rendered = try document.attributedString(for: source)
    let text = String(rendered.characters)
    #expect(text.contains("速度 \u{FFFC}，行内代码 $v$，价格 $12 到 $20。"))
    #expect(!text.contains("$$"))
    #expect(rendered.runs.contains { run in
        if case .codeBlock(let language) = run.presentationIntent?.components.first?.kind {
            return language == "math" && String(rendered[run.range].characters).contains(#"\frac{\Delta s}{\Delta t}"#)
        }
        return false
    })
    let marker = try #require(document.tasks.values.first)
    #expect(marker.range.location == (source as NSString).range(of: "[ ]").location + 1)
    #expect(document.source == source && String(document.content.characters).contains("$v$"))
}

@Test func noteBlockEditsPreserveFencesUnicodeAndSeparators() throws {
    let source = "## 潮池 🐚\r\n\r\n~~~swift\r\nlet n = 1\r\n\r\n~~~\r\n\r\n| A | B |\r\n| - | - |\r\n| c | d |\r\n\r\n> 重复\r\n"
    var page = NoteBlocks(NoteMarkdown(source))
    try #require(page.ranges.count == 5)
    #expect(page[1] == "~~~swift\r\nlet n = 1\r\n\r\n~~~")
    #expect(page[2].hasSuffix("| c | d |"))
    page.replace(0, with: "## 海")
    page.replace(3, with: "> 重复 🐠")
    let edited = source.replacingOccurrences(of: "潮池 🐚", with: "海")
        .replacingOccurrences(of: "重复", with: "重复 🐠")
    #expect(page.source == edited)
    page.replace(4, with: "下一段")
    #expect(page.source == edited + "\r\n下一段")
    page.replace(4, with: "")
    #expect(page.source == edited)
}

@Test @MainActor func noteSlashCommandsKeepCaretAndUndoInNativeEditor() async throws {
    _ = NSApplication.shared
    for source in ["https://example.org", "/usr/bin", "~~~swift\n/code", "///", "项目 /h1"] {
        #expect(NoteInsertion.request(in: source, selection: NSRange(location: source.utf16.count, length: 0)) == nil)
    }
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let session = NoteEditSession(try #require(workspace.feature(.notes)).draft(text: ""))
    session.mode = .inline
    let size = CGSize(width: 820, height: 600)
    let view = NoteEditorHost(workspace: workspace, session: session, projects: [],
                              metrics: Metrics(size: size), cancel: {}, didSave: { _ in })
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).recallAppearance())
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    let deadline = ContinuousClock.now + .seconds(10)
    while session.commands.editor == nil && ContinuousClock.now < deadline {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(15))
    }
    let editor = try #require(session.commands.editor as? NoteSourceView)
    window.makeFirstResponder(editor)
    let source = "📚\r\n\r\n/code"
    editor.insertText(source, replacementRange: editor.selectedRange())
    // Choosing a command is a separate user event from typing the filter.
    try await Task.sleep(for: .milliseconds(30))
    host.layoutSubtreeIfNeeded()
    let tools = session.commands.tools
    tools.update(for: editor)
    let request = try #require(tools.request)
    try #require(request.choices.count == 1)
    #expect(request.range == (source as NSString).range(of: "/code"))
    tools.apply(request.choices[0], to: editor)
    let expected = "📚\r\n\r\n```\r\n\r\n```"
    #expect(session.draft.values["body"] == expected)
    #expect(editor.selectedRange().location == "📚\r\n\r\n```\r\n".utf16.count)
    editor.undoManager?.undo()
    #expect(editor.string == source)
    #expect(session.draft.values["body"] == source)
    editor.setSelectedRange((source as NSString).range(of: "📚"))
    editor.scrollRangeToVisible(editor.selectedRange())
    try await Task.sleep(for: .milliseconds(40))
    host.layoutSubtreeIfNeeded()
    tools.update(for: editor)
    #expect(tools.selection == editor.selectedRange() && tools.request == nil)
}

@Test func notePreviewUsesMarkdownForEveryBody() {
    for text in ["明早九点开会", "# 访谈", "提醒**带上书**。", "- [ ] 回访", "> 引用", "甲 | 乙\n--- | ---\n1 | 2"] {
        let document = NoteMarkdown(text)
        #expect(document.source == text)
        #expect(!document.preview.characters.isEmpty)
    }
}

@Test @MainActor func noteMarkdownEditingKeepsUnicodeSelectionAndUndo() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let source = "# 图书 📚\n\n需要归还"
    let session = NoteEditSession(try workspace.capture(source, kind: .notes))
    let size = CGSize(width: 1180, height: 650)
    let root = NoteEditorHost(workspace: workspace, session: session, projects: [],
                              metrics: Metrics(size: size), cancel: {}, didSave: { _ in })
    let host = NSHostingView(rootView: root.frame(width: size.width, height: size.height).recallAppearance())
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    let editor = try #require(descendants(host, of: NSTextView.self).first { $0.string == source })
    #expect(session.commands.editor === editor)
    window.makeFirstResponder(editor)
    editor.setSelectedRange((source as NSString).range(of: "归还"))
    let bold = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
        timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "b",
        charactersIgnoringModifiers: "b", isARepeat: false, keyCode: 11))
    #expect(editor.performKeyEquivalent(with: bold))
    let expected = source.replacingOccurrences(of: "归还", with: "**归还**")
    #expect(session.draft.values["body"] == expected)
    let storage = try #require(editor.textStorage)
    for _ in 0..<60 {
        if let font = storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont, font.pointSize > 15 { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    let font = try #require(storage.attribute(.font, at: 2, effectiveRange: nil) as? NSFont)
    #expect(font.pointSize > 15)
    #expect(editor.bounds.width > size.width * 0.8)
    #expect(editor.selectedRange() == (expected as NSString).range(of: "归还"))
    #expect(editor.undoManager?.canUndo == true)
    editor.undoManager?.undo()
    #expect(editor.string == source)
    #expect(session.draft.values["body"] == source)
    editor.undoManager?.redo()
    #expect(session.draft.values["body"] == expected)
}

@Test @MainActor func notePreviewStaysInPlaceAndSupportsSaveShortcuts() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let session = NoteEditSession(try workspace.capture("# 标题\n正文\n\n1. 第一项\n2. 第二项", kind: .notes))
    let size = CGSize(width: 880, height: 560)
    var saves = 0
    let root = NoteEditorHost(workspace: workspace, session: session, projects: [],
                              metrics: Metrics(size: size), cancel: {}, didSave: {
        session.accept($0)
        saves += 1
    })
    let host = NSHostingView(rootView: root.frame(width: size.width, height: size.height).recallAppearance())
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    let editor = try #require(session.commands.editor)
    window.makeFirstResponder(editor)
    editor.insertText("\n3. 第三项", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
    session.mode = .preview
    var frames = [NSRect]()
    for _ in 0..<12 {
        try await Task.sleep(for: .milliseconds(25))
        host.layoutSubtreeIfNeeded()
        CATransaction.flush()
        if let scroll = descendants(host, of: NSScrollView.self).first(where: { $0 !== editor.enclosingScrollView }) {
            frames.append(scroll.convert(scroll.bounds, to: host))
        }
    }
    #expect(!editor.isEditable)
    #expect(frames.count >= 8 && frames.allSatisfy { $0 == frames.first })
    for (key, code, count) in [("s", UInt16(1), 1), ("\r", UInt16(36), 2)] {
        if count == 2 {
            session.mode = .edit
            host.layoutSubtreeIfNeeded()
            window.makeFirstResponder(editor)
            editor.insertText("。", replacementRange: NSRange(location: editor.string.utf16.count, length: 0))
        }
        host.layoutSubtreeIfNeeded()
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        try #require(host.performKeyEquivalent(with: event))
        for _ in 0..<100 where saves < count { try await Task.sleep(for: .milliseconds(10)) }
        #expect(saves == count && !session.dirty)
    }
    #expect(session.original.expectedRevision == 2)
}

@Test @MainActor func notePasteInsertsLocalMarkdownAndSurvivesReopening() async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "资料 [初稿].txt")
    let bytes = Data("文件原件".utf8)
    try bytes.write(to: file)
    let database = folder.appending(path: "notes.sqlite")
    let workspace = try Composition.assemble(Composition.builtins, file: database)
    let session = NoteEditSession(try workspace.capture("记录 📚 选区。", kind: .notes))
    let size = CGSize(width: 1180, height: 650)
    let root = NoteEditorHost(workspace: workspace, session: session, projects: [],
                              metrics: Metrics(size: size), cancel: {}, didSave: { _ in })
    let host = NSHostingView(rootView: root.frame(width: size.width, height: size.height).recallAppearance())
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                          backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    let editor = try #require(descendants(host, of: NoteSourceView.self).first)
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let image = try #require(NSImage(size: NSSize(width: 2, height: 2), flipped: false) { bounds in
        NSColor.red.setFill()
        bounds.fill()
        return true
    }.tiffRepresentation)
    let picture = NSPasteboardItem()
    picture.setData(image, forType: .tiff)
    let document = NSPasteboardItem()
    document.setString(file.absoluteString, forType: .fileURL)
    document.setString(file.lastPathComponent, forType: .string)
    #expect(board.writeObjects([picture, document]))
    editor.setSelectedRange((editor.string as NSString).range(of: "选区"))
    #expect(editor.readSelection(from: board))
    let deadline = ContinuousClock.now + .seconds(15)
    while session.draft.noteFiles.isEmpty && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
        host.layoutSubtreeIfNeeded()
    }
    try #require(session.draft.noteFiles.count == 2)
    let body = try #require(session.draft.values["body"])
    #expect(body.hasPrefix("记录 📚 ![") && body.hasSuffix(")。"))
    #expect(!body.contains(folder.path) && !body.contains("文件原件"))
    let parsed = NoteMarkdown(body)
    let pictureKey = try #require(parsed.content.runs.compactMap(\.imageURL).first.flatMap(NoteFile.key))
    #expect(parsed.preview.runs.contains { $0.imageURL != nil && $0.link == $0.imageURL })
    let documentKey = try #require(parsed.content.runs.compactMap(\.link).first.flatMap(NoteFile.key))
    editor.undoManager?.undo()
    #expect(session.draft.values["body"] == "记录 📚 选区。")
    editor.undoManager?.redo()
    #expect(session.draft.values["body"] == body)
    try FileManager.default.removeItem(at: file)
    let saved = try #require(await session.save(in: workspace))
    session.accept(saved)
    let reopened = try Composition.assemble(Composition.builtins, file: database)
    let archive = try #require(reopened.noteArchive)
    #expect(try await archive.file(for: saved.id, key: pictureKey).data == image)
    let stored = try await archive.file(for: saved.id, key: documentKey)
    #expect(stored.name == file.lastPathComponent && stored.data == bytes)
    #expect(try await reopened.list(saved.id.feature, query: "资料").first?.values["body"] == body)
    board.clearContents()
    board.setString("普通文字", forType: .string)
    editor.setSelectedRange(NSRange(location: 0, length: 0))
    #expect(editor.readSelection(from: board))
    #expect(session.draft.values["body"] == "普通文字" + body)
}

@Test @MainActor func noteLibraryKeepsEditingBaseAcrossSelectionAndSave() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let notes = try #require(workspace.feature(.notes))
    let first = try await workspace.save(notes.draft(text: "第一条"))
    let second = try await workspace.save(notes.draft(text: "第二条"))
    model.select(notes, grouped: false)
    await model.load(model.request)
    model.selectLibraryNote(from: [first, second])
    let initial = try #require(model.noteSession)
    #expect(initial.original.id == first.id && initial.mode == .preview)
    model.selectLibraryNote(from: [second, first])
    #expect(model.noteSession === initial)
    model.create(.notes)
    let blank = try #require(model.noteSession)
    #expect(blank.draft.expectedRevision == nil && blank.draft.values["body"] == "" && !blank.dirty)
    model.selectLibraryNote(from: [second, first])
    #expect(model.noteSession === blank)
    model.edit(first)
    let session = try #require(model.noteSession)
    session.draft.values["body"] = "正在编辑"
    model.edit(second)
    #expect(session.confirming && model.route.scroll == first.id)
    session.resolveLeave(discard: false)
    model.filterNotes { $0.noteTag = "其他" }
    #expect(session.confirming && model.route.noteTag == nil)
    session.resolveLeave(discard: false)
    #expect(model.noteSession === session && session.draft.values["body"] == "正在编辑")
    let saved = try #require(await session.save(in: workspace))
    model.finishNote(session, saved: saved)
    await model.load(model.request)
    model.selectLibraryNote(from: model.rows)
    #expect(model.noteSession === session && !session.dirty && model.route.detail == nil)
    #expect(session.draft.expectedRevision == saved.revision)
    model.edit(second)
    #expect(model.noteSession?.original.id == second.id)
    model.create(.notes)
    let newSession = try #require(model.noteSession)
    newSession.draft.values["body"] = "新笔记"
    let created = try #require(await newSession.save(in: workspace))
    #expect(created.noteKind == .quick && created.values["title"] == nil)
    #expect(created.title == "新笔记")
    model.finishNote(newSession, saved: created)
    #expect(model.noteSession === newSession && model.rows.first?.id == created.id)
    #expect(model.route.scroll == created.id && !newSession.dirty)
}

@Test @MainActor func noteFiltersSurviveBackAndClearTogether() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let notes = try #require(workspace.feature(.notes))
    let projects = try #require(workspace.feature(.projects))
    let project = try await workspace.save(projects.draft(text: "中文项目"))
    model.select(notes, grouped: false)
    model.route.noteProject = project.id.key
    model.route.noteTag = "访谈"
    model.route.noteKind = .quick
    model.route.tab = .pinned
    model.create(.notes)
    guard case .edit(var draft) = model.sheet else {
        Issue.record("未打开新笔记草稿")
        return
    }
    draft.values["body"] = "记录访谈"
    let note = try await workspace.save(draft)
    #expect(note.noteKind == .quick && note.pinned && note.projectID == project.id.key && note.tags == ["访谈"])
    model.route.scroll = note.id
    model.open(note)
    model.back()
    await model.load(model.request)
    #expect(model.route.scroll == note.id)
    #expect(model.route.noteTag == "访谈" && model.route.noteProject == project.id.key)
    #expect(model.route.noteKind == .quick)
    #expect(model.route.tab == .pinned && model.route.hasFilters)
    model.route.clearFilters()
    #expect(model.route.feature == notes.id && model.route.tab == .all)
    #expect(model.route.noteKind == nil)
    #expect(!model.route.hasFilters && model.route.scroll == nil)
}

@Test @MainActor func emptyPageDistinguishesFiltersAndBoardGroups() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let board = try #require(workspace.feature(.board))
    let projects = try #require(workspace.feature(.projects))
    let tasks = try #require(workspace.feature(.tasks))
    model.select(board, grouped: true)
    var paused = projects.draft(text: "已暂停")
    paused.values["active"] = "0"
    model.rows = [try await workspace.save(paused)]
    #expect(model.emptyPage)
    model.rows.append(try await workspace.save(tasks.draft(text: "待整理")))
    #expect(!model.emptyPage)
    model.select(tasks, grouped: false)
    #expect(model.emptyPage)
    model.route.tab = .completed
    #expect(!model.emptyPage)
    model.route.clearFilters()
    #expect(model.emptyPage)
}

@Test @MainActor func emptyProjectTabsUseTheirOwnRecordsAndKeepProjectOnCreate() async throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let projects = try #require(workspace.feature(.projects))
    let project = try await workspace.save(projects.draft(text: "交付计划"))
    model.showProject(project, tab: .tasks)
    await model.load(model.request)
    #expect(model.emptyPage)
    for layout in [FeatureLayout.tasks, .notes, .bookmarks] {
        model.create(layout)
        guard case .edit(let draft) = model.sheet else {
            Issue.record("空页面未打开新建表单")
            return
        }
        #expect(draft.values["projectID"] == project.id.key.uuidString)
        model.sheet = nil
    }
    let tasks = try #require(workspace.feature(.tasks))
    let notes = try #require(workspace.feature(.notes))
    model.rows = [try await workspace.save(tasks.draft(text: "准备材料", project: project.id.key))]
    #expect(!model.emptyPage)
    model.route.tab = .resources
    #expect(model.emptyPage)
    model.rows.append(try await workspace.save(notes.draft(text: "交付说明", project: project.id.key)))
    #expect(!model.emptyPage)
    model.route.tab = .all
    model.rows = []
    #expect(!model.emptyPage)
}

@Test func emptyFiltersUseTheSameRowsAsTheList() {
    let record = WorkspaceRecord(id: RecordID("notes"), revision: 1, title: "会议记录", subtitle: "",
                                 values: ["tags": "Review", "pinned": "1"])
    var route = Route(feature: record.id.feature, tab: .pinned, noteTag: "review")
    #expect(route.filtered([record]) == [record])
    route.noteProject = UUID()
    #expect(route.filtered([record]).isEmpty)
    route.clearFilters()
    #expect(route.filtered([record]) == [record])
}

@Test @MainActor func compactHeadersFitLongFiltersAndSingleViewPages() throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    let metrics = Metrics(size: CGSize(width: 760, height: 540))
    let projects = try #require(workspace.feature(.projects))
    let longName = String(repeating: "访谈回顾与需求整理", count: 10)
    let project = WorkspaceRecord(id: RecordID(projects.id), revision: 1, title: longName, subtitle: "", values: ["active": "1"])
    model.projects = [project]
    for layout in [FeatureLayout.board, .today, .projects, .tasks, .inbox, .notes] {
        let feature = try #require(workspace.feature(layout))
        model.select(feature, grouped: false)
        if layout == .notes {
            model.route.noteProject = project.id.key
            model.route.noteTag = longName
        }
        let owner = feature.writer == nil ? try #require(workspace.feature(.tasks)) : feature
        model.rows = (0..<40).map { index in
            let draft = owner.draft(text: "\(longName) \(index)")
            return WorkspaceRecord(id: draft.id, revision: 1, title: longName, subtitle: "", values: draft.values)
        }
        let header = PageHeader(model: model, feature: feature, metrics: metrics, grouped: .constant(false))
        let size = NSHostingView(rootView: header.recallAppearance()).fittingSize
        #expect(size.width <= metrics.mainWidth)
        #expect(size.height == ([.today, .inbox, .notes].contains(layout) ? 56 : 100))
    }
}
