import AppKit
import ApplicationServices
import PerchCore

/// Claude Duet's window, through Accessibility. No link opens a channel, so Pick up chooses the channel's row in the
/// sidebar; the window's title names the channel it shows ("Everything" for the main one).
/// Sidebar (Claude Duet 1.261214): `AXOutline` "Sidebar" with a row per channel, its text the name and then its states
/// ("business, New activity", "money, Unsent draft"); `AXOutline` "Top of sidebar" holds "Everything". The reply box is
/// `AXTextArea` "Message Claude Duet".
enum DuetWindow {
    nonisolated static let bundle = "com.anthropic.aibo.macOS"

    /// The channel Duet's window shows, by its title. Nil when Duet is not running, has no window, or Perch has no Accessibility.
    nonisolated static func shown() -> String? {
        guard AXIsProcessTrusted(), let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { return nil }
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.25)
        return window(ax).flatMap(title)
    }

    /// Brings Duet forward on this channel. True when its window then shows the channel with its reply box empty and
    /// focused, so a reply typed next goes to this channel and nothing else goes out with it. Blocks for up to a few seconds.
    nonisolated static func open(channel name: String) -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first
        if let running { running.activate() }
        else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        } else { return false }
        guard AXIsProcessTrusted() else { return false }
        // A Duet just started takes a moment to have a process, then a window with its sidebar filled in.
        var ax: AXUIElement?
        guard waitFor(running == nil ? 12 : 3, {
            guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first else { return false }
            let e = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(e, 1)
            guard let w = window(e), row(name, in: w) != nil || title(w) == name else { return false }
            ax = e; return true
        }), let ax, let w = window(ax) else { return false }
        if title(w) != name {
            guard let r = row(name, in: w) else { return false }
            // A row is chosen the way a click chooses it: selected in its outline.
            if AXUIElementSetAttributeValue(r, kAXSelectedAttribute as CFString, kCFBooleanTrue) != .success,
               let outline = ConductorApp.attr(r, kAXParentAttribute) {
                AXUIElementSetAttributeValue(outline as! AXUIElement, kAXSelectedRowsAttribute as CFString, [r] as CFArray)
            }
            guard waitFor(3, { window(ax).flatMap(title) == name }) else { return false }
        }
        guard let w = window(ax), let box = ConductorApp.first(in: [w], { role($0) == "AXTextArea" && ConductorApp.attr($0, kAXDescriptionAttribute) as? String == "Message Claude Duet" }) else { return false }
        // Words left in the box would go out with the reply.
        guard ((ConductorApp.attr(box, kAXValueAttribute) as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        AXUIElementSetAttributeValue(box, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        return waitFor(1) { ConductorApp.attr(box, kAXFocusedAttribute) as? Bool == true }
    }

    /// The one sidebar row for this channel: its text is the name, or the name and then its states. Nil when two rows fit.
    nonisolated private static func row(_ name: String, in window: AXUIElement) -> AXUIElement? {
        var rows: [AXUIElement] = []
        var queue = [window], seen = 0
        while !queue.isEmpty, seen < 600 {
            let e = queue.removeFirst(); seen += 1
            let r = role(e)
            if r == "AXScrollArea", ConductorApp.attr(e, kAXDescriptionAttribute) as? String == "Messages" { continue }   // never into the chat
            if r == "AXRow" {
                let text = ConductorApp.first(in: [e], limit: 12) { role($0) == "AXStaticText" }.flatMap { ConductorApp.attr($0, kAXValueAttribute) as? String }
                if let text, text == name || text.hasPrefix(name + ", ") { rows.append(e) }
                continue
            }
            queue.append(contentsOf: (ConductorApp.attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [])
        }
        return rows.count == 1 ? rows[0] : nil
    }

    nonisolated private static func window(_ ax: AXUIElement) -> AXUIElement? {
        if let w = ConductorApp.attr(ax, kAXMainWindowAttribute) { return (w as! AXUIElement) }
        return (ConductorApp.attr(ax, kAXWindowsAttribute) as? [AXUIElement])?.first
    }
    nonisolated private static func title(_ e: AXUIElement) -> String? { (ConductorApp.attr(e, kAXTitleAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 } }
    nonisolated private static func role(_ e: AXUIElement) -> String? { ConductorApp.attr(e, kAXRoleAttribute) as? String }
    nonisolated private static func waitFor(_ seconds: Double, _ ok: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if ok() { return true }; Thread.sleep(forTimeInterval: 0.15) }
        return ok()
    }
}
