import Foundation
import SQLite3

public enum VSCode {
    public static let bundle = "com.microsoft.VSCode"

    /// VS Code hands an extension's link to the window in front, so that window must show the session's folder.
    public static func link(agent: String, session: String) -> URL? {
        switch agent {
        case Agent.claude.id: return URL(string: "vscode://anthropic.claude-code/open?session=\(session)")
        case Agent.codex.id: return URL(string: "vscode://openai.chatgpt/local/\(session)")
        default: return nil
        }
    }

    /// Never while VS Code is switched off, so its sessions then go on as if Perch were not there.
    public static func holds(agent: String, transcriptEntrypoint: String?, editor: String?, placesOff: Set<String>) -> Bool {
        agent == Agent.claude.id && transcriptEntrypoint == "claude-vscode" && isHost(editor) && !placesOff.contains("vscode")
    }

    /// The extensions run under an editor's "Helper (Plugin)"; its integrated terminal runs under another helper.
    public static func editorApp(ofExtensionHost path: String) -> String? {
        guard path.contains(" Helper (Plugin).app/"), let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }

    /// Cursor, VSCodium and Windsurf run the same extensions, which say "vscode" there too. Not seen running: VS Code's.
    public static func isHost(_ editor: String?) -> Bool { editor == nil || editor == bundle }

    public static func first(_ key: String, in lines: String) -> String? {
        lines.split(separator: "\n").lazy.compactMap { value(key, $0) }.first
    }

    public static func last(_ key: String, in lines: String) -> String? {
        lines.split(separator: "\n").reversed().lazy.compactMap { value(key, $0) }.first
    }

    private static func value(_ key: String, _ line: Substring) -> String? {
        ((try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any])?[key] as? String
    }

    /// A window's title is its parts joined by an em dash; a file named like the folder is not the folder.
    public static func shows(title: String, folder: String) -> Bool {
        var t = title
        while t.hasSuffix(" \u{2014} ") { t.removeLast(3) }
        return t == folder || t.hasSuffix(" \u{2014} " + folder)
    }

    /// Window titles name a folder, not its path: another folder of that name VS Code has opened may be the window in front.
    /// What cannot be read counts as shared.
    public static func sharesItsName(folder: String, workspaceStorage: URL) -> Bool {
        let path = URL(fileURLWithPath: folder).standardizedFileURL.path, name = URL(fileURLWithPath: path).lastPathComponent
        guard let dirs = try? FileManager.default.contentsOfDirectory(at: workspaceStorage, includingPropertiesForKeys: nil) else { return true }
        return dirs.contains { dir in
            let file = dir.appendingPathComponent("workspace.json")
            guard FileManager.default.fileExists(atPath: file.path) else { return false }
            guard let data = try? Data(contentsOf: file), let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return true }
            guard let s = json["folder"] as? String else { return false }
            guard let other = URL(string: s) else { return true }
            return other.isFileURL && other.lastPathComponent == name && other.standardizedFileURL.path != path
        }
    }

    /// Session id, editor and when a hook last came from it (seconds). A session stays while the scan could list it;
    /// nil when nothing changed in the last hour, so a hook on every tool call does not write.
    public static func noting(editor: String, of session: String, at now: Date, in list: [[String]], keepFor: TimeInterval) -> [[String]]? {
        let t = now.timeIntervalSince1970
        func seen(_ e: [String]) -> Double? { e.count == 3 ? Double(e[2]) : nil }
        if let e = list.first(where: { $0.first == session }), e[1] == editor, let s = seen(e), t - s < 3600 { return nil }
        return list.filter { $0.first != session && (seen($0).map { t - $0 < keepFor } ?? false) } + [[session, editor, String(Int(t))]]
    }

    /// Until you tick "Do not ask me again", VS Code asks before a link reaches the extension, and a typed reply would answer that.
    public static func opensWithoutAsking(agent: String, state: URL) -> Bool {
        let id = agent == Agent.claude.id ? "anthropic.claude-code" : agent == Agent.codex.id ? "openai.chatgpt" : ""
        var db: OpaquePointer?
        guard !id.isEmpty, FileManager.default.fileExists(atPath: state.path),
              sqlite3_open_v2(state.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { sqlite3_close(db); return false }
        defer { sqlite3_close(db) }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM ItemTable WHERE key = 'extensionUrlHandler.confirmedExtensions'", -1, &st, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(st) }
        guard sqlite3_step(st) == SQLITE_ROW, let text = sqlite3_column_text(st, 0),
              let ids = (try? JSONSerialization.jsonObject(with: Data(String(cString: text).utf8))) as? [String] else { return false }
        return ids.contains(id)
    }
}
