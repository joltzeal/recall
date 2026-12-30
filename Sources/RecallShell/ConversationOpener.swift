import AppKit
import ApplicationServices
import RecallContracts

enum ConversationOpener {
    static func link(for item: AgentConversation) -> URL? {
        let id = item.key.uuidString.lowercased()
        switch item.app {
        case .codex: return URL(string: "codex://threads/" + id)
        case .cursor: return URL(string: "cursor://anysphere.cursor-deeplink/agent?id=" + id)
        case .dsh: return dshWebURL(ProcessInfo.processInfo.environment["DSH_WEB_URL"])
        case .antigravity: return nil
        }
    }

    static func dshWebURL(_ configured: String?) -> URL {
        if let configured, let url = URL(string: configured),
           ["http", "https"].contains(url.scheme?.lowercased()),
           ["127.0.0.1", "localhost", "[::1]"].contains(url.host?.lowercased()),
           url.user == nil, url.password == nil, url.query == nil, url.fragment == nil {
            return url
        }
        return URL(string: "http://127.0.0.1:3080/")!
    }

    @MainActor static func application(_ source: ConversationApp) -> URL? {
        let target: ProjectApplication = switch source {
        case .codex: .codex
        case .antigravity: .antigravity
        case .cursor: .cursor
        case .dsh: .dsh
        }
        return DirectoryAccess.applicationURL(target)
    }

    @MainActor static func open(_ item: AgentConversation) async throws {
        if item.app == .dsh {
            // dsh Web restores dsh.sessions.current in the browser, not from a URL path.
            guard let url = link(for: item), NSWorkspace.shared.open(url) else {
                throw WorkspaceError.invalid(L10n.text("无法在浏览器中打开 dsh。"))
            }
            if AXIsProcessTrusted(), let browser = NSWorkspace.shared.urlForApplication(toOpen: url) {
                Task { await locateInBrowser(item, url: url, browser: browser) }
            }
            return
        }
        guard let app = application(item.app) else {
            throw WorkspaceError.invalid(L10n.text("未找到 %@ 桌面应用。", item.app.label))
        }
        if let url = link(for: item) {
            _ = try await NSWorkspace.shared.open([url], withApplicationAt: app, configuration: .init())
            return
        }
        let client: NSRunningApplication
        if item.app == .antigravity, let directory = item.directory,
           let project = await Task.detached(priority: .userInitiated, operation: {
               try? AntigravityProject.link(for: URL(fileURLWithPath: directory, isDirectory: true))
           }).value {
            client = try await NSWorkspace.shared.open([project], withApplicationAt: app, configuration: .init())
        } else {
            client = try await NSWorkspace.shared.openApplication(at: app, configuration: .init())
        }
        guard AXIsProcessTrusted() else {
            throw WorkspaceError.invalid(L10n.text("已打开 %@。请在系统设置中允许 Recall 使用辅助功能来定位对话。", item.app.label))
        }
        let pid = client.processIdentifier
        let deadline = ContinuousClock.now + .seconds(3)
        for delay in [100, 350, 750, 1000] {
            try await Task.sleep(for: .milliseconds(delay))
            guard !client.isTerminated, client.isActive, ContinuousClock.now < deadline else { break }
            let located = await Task.detached(priority: .userInitiated) {
                Self.selectConversation(pid: pid, item: item, deadline: deadline)
            }.value
            if located { return }
        }
        throw WorkspaceError.invalid(L10n.text("已打开 %@，请展开会话列表后重试。", item.app.label))
    }

    @MainActor private static func locateInBrowser(_ item: AgentConversation, url: URL, browser: URL) async {
        let deadline = ContinuousClock.now + .seconds(3)
        for delay in [250, 500, 1000] {
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let app = NSWorkspace.shared.frontmostApplication, app.bundleURL == browser else { return }
            let pid = app.processIdentifier
            let located = await Task.detached(priority: .userInitiated) {
                selectConversation(pid: pid, item: item, deadline: deadline, page: url)
            }.value
            if located { return }
        }
    }

    // Only press an identified navigation item. Never press a content button or
    // send keyboard events to the frontmost window.
    private static func selectConversation(pid: pid_t, item: AgentConversation, deadline: ContinuousClock.Instant,
                                           page: URL? = nil) -> Bool {
        let client = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(client, 0.15)
        func value(_ node: AXUIElement, _ attribute: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, attribute as CFString, &result) == .success else { return nil }
            return result
        }
        func activate(_ node: AXUIElement) -> Bool {
            AXUIElementPerformAction(node, kAXPressAction as CFString) == .success ||
            AXUIElementSetAttributeValue(node, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success
        }
        func children(_ node: AXUIElement) -> [AXUIElement] {
            value(node, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        func descendant(_ target: String, of parent: AXUIElement) -> AXUIElement? {
            var queue = children(parent)
            var index = 0
            while index < queue.count && index < 400 && ContinuousClock.now < deadline {
                let node = queue[index]
                index += 1
                let role = value(node, kAXRoleAttribute) as? String
                if role == target { return node }
                if role != "AXWebArea" && role != "AXToolbar" { queue += children(node) }
            }
            return nil
        }
        // Only the session tree in the focused dsh tab can supply browser actions.
        var root = client
        if let page {
            guard let window = value(client, kAXFocusedWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID(),
                  let web = descendant("AXWebArea", of: window as! AXUIElement),
                  value(web, kAXURLAttribute) as? URL == page,
                  let tree = descendant("AXOutline", of: web) else { return false }
            root = tree
        }
        let identifier = item.key.uuidString.lowercased()
        let roles = page == nil ? ["AXRow", "AXLink", "AXListItem", "AXRadioButton", "AXTab"] : ["AXRow"]
        var candidates = [AXUIElement]()
        var queue = [(root, false)]
        var index = 0
        while index < queue.count {
            guard ContinuousClock.now < deadline, queue.count <= 1200 else { return false }
            let (node, navigation) = queue[index]
            index += 1
            guard let role = value(node, kAXRoleAttribute) as? String else { continue }
            let list = navigation || ["AXList", "AXOutline", "AXTabGroup", "AXBrowser"].contains(role)
                || (role == "AXGroup" && value(node, kAXSubroleAttribute) as? String == "AXLandmarkNavigation")
            if list && roles.contains(role) {
                let id = value(node, kAXIdentifierAttribute) as? String ?? ""
                let url = value(node, kAXURLAttribute) as? URL
                if id.lowercased().contains(identifier) || url?.lastPathComponent.lowercased() == identifier {
                    return activate(node)
                }
                let label = value(node, kAXTitleAttribute) as? String ?? value(node, kAXDescriptionAttribute) as? String
                // Browsers can expose the timestamp alongside the title in the row's accessible name.
                let titleChild = page != nil && children(node).contains { child in
                    value(child, kAXRoleAttribute) as? String == "AXStaticText" &&
                    value(child, kAXValueAttribute) as? String == item.title
                }
                if item.title.count < 160, label == item.title || titleChild { candidates.append(node) }
            }
            if ["AXTextArea", "AXTextField", "AXMenuBar", "AXToolbar"].contains(role) { continue }
            queue += children(node).map { ($0, list) }
        }
        return candidates.count == 1 && activate(candidates[0])
    }
}
