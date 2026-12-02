# Spike: VS Code as a place (the Claude Code and Codex extensions)

2026-12-02. VS Code 1.148.0, bundle id `com.microsoft.VSCode`, URL scheme `vscode://`. Claude Code for VS Code 2.1.333 and
2.1.334 (`anthropic.claude-code`), Codex for VS Code 26.1123 (`openai.chatgpt`, Codex 0.173.0-alpha). Everything below was
checked against the running app unless it says otherwise.

What shipped is in [agents.md](../behavior/agents.md#vs-code), [providers.md](../behavior/providers.md) and [status.md](../behavior/status.md). Later, with the build: Claude approvals held and answered from the notch, Codex hooks reaching Perch once trusted (and VS Code reloaded), and replies typed into the chat.

VS Code is a place, like Conductor: it has no sessions of its own, it hosts Claude Code and Codex sessions whose transcripts
are the ordinary ones.

## In short

- **Listed: not today, easy to add.** Claude's transcripts say `entrypoint: claude-vscode` and are skipped (only `cli` and the
  Claude app's list are read). Codex's threads say `source: vscode` like the Codex app; only `originator: codex_vscode` tells
  them apart, so today they are listed as the Codex app's, and a short one is dropped as small talk.
- **Pick up reaches the exact session, once its folder's window is in front.** Open the folder in VS Code
  (`open -a "Visual Studio Code" <folder>` brings its window forward or opens one), then the extension's link:
  `vscode://anthropic.claude-code/open?session=<session id>` and `vscode://openai.chatgpt/local/<thread id>`.
- **Live status: Claude ✓, Codex not proven.** Perch's Claude hooks run in the extension (in the transcript). Codex's
  rollout does not record hooks, and a process watch caught none; to check with `PERCH_TRACE=1` at build.
- **Approvals and questions from the notch: Claude not proven, Codex ✗.** Perch holds a request only for sessions in the
  Claude app's list (`HookServer`, `alongside`), so an extension session's hook was answered at once and the prompt showed in
  VS Code. Whether the extension shows its prompt while the hook waits, as the Claude app does, decides it. Codex runs its
  hook before its prompt everywhere.
- **Reply: pasted.** The Claude link's `prompt` is ignored for a session VS Code holds open, even after its tab is closed
  ("Session is already open. Your prompt was not applied"). Codex's link takes no words.
- **Not driven:** new session, pull requests (the transcripts are the same, so `PullRequestScan` should apply).

## Where the data is

| | Claude Code extension | Codex extension |
|---|---|---|
| Transcript | `~/.claude/projects/<folder>/<id>.jsonl`, as in a terminal | `~/.codex/sessions/YYYY/MM/DD/rollout-…-<id>.jsonl` |
| Marks it as VS Code | `"entrypoint":"claude-vscode"` on every line | `session_meta`: `"originator":"codex_vscode"`, `"source":"vscode"` |
| The Codex app, for contrast | `claude-desktop` | `"originator":"Codex Desktop"`, `"source":"vscode"` |
| Title | first prompt (no list of its own read) | `~/.codex/session_index.jsonl` (`thread_name`), as for the app |
| Process | `~/.vscode/extensions/anthropic.claude-code-<v>/resources/native-binary/claude --output-format stream-json …`, one per open session, under the extension host. Its name is `claude`, so `Agent.recognise` takes it as Claude Code | one `…/openai.chatgpt-<v>/bin/macos-aarch64/codex app-server` for every thread, under the extension host |

## Pick up

- **The links.** Found in each extension's `handleUri`. Claude: path `/open`, `session` (a UUID), `prompt`. Codex: any path
  is handed to its page's router; a thread is `/local/<thread id>`.
- **VS Code asks once per extension** before a link reaches it: "Allow '<extension>' to open this URI?", with "Do not ask
  me again for this extension".
- **The link goes to the window in front.** Codex opened a thread from another folder there. Claude, in a window whose folder
  is not the session's (its parent), started a new empty session instead; in the session's own folder it resumed it
  (`launch_claude` with `resume` in the extension's log). A session already open in a tab is brought forward.
- **A thread is written from one app at a time.** A Codex thread opened in the Codex app while VS Code holds it, and the
  other way round, shows "This is open in another app. Close it there to continue here." Perch today opens a
  `codex_vscode` thread in the Codex app and lands there.

## Status, approvals and questions

- Claude: the transcript of an extension session carries `hook_success` for `~/.config/perch/hook claude Stop`. A
  `run touch …` raised the extension's own prompt while no Perch hook was left waiting (`ps`). The prompt's answer goes
  back from the extension's page (`tool_permission_response` in its log), not through a hook.
- Codex: a turn with an approval ran 17:17:35 to 17:17:42; a 50 ms process watch for `perch/hook codex` saw nothing, and the
  notch's finish could have come from the transcript. Not settled.

## Reply

- Claude: `prompt` goes in only when the session is not open in a tab, the sidebar or a remembered tab, and no live process
  has it (`takesPrompt`). Closing its tab was not enough. So a reply is pasted after Pick up.
- Codex: no words in the link. Pasted after Pick up, as for the Codex app.
