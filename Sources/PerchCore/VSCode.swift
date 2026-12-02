import Foundation

public enum VSCode {
    public static let bundle = "com.microsoft.VSCode"

    /// The extension's own link to a session. VS Code hands it to the window in front, so that window must show the session's folder.
    public static func link(agent: String, session: String) -> URL? {
        switch agent {
        case Agent.claude.id: return URL(string: "vscode://anthropic.claude-code/open?session=\(session)")
        case Agent.codex.id: return URL(string: "vscode://openai.chatgpt/local/\(session)")
        default: return nil
        }
    }

    /// Whether Perch holds a request open for the notch: the Claude extension shows its own prompt meanwhile, as the Claude app
    /// does. Never while VS Code is switched off, so its sessions then go on as if Perch were not there.
    public static func holds(agent: String, transcriptEntrypoint: String?, placesOff: Set<String>) -> Bool {
        agent == Agent.claude.id && transcriptEntrypoint == "claude-vscode" && !placesOff.contains("vscode")
    }

    /// The first entrypoint a transcript records: its opening lines (a queue operation) may carry none.
    public static func entrypoint(firstLines: String) -> String? {
        for line in firstLines.split(separator: "\n") {
            guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
            if let e = o["entrypoint"] as? String { return e }
        }
        return nil
    }
}
