import AppKit
import ApplicationServices
import PerchCore

/// A session in VS Code's Claude Code or Codex extension: its folder's window first, then the extension's link to the session,
/// which VS Code hands to the window in front ([spike](../../docs/spikes/vscode.md)).
enum VSCodeApp {
    /// True once the link was sent. Blocks while VS Code opens the folder.
    nonisolated static func open(folder: String, link: URL?) -> Bool {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: VSCode.bundle) else { return false }
        let config = NSWorkspace.OpenConfiguration(); config.activates = true
        NSWorkspace.shared.open([URL(fileURLWithPath: folder)], withApplicationAt: app, configuration: config)
        guard let link else { return false }
        waitForWindow(named: URL(fileURLWithPath: folder).lastPathComponent)
        NSWorkspace.shared.open(link)
        return true
    }

    /// Until VS Code is in front with a window whose title names the folder; without Accessibility, a moment for it to come up.
    nonisolated private static func waitForWindow(named name: String) {
        guard AXIsProcessTrusted() else { Thread.sleep(forTimeInterval: 2); return }
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == VSCode.bundle {
                let ax = AXUIElementCreateApplication(front.processIdentifier)
                AXUIElementSetMessagingTimeout(ax, 1)
                if let window = ConductorApp.attr(ax, kAXFocusedWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID(),
                   (ConductorApp.attr(window as! AXUIElement, kAXTitleAttribute) as? String)?.contains(name) == true { return }
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }
}
