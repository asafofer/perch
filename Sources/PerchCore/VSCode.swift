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
    public static func holds(agent: String, transcriptEntrypoint: String?, placesOff: Set<String>) -> Bool {
        agent == Agent.claude.id && transcriptEntrypoint == "claude-vscode" && !placesOff.contains("vscode")
    }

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
        title.components(separatedBy: " \u{2014} ").last { !$0.isEmpty } == folder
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
