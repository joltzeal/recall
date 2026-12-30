import AppKit
import SwiftUI
import Testing
import RecallComposition
import RecallContracts
import RecallPlatform
@testable import RecallDesignSystem

@Test func sidebarNameCountsComposedCharactersAndRestoresDefault() {
    #expect(WorkspacePreferences.sidebarTitle("  \n") == L10n.text("工作台"))
    #expect(WorkspacePreferences.sidebarTitle("  我的👨‍👩‍👧‍👦工作室") == "我的👨‍👩‍👧‍👦工作")
}

@Test func shortcutChangesPreserveExistingPreferencesAndRejectCollisions() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("Y", forKey: "recall.credentials.shortcut")
    defaults.set("", forKey: "recall.browser.key")
    var shortcuts = ShortcutMap(legacy: defaults)
    #expect(shortcuts[.credentials].hint == "⌥⌘Y")
    #expect(shortcuts[.newCredential].hint == "⌥⌘K")
    #expect(!shortcuts[.browser].enabled)
    #expect(shortcuts.set(shortcuts[.clip], for: .capture) == false)
    #expect(shortcuts.set(.init("⌘", "V"), for: .search) == false)
    #expect(shortcuts.set(.init("⌘", "9"), for: .settings) == false)
    #expect(shortcuts.set(.init("⌃⌘", "1–9"), for: .sidebar) == true)
    #expect(shortcuts.set(.init("⌃⌘", "3"), for: .workspace) == false)
    #expect(shortcuts.set(.init("⌃⌘", "D"), for: .workspace) == true)
    #expect(shortcuts.set(.init("⌘", "."), for: .cancel) == true)
    #expect(shortcuts.set(.init("⌥⌘", ""), for: .clip) == true)
    defaults.set(shortcuts.rawValue, forKey: ShortcutMap.preference)
    let saved = try #require(defaults.string(forKey: ShortcutMap.preference))
    #expect(ShortcutMap(rawValue: saved) == shortcuts)
    for action in ShortcutAction.allCases {
        #expect(ShortcutMap().available(action.standard, for: action))
    }
}

@Test @MainActor func shortcutChangesReachMountedButtons() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var submissions = 0
    let view = RecallSubmitButton(title: "保存") { submissions += 1 }.recallAppearance().defaultAppStorage(defaults)
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 240, height: 80),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    func press(_ key: String, code: UInt16) throws -> Bool {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        return host.performKeyEquivalent(with: event)
    }
    host.layoutSubtreeIfNeeded()
    #expect(try press("\r", code: 36))
    var shortcuts = ShortcutMap()
    try #require(shortcuts.set(.init("⌘", "L"), for: .submit) == true)
    defaults.set(shortcuts.rawValue, forKey: ShortcutMap.preference)
    try await Task.sleep(for: .milliseconds(80))
    host.layoutSubtreeIfNeeded()
    #expect(try !press("\r", code: 36))
    #expect(try press("l", code: 37))
    #expect(submissions == 2)
}

