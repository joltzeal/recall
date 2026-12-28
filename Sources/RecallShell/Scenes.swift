import AppKit
import SwiftUI
import RecallContracts
import RecallDesignSystem

public struct RecallScenes: Scene {
    @State private var session = Session()
    @ShortcutPreference private var shortcuts
    @State private var commandHeld = false
    private let start: @Sendable () async throws -> Workspace
    @Environment(\.openWindow) private var openWindow

    private let application: RecallApplicationDelegate

    public init(application: RecallApplicationDelegate = RecallApplicationDelegate(),
                start: @escaping @Sendable () async throws -> Workspace) {
        self.application = application
        self.start = start
    }

    @ViewBuilder private var mainContent: some View {
        if let workspace = session.workspace {
            WorkspaceView(workspace: workspace, quickEntry: $session.quickEntry,
                          externalChange: session.externalChange, commandHeld: commandHeld,
                          shortcutAvailable: session.shortcutAvailable, clipAvailable: session.clipAvailable,
                          credentialRequest: $session.credentialRequest, credentials: session.credentials?.desk,
                          activatePlugins: { [weak session] in session?.activatePlugins($0) ?? (nil, nil) },
                          settingsRequested: $session.settingsRequested,
                          showCapture: { session.capture() }, webRequest: $session.requestedWebItem,
                          desk: session.desk,
                          openProject: DirectoryAccess.openProject, openDirectory: DirectoryAccess.open)
                .environment(\.countdownScheduler, session.countdown)
                .environment(\.updateRestart, UpdateRestart(check: session.checkForCapture, launch: AppRestart.launch))
                .environment(\.unavailableShortcuts, session.unavailableShortcuts)
                .environment(\.webNotice, session.webNotices.current)
                .environment(\.temporaryNoteShortcutAvailable, session.temporaryNoteAvailable)
        } else if let error = session.failure {
            EmptyState("exclamationmark.triangle", L10n.text("无法打开工作台"), hint: error, size: .page) {
                RecallButton(L10n.text("重试")) { session.startSession(using: start) }
            }
        } else {
            RecallLoading(L10n.text("正在打开 Recall"))
        }
    }

    private var workspaceContent: some View {
        mainContent
            .frame(minWidth: 760, minHeight: 540)
            .recallAppearance()
            .recallWindowChrome()
            .overlay { WindowAttachment(attach: application.attachMainWindow) }
            .environment(\.loginItem, session.loginItem)
            .environment(\.workspaceShortcutAvailable, session.workspaceShortcutAvailable)
            .modifier(CommandHints(held: $commandHeld, flags: shortcuts[.sidebar].flags))
            .onOpenURL { session.receive($0) }
            .recallAlert(L10n.text("任务回写"), message: $session.completionMessage)
            .onAppear {
                application.openWindow = { [openWindow] in openWindow(id: "main") }
                session.openWorkspace = application.showWorkspace
                application.receiveSelection = session.receiveSelection
                session.startSession(using: start)
            }
            .onChange(of: shortcuts) { _, updated in session.installShortcut(updated) }
    }

    public var body: some Scene {
        Window("Recall", id: "main") {
            workspaceContent
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 790)
        .commands { captureCommands }
        MenuBarExtra {
            statusPanel
        } label: {
            MenuBarPanel.statusIcon.accessibilityLabel("Recall")
        }
        .menuBarExtraStyle(.window)
    }

    private var statusPanel: some View {
        let settings: (() -> Void)? = session.workspace == nil ? nil : { showSettings() }
        return MenuBarPanel(groups: menuGroups, open: application.showWorkspace, settings: settings,
                            quit: { NSApp.terminate(nil) }, dismiss: { application.menuWindow?.close() })
            .environment(\.workspaceShortcutAvailable, session.workspaceShortcutAvailable)
            .overlay { WindowAttachment { application.menuWindow = $0 } }
    }

    private var captureCommands: some Commands {
        CommandGroup(replacing: .newItem) {
            RecallButton(session.shortcutAvailable ? L10n.text("快速记录  ") + shortcuts[.capture].hint : L10n.text("快速记录")) {
                session.capture()
                if session.workspace == nil { application.showWorkspace() }
            }
            RecallButton(session.temporaryNoteAvailable ? L10n.text("临时笔记  ") + shortcuts[.temporaryNote].hint : L10n.text("临时笔记")) {
                session.showTemporaryNote()
            }
        }
    }

