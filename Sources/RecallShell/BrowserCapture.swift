import AppKit
import RecallContracts

struct BrowserCapture: Sendable {
    let address: String
    let title: String
    let excerpt: String?

    static func script(for bundle: String) -> String? {
        let properties: String
        switch bundle {
        case "com.apple.Safari", "com.apple.SafariTechnologyPreview":
            properties = "tell current tab of front window to return {URL, name}"
        case "com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser",
             "company.thebrowser.Browser", "company.thebrowser.dia":
            properties = "tell active tab of front window to return {URL, title}"
        default: return nil
        }
        return """
        with timeout of 3 seconds
            tell application id "\(bundle)"
                if (count of windows) is 0 then return {}
                \(properties)
            end tell
        end timeout
        """
    }

    @MainActor
    static func current() throws -> Self {
        guard let app = NSWorkspace.shared.frontmostApplication, let bundle = app.bundleIdentifier,
              let source = script(for: bundle) else {
            throw WorkspaceError.invalid(L10n.text("当前浏览器无法直接取址，请粘贴网址。"))
        }
        let excerpt = UserDefaults.standard.bool(forKey: "recall.browser.excerpt") ? ClipInput.selectedText() : nil
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        let browser = app.localizedName ?? L10n.text("浏览器")
        if error?[NSAppleScript.errorNumber] as? Int == -1743 {
            throw WorkspaceError.invalid(L10n.text("请在「系统设置 → 隐私与安全性 → 自动化 → Recall」中允许访问%@，然后重试。", "\(browser)"))
        }
        guard error == nil, let result else {
            throw WorkspaceError.invalid(L10n.text("未能读取%@ 的当前标签页，请重试或粘贴网址。", "\(browser)"))
        }
        guard result.numberOfItems == 2, let address = result.atIndex(1)?.stringValue,
              let link = CapturedLink(address), link.address == address else {
            throw WorkspaceError.invalid(L10n.text("请在%@ 中打开一个 HTTP(S) 网页后重试。", "\(browser)"))
        }
        return Self(address: address, title: result.atIndex(2)?.stringValue ?? "", excerpt: excerpt)
    }

    func draft(in workspace: Workspace) throws -> Draft {
        var draft = try workspace.capture(address, kind: .bookmarks)
        draft.values["captureBrowserURL"] = address
        draft.values["browserTitle"] = String(title.prefix(300))
        draft.values["excerpt"] = excerpt.map { ContextManager.fit($0, bytes: 24_000) }
        draft.values["thought"] = ""
        return draft
    }
}