@Test func settingsPagesFollowTheWorkspaceAndSearchChineseOptions() throws {
    let magpie = ConfiguredMagpie()
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: magpie, decision: magpie)
    let pages = SettingsPage.pages(in: workspace, hasAssistant: true)
    #expect(Set(pages.map(\.id)).count == pages.count)
    for feature in workspace.features {
        #expect(pages.contains { $0.id == .module(feature.layout) && $0.title == feature.title })
    }
    #expect(pages.filter { $0.matches("  未安排  ") }.map(\.id) == [.module(.plan)])
    #expect(pages.filter { $0.matches("收藏 pdf") }.map(\.id) == [.module(.bookmarks)])
    let bookmarks = try #require(pages.first { $0.id == .module(.bookmarks) })
    #expect(bookmarks.destination(for: "收藏 pdf") == .processing)
    #expect(bookmarks.destination(for: "AI 样本") == .collectionAI)
    #expect(bookmarks.destination(for: "堆叠") == .imports)
    #expect(pages.filter { $0.matches("通知") }.map(\.id) == [.assistant])
    #expect(pages.filter { $0.matches("开机自启") }.map(\.id) == [.general])
    #expect(pages.filter { $0.matches("登录项") }.map(\.id) == [.general])
    #expect(pages.filter { $0.matches("全局 主窗口") }.map(\.id) == [.shortcuts])
    #expect(pages.filter { $0.matches("magpie") }.map(\.id) == [.general])
    #expect(pages.first { $0.matches("Jev") }?.destination(for: "Jev") == .models)
    #expect(pages.first { $0.id == .web }?.destination(for: "自动关联") == .decision)
    #expect(!pages.contains { $0.matches("Jev 密钥") })
    let projects = pages.filter { $0.matches("项目") }
    #expect(SettingsPage.preferred(in: projects, for: "项目", selection: .general)?.id == .module(.projects))
    #expect(!pages.contains { $0.matches("无匹配设置") })
    let minimal = SettingsPage.pages(in: try Workspace([]), hasAssistant: false)
    var expected: [SettingsPage.ID] = [.general, .updates, .colors, .shortcuts, .plugins]
    #if DEBUG
    expected.append(.components)
    #endif
    #expect(minimal.map(\.id) == expected)
    for query in ["软件更新", "在线更新", "检查更新", "安装并重启", "当前版本", "GitHub Releases", "software updates"] {
        #expect(minimal.filter { $0.matches(query) }.map(\.id) == [.updates])
    }
    for query in ["添加插件文件", "凭据库", "站点面板", "Nexus Vault", "插件 权限"] {
        #expect(pages.filter { $0.matches(query) }.map(\.id) == [.plugins])
    }
    #expect(!pages.contains { $0.matches("新建待办草稿") || $0.matches("新建项目草稿") })
    for query in ["配色方案", "项目配色", "外观 主题", "松石", "aquarium"] {
        #expect(pages.filter { $0.matches(query) }.map(\.id) == [.colors])
    }
    #if DEBUG
    #expect(pages.first { $0.id == .components }?.section == L10n.text("开发"))
    #expect(pages.filter { $0.matches("组件预览") }.map(\.id) == [.components])
    #expect(pages.filter { $0.matches("下拉 菜单") }.map(\.id) == [.components])
    #expect(pages.filter { $0.matches("alert") }.map(\.id) == [.components])
    #expect(pages.filter { $0.matches("Toast 提示") }.map(\.id) == [.components])
    #expect(pages.filter { $0.matches("动效 音效") }.map(\.id) == [.components])
    #else
    #expect(!pages.contains { $0.section == L10n.text("开发") || $0.matches("组件预览") || $0.matches("Gallery") })
    #endif
    #expect(pages.first { $0.matches("操作音效") }?.destination(for: "操作音效") == .feedback)
}

@Test func builtInPalettesHaveStableIDsAndSearchableSwatches() {
    let presets = ColorPreset.builtins
    #expect(Set(presets.map(\.id)).count == presets.count)
    #expect(ColorPreset.matching("   ").map(\.id) == presets.map(\.id))
    #expect(ColorPreset.matching("  默认 ").map(\.id) == [ColorPreset.graphite.id])
    #expect(ColorPreset.matching("松石").map(\.id) == ["turquoise"])
    #expect(ColorPreset.matching("NIGHT tokyo").map(\.id) == ["tokyo-night"])
    #expect(ColorPreset.matching("未知主题").isEmpty)
    #expect(ColorPreset.selected("removed").id == ColorPreset.graphite.id)
    var environment = EnvironmentValues()
    for preset in presets {
        environment.recallTheme = preset
        #expect(ColorPreset.selected(preset.id).id == preset.id)
        #expect(preset.swatches.count == 6)
        #expect(Palette.surface.resolve(in: environment) == preset.swatches[0])
        #expect(Palette.focus.resolve(in: environment) == preset.swatches[1])
        #expect(DashboardTheme.mint.resolve(in: environment) == preset.swatches[2])
        #expect(Palette.warning.resolve(in: environment) == preset.swatches[3])
        #expect(Palette.ink.resolve(in: environment) == preset.swatches[5])
        #expect(AssistantTheme.markdown(preset, animate: false).paragraphStyle.textColor == Palette.ink.resolve(in: environment))
    }
}

