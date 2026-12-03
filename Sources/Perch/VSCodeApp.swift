import AppKit
import ApplicationServices
import PerchCore

/// VS Code hands an extension's link to the window in front, so the session's folder comes first ([spike](../../docs/spikes/vscode.md)).
enum VSCodeApp {
    /// `exact` when a window was already open on its folder, no other folder has that name, and no "Allow ... URI?" dialog comes: the chat in focus is not read.
    nonisolated static func open(folder: String, agent: String, link: URL?) -> (opened: Bool, exact: Bool) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: VSCode.bundle) else { return (false, false) }
        let name = URL(fileURLWithPath: folder).lastPathComponent
        let wasOpen = windowTitles().contains { VSCode.shows(title: $0, folder: name) }
        let config = NSWorkspace.OpenConfiguration(); config.activates = true
        NSWorkspace.shared.open([URL(fileURLWithPath: folder)], withApplicationAt: app, configuration: config)
        guard let link else { return (true, false) }
        let shown = waitForWindow(named: name)
        guard shown || !AXIsProcessTrusted() else { return (true, false) }
        NSWorkspace.shared.open([link], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        let user = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Code/User")
        return (true, shown && wasOpen && !VSCode.sharesItsName(folder: folder, workspaceStorage: user.appendingPathComponent("workspaceStorage"))
            && VSCode.opensWithoutAsking(agent: agent, state: user.appendingPathComponent("globalStorage/state.vscdb")))
    }

    /// The editor whose extension host runs this process (or an ancestor of it), as a bundle id.
    nonisolated static func editor(of pid: pid_t) -> String? {
        var pid = pid, path = [CChar](repeating: 0, count: 4096)
        for _ in 0..<6 {
            if proc_pidpath(pid, &path, UInt32(path.count)) > 0, let app = VSCode.editorApp(ofExtensionHost: String(cString: path)) {
                return Bundle(path: app)?.bundleIdentifier
            }
            guard let up = LiveSessions.parent(of: pid), up > 1 else { return nil }
            pid = up
        }
        return nil
    }

    nonisolated private static func windowTitles() -> [String] {
        guard AXIsProcessTrusted(), let running = NSRunningApplication.runningApplications(withBundleIdentifier: VSCode.bundle).first else { return [] }
        let ax = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 1)
        let windows = ConductorApp.attr(ax, kAXWindowsAttribute) as? [AXUIElement] ?? []
        return windows.compactMap { ConductorApp.attr($0, kAXTitleAttribute) as? String }
    }

    nonisolated private static func waitForWindow(named name: String) -> Bool {
        guard AXIsProcessTrusted() else { Thread.sleep(forTimeInterval: 2); return false }
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == VSCode.bundle {
                let ax = AXUIElementCreateApplication(front.processIdentifier)
                AXUIElementSetMessagingTimeout(ax, 1)
                if let window = ConductorApp.attr(ax, kAXFocusedWindowAttribute), CFGetTypeID(window) == AXUIElementGetTypeID(),
                   let title = ConductorApp.attr(window as! AXUIElement, kAXTitleAttribute) as? String, VSCode.shows(title: title, folder: name) { return true }
            }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }
}
