import AppKit
import ApplicationServices
import RecallContracts
import RecallDesignSystem

@MainActor
enum ClipInput {
    static func draft(workspace: Workspace) throws -> Draft {
        if let selected = selectedText() { return try workspace.clippedDraft(text: selected) }
        let pasteboard = NSPasteboard.general
        guard !VaultClipboard.protected(pasteboard) else {
            throw WorkspaceError.invalid(L10n.text("已跳过剪贴板中的敏感内容。"))
        }
        if let text = pasteboard.string(forType: .string) ?? pasteboard.string(forType: .URL),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try workspace.clippedDraft(text: text)
        }
        if let image = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff),
           let owner = workspace.feature(.notes) {
            guard image.count <= 20 * 1024 * 1024 else {
                throw WorkspaceError.invalid(L10n.text("剪贴板图片超过 20 MB。"))
            }
            var draft = owner.draft()
            draft.image = image
            return draft
        }
        throw WorkspaceError.invalid(L10n.text("请先复制文字、链接或图片。"))
    }

    static func selectedText() -> String? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let target = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(target, 0.25)
        var element: CFTypeRef?
        guard AXUIElementCopyAttributeValue(target, kAXFocusedUIElementAttribute as CFString, &element) == .success,
              let element, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
        let focused = element as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, 0.25)
        var selection: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXSelectedTextAttribute as CFString, &selection) == .success,
              let text = selection as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return text
    }
}