@Test @MainActor func switchingPaletteRefreshesOpenEditorsAndRestoresOnReopen() async throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set("missing", forKey: ColorPreference.key)

    let note = TemporaryNote()
    note.text = "草稿"
    let host = NSHostingView(rootView: TemporaryNoteView(note: note, setPinned: { _ in }, discard: {})
        .defaultAppStorage(defaults))
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: host.fittingSize),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    host.layoutSubtreeIfNeeded()
    let editor = try #require(note.commands.editor)
    #expect(editor.insertionPointColor == NSColor(ColorPreset.graphite.focus))
    let selection = NSRange(location: 1, length: 1)
    editor.setSelectedRange(selection)
    let next = ColorPreset.selected("amber")
    defaults.set(next.id, forKey: ColorPreference.key)
    let deadline = ContinuousClock.now + .seconds(2)
    while editor.insertionPointColor != NSColor(next.focus), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
        host.layoutSubtreeIfNeeded()
    }
    #expect(note.commands.editor === editor)
    #expect(editor.string == note.text && editor.selectedRange() == selection)
    #expect(editor.insertionPointColor == NSColor(next.focus))

    let reopened = try #require(UserDefaults(suiteName: suite))
    let other = TemporaryNote()
    let restored = NSHostingView(rootView: TemporaryNoteView(note: other, setPinned: { _ in }, discard: {})
        .defaultAppStorage(reopened))
    window.contentView = restored
    restored.layoutSubtreeIfNeeded()
    #expect(other.commands.editor?.insertionPointColor == NSColor(next.focus))
}

@Test @MainActor func loginItemUsesSystemStatusAndRecoversFromFailure() {
    var system = LoginItemSettings.Status.disabled
    var updates = [Bool]()
    var opened = false
    var fail = false
    let item = LoginItemSettings(read: { system }, update: { enabled in
        updates.append(enabled)
        if fail { throw WorkspaceError.unavailable }
        system = enabled ? .enabled : .disabled
    }, openSettings: { opened = true })

    item.setEnabled(true)
    item.setEnabled(true)
    #expect(item.status == .enabled && updates == [true])
    fail = true
    item.setEnabled(false)
    #expect(item.status == .enabled && item.issue != nil)
    fail = false
    item.setEnabled(false)
    #expect(item.status == .disabled && item.issue == nil)
    system = .requiresApproval
    item.refresh()
    #expect(item.status == .requiresApproval)
    item.setEnabled(true)
    #expect(opened && updates == [true, false, false])
    system = .enabled
    item.refresh()
    #expect(item.status == .enabled)
    system = .unavailable
    item.setEnabled(true)
    #expect(item.status == .unavailable && updates.count == 3)

    let unchanged = LoginItemSettings(read: { .disabled }, update: { _ in }, openSettings: {})
    unchanged.setEnabled(true)
    #expect(unchanged.status == .disabled && unchanged.issue != nil)
}

@Test @MainActor func settingsRestoreStartupAndKeepFiltersLocalToEachList() async throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let projects = try #require(workspace.feature(.projects))
    var draft = projects.draft(text: "置顶项目")
    draft.values["pinned"] = "1"
    let pinned = try await workspace.save(draft)
    let tasks = try #require(workspace.feature(.tasks))
    let task = try await workspace.save(tasks.draft(text: "整理资料"))
    let done = try await workspace.save(tasks.draft(text: "备份资料"))
    _ = try await workspace.save(done.changingStage(to: .completed))
    let original = Workbench(workspace, defaults: defaults)
    await original.load(original.request)
    #expect(original.current?.id == pinned.id)

    defaults.set(tasks.id.value, forKey: WorkspacePreferences.startupKey)
    let taskFilter = try #require(ModuleFilter(.tasks))
    let projectFilter = try #require(ModuleFilter(.projects))
    defaults.set(PageTab.pending.rawValue, forKey: taskFilter.key)
    defaults.set(PageTab.active.rawValue, forKey: projectFilter.key)
    let reopened = Workbench(workspace, defaults: try #require(UserDefaults(suiteName: suite)))
    await reopened.load(reopened.request)
    #expect(reopened.active?.layout == .tasks && reopened.route.tab == .pending)
    #expect(reopened.route.filtered(reopened.rows).map(\.id) == [task.id])
    reopened.route.tab = .completed
    reopened.open(done)
    reopened.back()
    #expect(reopened.route.tab == .completed)
    reopened.select(projects, grouped: false)
    #expect(reopened.route.tab == .active)
    reopened.select(tasks, grouped: false)
    #expect(reopened.route.tab == .pending)
    defaults.set(PageTab.pinned.rawValue, forKey: taskFilter.key)
    reopened.select(tasks, grouped: false)
    #expect(reopened.route.tab == .all)
    defaults.set("removed", forKey: WorkspacePreferences.startupKey)
    let fallback = Workbench(workspace, defaults: defaults)
    await fallback.load(fallback.request)
    #expect(fallback.current?.id == pinned.id)
}

