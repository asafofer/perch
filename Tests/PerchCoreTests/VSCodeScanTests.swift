import Testing
import Foundation
import SQLite3
@testable import PerchCore

private final class VSCodeHome {
    let url: URL
    let now = Date()
    init() {
        url = FileManager.default.temporaryDirectory.appendingPathComponent("perch-vscode-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    var scanner: SessionScanner {
        let none = url.appendingPathComponent("none")
        let s = SessionScanner(home: url, desktop: DesktopSessions(root: none), conductor: ConductorSessions(database: none))
        s.usable = { FileManager.default.fileExists(atPath: $0) }
        s.lookUpGit = { _ in nil }; s.lookUpBranch = { _ in nil }; s.lookUpRepo = { _ in nil }
        return s
    }

    @discardableResult func folder(_ path: String) -> String {
        let u = url.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u.path
    }

    func write(_ path: String, _ lines: [String], ago: TimeInterval = 60) {
        let u = url.appendingPathComponent(path)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? (lines.joined(separator: "\n") + "\n").data(using: .utf8)!.write(to: u)
        try? FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-ago)], ofItemAtPath: u.path)
    }

    func claude(_ id: String, cwd: String, entrypoints: [String], ago: TimeInterval = 60) {
        let asked = "show refunds in the invoice export", said = "Refunds now go into the export as negative lines."
        let ts = ISO8601DateFormatter().string(from: now.addingTimeInterval(-60))
        let e = entrypoints + Array(repeating: entrypoints.last ?? "claude-vscode", count: max(0, 4 - entrypoints.count))
        write(".claude/projects/\(String(cwd.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }))/\(id).jsonl", [
            #"{"type":"user","sessionId":"\#(id)","cwd":"\#(cwd)","entrypoint":"\#(e[0])","timestamp":"\#(ts)","message":{"content":"\#(asked)"}}"#,
            #"{"type":"assistant","sessionId":"\#(id)","cwd":"\#(cwd)","entrypoint":"\#(e[1])","timestamp":"\#(ts)","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/x/export.ts"}}]}}"#,
            #"{"type":"user","sessionId":"\#(id)","cwd":"\#(cwd)","entrypoint":"\#(e[2])","timestamp":"\#(ts)","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"#,
            #"{"type":"assistant","sessionId":"\#(id)","cwd":"\#(cwd)","entrypoint":"\#(e[3])","timestamp":"\#(ts)","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"\#(said)"}]}}"#,
        ], ago: ago)
    }

    func codex(_ id: String, cwd: String, originator: String, ago: TimeInterval = 60) {
        let ts = ISO8601DateFormatter().string(from: now.addingTimeInterval(-60))
        write(".codex/sessions/2026/12/02/rollout-\(id).jsonl", [
            #"{"type":"session_meta","payload":{"id":"\#(id)","cwd":"\#(cwd)","originator":"\#(originator)","source":"vscode"}}"#,
            #"{"timestamp":"\#(ts)","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"send an email for each refund"}]}}"#,
            #"{"timestamp":"\#(ts)","type":"response_item","payload":{"type":"function_call","name":"shell","arguments":"{}"}}"#,
            #"{"timestamp":"\#(ts)","type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"The refund email template is in place."}]}}"#,
        ], ago: ago)
    }
}

@Suite struct VSCodeScanTests {
    @Test func claudeExtensionSessionIsListedForVSCode() {
        let h = VSCodeHome(), cwd = h.folder("code/billing")
        h.claude("5db209c9", cwd: cwd, entrypoints: ["claude-vscode"])
        let found = h.scanner.claude(limit: 15, now: h.now).map(\.project)
        #expect(found.map(\.sessionId) == ["5db209c9"])
        #expect(found.first?.vscode == true)
        #expect(found.first?.terminal == false)
    }

    @Test func claudeExtensionSmallTalkIsDropped() {
        let h = VSCodeHome(), cwd = h.folder("code/billing")
        let ts = ISO8601DateFormatter().string(from: h.now.addingTimeInterval(-60))
        h.write(".claude/projects/-code-billing/hello.jsonl", [
            #"{"type":"user","sessionId":"hello","cwd":"\#(cwd)","entrypoint":"claude-vscode","timestamp":"\#(ts)","message":{"content":"hello"}}"#,
            #"{"type":"assistant","sessionId":"hello","cwd":"\#(cwd)","entrypoint":"claude-vscode","timestamp":"\#(ts)","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Hi! What can I help you with today?"}]}}"#,
        ])
        #expect(h.scanner.claude(limit: 15, now: h.now).isEmpty)
    }

