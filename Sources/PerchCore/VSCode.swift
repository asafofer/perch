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
}