    private func showSettings() {
        session.settingsRequested = true
        application.showWorkspace()
    }

    private typealias Item = MenuBarPanel.Item

    private var menuGroups: [[Item]] {
        guard session.workspace != nil else { return [] }
        var groups: [[Item]] = [[
            Item(L10n.text("随手记"), "Feather", hint: session.quickAvailable ? shortcuts[.quick].hint : nil) {
                session.capture(compact: true)
            },
            Item(L10n.text("快速记录"), "SquarePen", hint: session.shortcutAvailable ? shortcuts[.capture].hint : nil) { session.capture() },
            Item(L10n.text("截取屏幕区域…"), "viewfinder", hint: session.screenshotAvailable ? shortcuts[.screenshot].hint : nil,
                 perform: session.screenshot),
            Item(L10n.text("临时笔记"), "note.text", hint: session.temporaryNoteAvailable ? shortcuts[.temporaryNote].hint : nil,
                 perform: session.showTemporaryNote),
            Item(L10n.text("收藏当前网页"), "Bookmark", hint: session.browserAvailable ? shortcuts[.browser].hint : nil,
                 perform: session.bookmarkPage),
            Item(L10n.text("收集选文或剪贴板"), "doc.on.clipboard", hint: session.clipAvailable ? shortcuts[.clip].hint : nil,
                 perform: session.clip)
        ]]
        if session.credentials != nil {
            groups.append([
                Item(L10n.text("凭据库"), "key", hint: session.credentialsAvailable ? shortcuts[.credentials].hint : nil,
                     perform: session.showCredentials),
                Item(L10n.text("快速新建凭据"), "plus.rectangle", hint: session.newCredentialAvailable ? shortcuts[.newCredential].hint : nil) {
                    session.newCredential()
                }
            ])
        }
        if let desk = session.desk {
            groups.append(assistantItems(desk))
        }
        if !session.unavailableShortcuts.isEmpty {
            groups.append([Item(L10n.text("重新注册未生效的快捷键"), "arrow.clockwise") {
                session.installShortcut()
            }])
        }
        return groups
    }

    private func assistantItems(_ desk: AssistantDesk) -> [Item] {
        let muted = (desk.snapshot.book.settings.mutedUntil ?? .distantPast) > Date()
        var items = [
            Item(L10n.text("快捷交办"), "paperplane", hint: session.delegateAvailable ? shortcuts[.delegate].hint : nil,
                 perform: session.delegateWork),
            Item(L10n.text("助手消息"), "bubble.left.and.bubble.right",
                 hint: L10n.text("%@ 未读 · %@ 运行中", "\(desk.notifications.count)", "\(desk.running.count)")) {
                desk.show()
                application.showWorkspace()
            },
            Item(muted ? L10n.text("恢复助手通知") : L10n.text("暂停助手通知一小时"), muted ? "bell" : "bell.slash") {
                var book = desk.snapshot.book
                book.settings.mutedUntil = muted ? nil : Date().addingTimeInterval(3600)
                desk.perform(.save(book, token: nil))
            }
        ]
        for run in desk.notifications.prefix(5) {
            let title = desk.jobs.first { $0.id == run.job }?.name ?? "Recall"
            items.append(Item(title, "bubble.left", hint: run.needsMe ? L10n.text("需要你") : L10n.text("新成果")) {
                desk.show(run)
                application.showWorkspace()
            })
        }
        return items
    }
}

// Observe modifier changes only while the main window is key. SwiftUI's
// onModifierKeysChanged requires macOS 15, so use a local monitor on 14 too.
private struct CommandHints: ViewModifier {
    @Binding var held: Bool
    let flags: NSEvent.ModifierFlags
    @Environment(\.controlActiveState) private var active
    @State private var monitor: Any?

    func body(content: Content) -> some View {
        content
            .onChange(of: active == .key ? flags.rawValue : 0, initial: true) { _, value in
                stop()
                guard value != 0 else { return }
                monitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                    held = event.modifierFlags.intersection([.command, .shift, .option, .control]) == flags
                    return event
                }
            }
            .onDisappear(perform: stop)
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        held = false
    }
}