    @Test func claudeExtensionResumedInTerminalIsTerminal() {
        let h = VSCodeHome(), cwd = h.folder("code/billing")
        h.claude("moved", cwd: cwd, entrypoints: ["claude-vscode", "claude-vscode", "cli", "cli"])
        let p = h.scanner.claude(limit: 15, now: h.now).first?.project
        #expect(p?.terminal == true)
        #expect(p?.vscode == false)
    }

    @Test func codexExtensionThreadIsVSCodesNotTheApps() {
        let h = VSCodeHome(), cwd = h.folder("code/billing")
        h.codex("ext", cwd: cwd, originator: "codex_vscode")
        h.codex("app", cwd: cwd, originator: "Codex Desktop")
        let found = Dictionary(uniqueKeysWithValues: h.scanner.codex(limit: 15, now: h.now).map { ($0.project.sessionId ?? "", $0.project) })
        #expect(found["ext"]?.vscode == true)
        #expect(found["ext"]?.terminal == false)
        #expect(found["app"]?.vscode == false)
    }

    @Test func placeSwitchHidesVSCodeSessionsOnlyWhenOff() {
        var ext = Project(id: "a", name: "billing", branch: nil, away: "", at: "", headline: "", context: "", next: "", topic: "", app: "claude",
                          agents: [], steps: [], sessionId: "a", cwd: "/code/billing")
        ext.vscode = true
        var term = ext; term.vscode = false; term.terminal = true
        #expect(PlaceSwitch.hides(ext, kind: nil, off: ["vscode"]))
        #expect(!PlaceSwitch.hides(ext, kind: nil, off: ["tmux"]))
        #expect(!PlaceSwitch.hides(term, kind: nil, off: ["vscode"]))
    }

    @Test func extensionLinks() {
        #expect(VSCode.link(agent: "claude", session: "5db209c9-94cf-4023-b9f9-c61d2ad72ecf")?.absoluteString == "vscode://anthropic.claude-code/open?session=5db209c9-94cf-4023-b9f9-c61d2ad72ecf")
        #expect(VSCode.link(agent: "codex", session: "01a23748-5c62-73d0-8d6e-04e3a8275292")?.absoluteString == "vscode://openai.chatgpt/local/01a23748-5c62-73d0-8d6e-04e3a8275292")
        #expect(VSCode.link(agent: "pi", session: "x") == nil)
    }

    @Test func holdsOnlyClaudeExtensionRequestsWhileVSCodeIsOn() {
        #expect(VSCode.holds(agent: "claude", transcriptEntrypoint: "claude-vscode", editor: nil, placesOff: []))
        #expect(VSCode.holds(agent: "claude", transcriptEntrypoint: "claude-vscode", editor: VSCode.bundle, placesOff: []))
        #expect(!VSCode.holds(agent: "claude", transcriptEntrypoint: "claude-vscode", editor: "com.todesktop.230313mzl4w4u92", placesOff: []))
        #expect(!VSCode.holds(agent: "claude", transcriptEntrypoint: "claude-vscode", editor: nil, placesOff: ["vscode"]))
        #expect(!VSCode.holds(agent: "codex", transcriptEntrypoint: "codex_vscode", editor: nil, placesOff: []))
        #expect(!VSCode.holds(agent: "claude", transcriptEntrypoint: "cli", editor: nil, placesOff: []))
    }

    @Test func lastEntrypointDecidesTheHold() {
        let lines = [
            #"{"type":"user","sessionId":"s","entrypoint":"claude-vscode","message":{"content":"start"}}"#,
            #"{"type":"user","sessionId":"s","entrypoint":"cli","message":{"content":"resumed in a terminal"}}"#,
            #"{"type":"queue-operation","operation":"enqueue","sessionId":"s"}"#,
        ].joined(separator: "\n")
        #expect(VSCode.last("entrypoint", in: lines) == "cli")
        #expect(VSCode.last("entrypoint", in: #"{"type":"queue-operation"}"#) == nil)
    }

    @Test func claudeExtensionOpensWhereItStarted() {
        let h = VSCodeHome(), cwd = h.folder("code/billing"), sub = h.folder("code/billing/api")
        let ts = ISO8601DateFormatter().string(from: h.now.addingTimeInterval(-60))
        h.write(".claude/projects/-code-billing/cd.jsonl", [
            #"{"type":"user","sessionId":"cd","cwd":"\#(cwd)","entrypoint":"claude-vscode","timestamp":"\#(ts)","message":{"content":"show refunds in the invoice export"}}"#,
            #"{"type":"assistant","sessionId":"cd","cwd":"\#(sub)","entrypoint":"claude-vscode","timestamp":"\#(ts)","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/x/export.ts"}}]}}"#,
            #"{"type":"user","sessionId":"cd","cwd":"\#(sub)","entrypoint":"claude-vscode","timestamp":"\#(ts)","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"#,
            #"{"type":"assistant","sessionId":"cd","cwd":"\#(sub)","entrypoint":"claude-vscode","timestamp":"\#(ts)","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Refunds now go into the export as negative lines."}]}}"#,
        ])
        #expect(h.scanner.claude(limit: 15, now: h.now).first?.project.cwd == cwd)
    }