@Test @MainActor func updateRestartWaitsForDrafts() throws {
    let workspace = try Composition.assemble(Composition.builtins, file: nil)
    let model = Workbench(workspace)
    #expect(!model.hasUnfinishedWork)
    model.quickInput.text = "草稿"
    #expect(model.hasUnfinishedWork)
    model.quickInput.text = ""
    let notes = try #require(workspace.feature(.notes))
    model.sheet = .edit(notes.draft(text: "未保存的笔记"))
    #expect(model.hasUnfinishedWork)
    let desk = AssistantDesk(workspace: workspace, service: try #require(workspace.assistant))
    #expect(!desk.hasUnfinishedWork)
    let input = desk.inputFor(UUID(), quick: true)
    input.text = "待发送"
    #expect(desk.hasUnfinishedWork)
    input.text = ""
    #expect(!desk.hasUnfinishedWork)
}

@Test @MainActor func settingsPanelFitsWorkspaceSizes() async throws {
    _ = NSApplication.shared
    let magpie = ConfiguredMagpie()
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: magpie, decision: magpie)
    let model = Workbench(workspace)
    let desk = AssistantDesk(workspace: workspace, service: try #require(workspace.assistant))
    let pages = SettingsPage.pages(in: workspace, hasAssistant: true)
    let login = LoginItemSettings(read: { .requiresApproval }, update: { _ in }, openSettings: {})
    login.refresh()
    for size in [CGSize(width: 760, height: 540), CGSize(width: 1015, height: 800), CGSize(width: 1280, height: 800)] {
        let metrics = Metrics(size: size)
        #expect(metrics.settingsSize.width < size.width && metrics.settingsSize.height < size.height)
        for page in pages {
            await Task.yield()
            let root = WorkspaceSheet(item: .preferences(page.id), model: model,
                                      grouped: .constant(false), shortcutAvailable: true, clipAvailable: false,
                                      metrics: metrics, desk: desk).recallAppearance()
                .environment(\.loginItem, login)
                .environment(\.workspaceShortcutAvailable, false)
            let host = NSHostingView(rootView: root)
            #expect(host.fittingSize == metrics.settingsSize)
            host.frame.size = metrics.settingsSize
            host.layoutSubtreeIfNeeded()
            func check(_ view: NSView) {
                if let scroll = view as? NSScrollView, let document = scroll.documentView {
                    #expect(document.bounds.width <= scroll.contentSize.width + 1)
                }
                for child in view.subviews { check(child) }
            }
            check(host)
        }
    }
}

@Test @MainActor func installedPluginSettingsFitSmallWorkspace() async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let workspace = try Composition.assemble(Composition.builtins, file: folder.appending(path: "test.sqlite"))
    let host = try #require(workspace.externalPlugins)
    let model = Workbench(workspace)
    let metrics = Metrics(size: CGSize(width: 760, height: 540))
    let width = metrics.settingsSize.width - metrics.settingsSidebar - metrics.inset * 2 - 1
    for kind in [HostPlugin.credentials, .sites] {
        let plugin = try await host.install(host.inspect(hostPluginFile(kind)), replacing: nil)
        await model.refreshPlugins()
        let root = PluginManagement(model: model, host: host, plugin: plugin, back: {})
            .frame(width: width).recallAppearance()
        let view = NSHostingView(rootView: root)
        #expect(view.fittingSize.width <= width + 1)
        #expect(view.fittingSize.height > ControlMetrics.titleBar)
    }
}

@Test @MainActor func settingsCollectionAIEntryScrollsToSamplingSection() async throws {
    _ = NSApplication.shared
    let workspace = try Composition.assemble(Composition.builtins, file: nil, ai: ConfiguredMagpie())
    let model = Workbench(workspace)
    let metrics = Metrics(size: CGSize(width: 760, height: 540))
    let root = WorkspaceSheet(item: .preferences(.module(.bookmarks), anchor: .collectionAI),
                              model: model, grouped: .constant(false),
                              shortcutAvailable: true, clipAvailable: true, metrics: metrics, desk: nil)
        .recallAppearance()
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: metrics.settingsSize),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    defer { window.contentView = nil }
    func hasScrolled(_ view: NSView) -> Bool {
        if let scroll = view as? NSScrollView, scroll.bounds.width > metrics.settingsSidebar {
            return scroll.documentVisibleRect.minY > 0
        }
        return view.subviews.contains(where: hasScrolled)
    }
    let deadline = ContinuousClock.now + .seconds(2)
    repeat {
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(10))
    } while !hasScrolled(host) && ContinuousClock.now < deadline
    #expect(hasScrolled(host))
}