    @Test func windowTitleNamesTheFolderAsAWholePart() {
        #expect(VSCode.shows(title: "dre-15901-reevaluation", folder: "dre-15901-reevaluation"))
        #expect(VSCode.shows(title: "export.ts \u{2014} billing", folder: "billing"))
        #expect(!VSCode.shows(title: "perch-notes", folder: "perch"))
        #expect(!VSCode.shows(title: "billing.md \u{2014} notes", folder: "billing"))
        #expect(VSCode.shows(title: "export.ts \u{2014} billing \u{2014} api", folder: "billing \u{2014} api"))
        #expect(VSCode.shows(title: "export.ts \u{2014} billing \u{2014} ", folder: "billing"))
    }

    @Test func aLongFirstRecordStillGivesTheStartFolder() {
        let h = VSCodeHome(), cwd = h.folder("code/billing"), sub = h.folder("code/billing/api")
        let ts = ISO8601DateFormatter().string(from: h.now.addingTimeInterval(-60)), pasted = String(repeating: "x", count: 9_000_000)
        h.write(".claude/projects/-code-billing/long.jsonl", [
            #"{"type":"user","sessionId":"long","cwd":"\#(cwd)","entrypoint":"claude-vscode","timestamp":"\#(ts)","toolUseResult":"\#(pasted)","message":{"content":"show refunds in the invoice export"}}"#,
            #"{"type":"assistant","sessionId":"long","cwd":"\#(sub)","entrypoint":"claude-vscode","timestamp":"\#(ts)","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"t1","name":"Edit","input":{"file_path":"/x/export.ts"}}]}}"#,
            #"{"type":"user","sessionId":"long","cwd":"\#(sub)","entrypoint":"claude-vscode","timestamp":"\#(ts)","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"ok"}]}}"#,
            #"{"type":"assistant","sessionId":"long","cwd":"\#(sub)","entrypoint":"claude-vscode","timestamp":"\#(ts)","message":{"stop_reason":"end_turn","content":[{"type":"text","text":"Refunds now go into the export as negative lines."}]}}"#,
        ])
        #expect(h.scanner.claude(limit: 15, now: h.now).first?.project.cwd == cwd)
    }

    @Test func hiddenVSCodeSessionsTakeNoPlaceInTheLimit() {
        let h = VSCodeHome(), cwd = h.folder("code/billing")
        h.claude("ext", cwd: cwd, entrypoints: ["claude-vscode"], ago: 60)
        h.claude("term", cwd: cwd, entrypoints: ["cli"], ago: 600)
        h.codex("ext", cwd: cwd, originator: "codex_vscode", ago: 60)
        h.codex("app", cwd: cwd, originator: "Codex Desktop", ago: 600)
        #expect(h.scanner.claude(limit: 1, now: h.now, showsVSCode: { _ in false }).map(\.project.sessionId) == ["term"])
        #expect(h.scanner.codex(limit: 1, now: h.now, showsVSCode: { _ in false }).map(\.project.sessionId) == ["app"])
        #expect(h.scanner.claude(limit: 1, now: h.now, showsVSCode: { $0 == "ext" }).map(\.project.sessionId) == ["ext"])
    }

    @Test func aFolderNameVSCodeOpenedElsewhereIsShared() {
        let h = VSCodeHome(), storage = h.url.appendingPathComponent("workspaceStorage")
        func opened(_ hash: String, _ json: String) {
            let d = storage.appendingPathComponent(hash)
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try? json.data(using: .utf8)!.write(to: d.appendingPathComponent("workspace.json"))
        }
        opened("a", #"{"folder":"file:///code/billing"}"#)
        opened("b", #"{"folder":"file:///code/other%20app"}"#)
        opened("c", #"{"workspace":"file:///code/billing.code-workspace"}"#)
        #expect(!VSCode.sharesItsName(folder: "/code/billing", workspaceStorage: storage))
        opened("d", #"{"folder":"file:///old/billing"}"#)
        #expect(VSCode.sharesItsName(folder: "/code/billing", workspaceStorage: storage))
        #expect(!VSCode.sharesItsName(folder: "/code/other app", workspaceStorage: storage))
        #expect(VSCode.sharesItsName(folder: "/code/other app", workspaceStorage: h.url.appendingPathComponent("none")))
        opened("e", "not json")
        #expect(VSCode.sharesItsName(folder: "/code/other app", workspaceStorage: storage))
    }

    @Test func editorsAreKeptWhileTheTranscriptExists() throws {
        let h = VSCodeHome(), day = 86_400.0, cursor = "com.todesktop.230313mzl4w4u92", dir = h.folder("billing")
        let codexId = "019a0000-0000-7000-8000-000000000001"
        h.claude("quiet", cwd: dir, entrypoints: ["claude-vscode"], ago: 3 * day)
        h.claude("stale", cwd: dir, entrypoints: ["claude-vscode"], ago: 40 * day)
        h.codex(codexId, cwd: dir, originator: "codex_vscode", ago: 40 * day)
        h.write(".claude/projects/.DS_Store", [""]); h.write(".codex/sessions/.DS_Store", [""])
        let ids = try #require(h.scanner.transcriptIds())
        #expect(ids == ["quiet", "stale", codexId])
        let list = [["quiet", cursor, "0"], ["stale", cursor], [codexId, cursor], ["deleted", cursor]]
        #expect(VSCode.noting(editor: VSCode.bundle, of: "new", in: list, existing: { ids })
            == [["quiet", cursor, "0"], ["stale", cursor], [codexId, cursor], ["new", VSCode.bundle]])
        #expect(VSCode.noting(editor: cursor, of: "quiet", in: list, existing: { nil }) == nil)
        #expect(VSCode.noting(editor: VSCode.bundle, of: "quiet", in: list, existing: { nil }) == [["stale", cursor], [codexId, cursor], ["deleted", cursor], ["quiet", VSCode.bundle]])
        let locked = h.url.appendingPathComponent(".claude/projects/locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        #expect(h.scanner.transcriptIds() == nil)
        #expect(VSCodeHome().scanner.transcriptIds() == [])
        let other = VSCodeHome(), codex = other.url.appendingPathComponent(".codex")
        other.claude("quiet", cwd: other.folder("billing"), entrypoints: ["claude-vscode"])
        try FileManager.default.createDirectory(at: codex, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: codex.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path) }
        #expect(other.scanner.transcriptIds() == nil)
    }

    @Test func theLatestEntrypointIsReadFromARecordOfAnySize() {
        let h = VSCodeHome(), big = String(repeating: "x", count: 300_000)
        h.write("a.jsonl", [#"{"type":"user","entrypoint":"cli"}"#, #"{"type":"assistant","entrypoint":"claude-vscode","message":{"content":"\#(big)"}}"#])
        #expect(VSCode.lastEntrypoint(transcript: h.url.appendingPathComponent("a.jsonl")) == "claude-vscode")
        h.write("b.jsonl", [#"{"type":"user","entrypoint":"claude-vscode","message":{"content":"\#(big)"}}"#, #"{"type":"user","entrypoint":"cli"}"#])
        #expect(VSCode.lastEntrypoint(transcript: h.url.appendingPathComponent("b.jsonl")) == "cli")
        #expect(VSCode.lastEntrypoint(transcript: h.url.appendingPathComponent("none.jsonl")) == nil)
    }

    @Test func linksVSCodeOpensWithoutAsking() throws {
        let h = VSCodeHome(), db = h.url.appendingPathComponent("state.vscdb")
        var c: OpaquePointer?
        sqlite3_open(db.path, &c)
        sqlite3_exec(c, #"CREATE TABLE ItemTable (key TEXT UNIQUE ON CONFLICT REPLACE, value BLOB); INSERT INTO ItemTable VALUES ('extensionUrlHandler.confirmedExtensions', '["openai.chatgpt"]');"#, nil, nil, nil)
        sqlite3_close(c)
        #expect(VSCode.opensWithoutAsking(agent: "codex", state: db))
        #expect(!VSCode.opensWithoutAsking(agent: "claude", state: db))
        #expect(!VSCode.opensWithoutAsking(agent: "codex", state: h.url.appendingPathComponent("none.vscdb")))
    }

    @Test func editorRunningAnExtension() {
        #expect(VSCode.editorApp(ofExtensionHost: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper (Plugin).app/Contents/MacOS/Code Helper (Plugin)") == "/Applications/Visual Studio Code.app")
        #expect(VSCode.editorApp(ofExtensionHost: "/Applications/Cursor.app/Contents/Frameworks/Cursor Helper (Plugin).app/Contents/MacOS/Cursor Helper (Plugin)") == "/Applications/Cursor.app")
        #expect(VSCode.editorApp(ofExtensionHost: "/Applications/Visual Studio Code.app/Contents/Frameworks/Code Helper.app/Contents/MacOS/Code Helper") == nil)
        #expect(VSCode.editorApp(ofExtensionHost: "/bin/zsh") == nil)
    }

    @Test func onlyVSCodeOrAnUnknownEditorIsVSCodes() {
        #expect(VSCode.isHost(nil))
        #expect(VSCode.isHost(VSCode.bundle))
        #expect(!VSCode.isHost("com.todesktop.230313mzl4w4u92"))
    }
}
