# Other agents, multiplexers and Conductor

OpenCode, pi, Oh My Pi and Muse as sources (Cursor, an app like Claude and Codex, is in [sessions.md](sessions.md)), Herdr's app, herdr, tmux, cmux and agterm as hosts, which process is which session, and Conductor. Claude and Codex sources are in [sessions.md](sessions.md).

## OpenCode

- Every session, its desktop app's too, is in `~/.local/share/opencode/opencode.db` (SQLite, WAL, opened read-only per scan).
- OpenCode 1 writes `session`, `message` and `part`. OpenCode 2 writes `session_v2` and `session_message`, and copies 1's sessions there when it first runs. Both are read; for a session in each, 2's row wins.
- An OpenCode 2 message keeps its parts in `content`, and a turn ends in an `idle` message whose outcome says how (succeeded, interrupted, failed). `OpenCodeStore.message` puts 2's messages in 1's shape for `OpenCodeTranscript.digest`, and `pullRequestRecords` gives 2's tool calls in 1's shape (`callID`).
- OpenCode 2 renamed tools: `bash` is `shell`, `task` is `subagent`, and files are `path`.
- Subagent sessions (`parent_id`), archived ones and ones nobody wrote in are skipped. A placeholder title ("New session - …") gives way to your first prompt.
- Resume with `opencode -s <id>`.

## pi

- pi writes `~/.pi/agent/sessions/--<folder>--/<time>_<id>.jsonl`. The first line has the id and folder; entries form a tree but are always appended.
- The title is the newest `session_info` name, else your first prompt.
- Resume with `pi --session <id>`.

## Oh My Pi

- omp (github.com/can1357/oh-my-pi) is a fork of pi. It writes pi's files under `~/.omp/agent/sessions/<folder>/<time>_<id>.jsonl`, with one difference: the first line is a 256-byte title slot (`{"type":"title",…}`), rewritten in place on a rename, and the header comes second. So the head is two lines (`SessionScanner.head(lines:)`), the title is read fresh from that slot each scan, else the newest `title_change`, else your first prompt. Subagents' files sit a folder deeper and get no row.
- Perch's extension is `~/.omp/agent/extensions/perch.ts` (`PerchPlugins.omp`): pi's, with Stop on `agent_end` (unless `willContinue`), main agent only, an approval posted from `tool_approval_requested` with the call's input from `tool_call`, and the `ask` tool registered in its place: it runs omp's own picker through `ctx.invokeTool` and holds the question at Perch, the first answer winning.
- Which process runs which session: each omp keeps its session's owner lock open (`~/.omp/run/session-owners/<id>.lock`, or under `$XDG_STATE_HOME/omp`), and `/new` or `/resume` moves it, so Perch reads it from the process's open files (`LiveSessions.ownedSession`): exact with several omp in one folder, hooks or not. The lock wins over a hook and over a command line that still names an older session (`LiveSessions.runs`), and a reply is typed into an omp or Muse only while its lock says it runs that session; otherwise the reply waits on the clipboard. Driven: two omp in one folder, each Pick up went to its own tmux pane, before and after Perch restarted, and after `/new` the new session went to the same pane.
- The process is `omp`. Resume with `omp --resume <id>` (with words after it, they are sent); a new session is `omp '<words>'`.
- Spike: [oh-my-pi.md](../spikes/oh-my-pi.md).

## Muse

- Muse Code (Meta) writes `~/.local/share/muse/sessions/YYYY/MM/DD/<id>/session.jsonl`, sharded by local date: one envelope a line (`stream.id` the session, `recorded_at` in microseconds). What was said is in `runtime.session` records whose `payload.kind` is `run`: `started` (your prompt), `assistant_message_committed`, `assistant_tool_calls_committed`, `tool_result_batch_committed` and `terminal` (`completed`, `cancelled`, else failed). Task and reminder records share the stream and are skipped (`MuseTranscript`).
- The folder is `runtime.session.metadata`'s `workspace_root`, near the top. Only the terminal app writes `session.startup_phases.observed`, so `muse exec` runs get no row; subagents have their own logs under `subagent/`.
- The title is the one Muse made in its index, `session-index.db` (`effective_long_title`, read-only, best effort), else your first prompt.
- Its hooks are Claude Code's shape in `~/.config/muse/settings.json` (which needs `"schema_version": 1`), all async ([status.md](status.md)).
- Which process runs which session: each Muse keeps `.session.lock` open in its session's folder, whose name is the session id, so Perch reads it from the process's open files (`LiveSessions.ownedSession`). Driven: two Muse sessions in one folder, each tied to its own process.
- The process table shows the binary the `muse` launcher hands over to, `muse-bin-<version>`. Resume with `muse resume <id>`; a new session is `muse '<words>'`.
- Spike: [muse.md](../spikes/muse.md).

## Herdr's app, herdr, tmux, cmux and agterm

- They host any agent. Every process in a terminal of Herdr's app carries `HC_TERMINAL_ID` and `HC_TERMINAL_SOCKET`; in a herdr pane carries `HERDR_PANE_ID`, `HERDR_SOCKET_PATH` and `HERDR_SESSION`; in tmux `TMUX` (socket, server pid, session) and `TMUX_PANE`; in cmux `CMUX_SURFACE_ID` and `CMUX_WORKSPACE_ID`; in agterm `AGTERM_WINDOW_ID`, `AGTERM_SESSION_ID` and `AGTERM_PANE_ID`. `LiveSessions` reads them from the process's own environment (`KERN_PROCARGS2`). Herdr's app wins (its terminals also say they are Ghostty, and pass on what its runtime started with), then herdr, then tmux, since their servers can inherit a cmux tab's values.
- Herdr's app (`dev.herdr.app`, [spike](../spikes/herdr-app.md)): its runtime, herdr-core (`hc`), runs every terminal apart from the window (`HerdrApp`). The session wears Herdr's icon. Pick up brings Herdr forward on that terminal (`herdr-app do agent.focus`). One in no tab of the window (started with `hc run` alone) opens `hc attach` in your terminal: Herdr answers a focus on it with "ok" and shows nothing, so Perch checks `herdr-app ls` first (`HerdrCore.inWindow`). A tmux pane inside a Herdr terminal carries hc's variables too; the agent is in the pane its tty is. A tmux client attached in a Herdr tab is that session's viewer: Pick up shows the pane in it and brings that tab forward, and with Herdr in front the pane it shows is the session you are in. A session on another core, or in no tab, wears the terminal it is attached in (`Terminals.attachApp`). Reply is `hc send`, which waits for a pause in typing. hc's own status for an agent that reports it (`hc ls`) counts like herdr's. With Herdr in front, the terminal in its focused pane is the session you are in. A session that ran there opens again in a new Herdr tab (`tab.new`, then the resume command), and Herdr counts as a terminal for New session. The window shows the default core only.
- herdr: a server runs apart from any terminal, so the terminal you see it in is the one running a `herdr` client for that session (`LiveSessions.Viewer`). With none attached, Pick up opens one. herdr's own reading of each pane (working, blocked, done) counts below hooks and above the transcript (`HerdrStatus`).
- tmux is the same with its own CLI (`Tmux`, the server's executable from its pid, `-S` the socket):
  - one call per server lists its panes and clients (`TmuxServer.listing`);
  - Pick up moves the client already on the pane's session, else the one used last, to the pane (`switch-client -t %3`) and brings its terminal forward;
  - a reply is `send-keys` (copy mode left first);
  - the session you are in is the pane the front tab's client shows (`display-message -c`);
  - a session that ended opens again as a new window in its tmux session.
- cmux's command line tool only answers processes inside cmux (its default socket mode), so Perch drives cmux through AppleScript: a terminal's `id` is the `CMUX_SURFACE_ID` its processes carry. `input text` pastes (bracketed), so Return is sent separately with `perform action "text:\\r"`.
- agterm's command line tool, `agtermctl` (inside agterm.app), answers over agterm's socket from outside agterm too, so Perch drives agterm with it (`Agterm`), never AppleScript:
  - Pick up raises the session's window, selects the session (`session select`) and, in a split, shows it first when Cmd+D hid it (`session split visibility on`), then focuses the pane whose id the agent carries (`session focus`), left or right; a pane's id holds when the split's panes swap. It counts as exact only once that pane has the focus; a pane it cannot find or focus falls back to the tab, so a reply is never pasted into the split's other pane;
  - a reply is `session type --target <session> --pane-id`, the text after `--` so a reply starting with a dash is not read as an option, naming the session since agterm otherwise looks in the window's active one; its Return a beat later as its own key, since agterm types as keys do;
  - the session you are in is the focused pane of the active session in agterm's front window (`tree`);
  - a new session, or one that ended, opens as a new agterm session in its folder, your shell typing the agent's command, so the shell stays when the agent ends. agterm may take a few seconds to make its first window after it starts, so Perch retries for about five seconds, or fifteen when it just started agterm; when no session can be made, the session opens in Terminal instead (wherever Perch opens one in agterm, new sessions included);
  - with agterm's live sessions a pane's shell runs under a daemon, not under agterm, so an agent carrying agterm's ids with no app above it counts as agterm's. One with another app above it (an editor started from agterm) only inherited them and counts as that app's tab.

## Which process is which session

- One whose command names the session id, or that herdr names, else the newest session of that agent in that folder active since the process started (`Running.match`).
- Claude Code has three shapes in the process table: the native installer's `~/.local/share/claude/versions/<version>`, npm's 2.1 native binary `…/@anthropic-ai/claude-code/bin/claude.exe`, and an older npm `cli.js` under node with argv[0] `claude` (`Agent.recognise`, `Agent.mayBe`). One Perch does not recognise never counts as running: its card offers your last terminal and Pick up starts a second copy.

## Conductor

- Conductor (conductor.build) runs Claude Code and Codex in a git worktree per workspace and lists them in `~/Library/Application Support/com.conductor.app/conductor.db`: `sessions.claude_session_id` holds the Claude session id or the Codex thread id, `workspaces.workspace_path` the worktree.
- The transcripts are ordinary ones (Claude's entrypoint is `sdk-ts`, Codex's originator `codex_sdk_ts`). Conductor puts a `<system_instruction>` block before your first prompt, which `TranscriptParser.text` strips.
- `SessionScanner.claude` lists Conductor's own sessions and `codex` tags its threads (`Project.conductor`, the workspace id); archived workspaces and hidden sessions are skipped.
- A row carries Conductor's icon with the agent as a badge (`opens` in the snapshot, app.js `AppOf`).
- Pick up (`ConductorApp.open`) brings Conductor forward and presses the workspace's sidebar link through Accessibility: its address ends in `/workspace/<id>`, and Conductor has no `conductor://` link for an existing workspace. A project folded shut in the sidebar hides its links, so its row is clicked with the mouse (it offers no press action).
- The page's own address says which workspace is in front (`ConductorApp.showingNow`, for `youAreIn`).
- Reply goes in through the paste fallback: Conductor focuses its prompt on opening a workspace.
- A Conductor update that changes its page can leave Pick up at "Conductor, brought forward".

## VS Code

- VS Code's Claude Code and Codex extensions write ordinary transcripts: Claude's lines say `entrypoint: claude-vscode`, Codex's `session_meta` says `originator: codex_vscode` (the Codex app also says `source: vscode`, so the originator is what tells them apart). `SessionScanner.claude` and `codex` mark them `Project.vscode`; a Conductor workspace wins over it, and a Claude session resumed in a terminal (its last lines `cli`) is a terminal session. Small talk is dropped, as for the apps.
- Cursor, VSCodium and Windsurf run the same extensions, which write the same marks there. A hook's process is followed up to the editor's extension host (`… Helper (Plugin).app`, `VSCodeApp.editor`), and the editor is kept per session (`Prefs.editors`, kept while its transcript is on disk, since an old session can be resumed while Perch is not running; nothing is dropped when a transcript folder cannot be read): a session seen running in another editor gets no VS Code row, takes no place in the scan's limit, and its requests are not held. One never seen running (no hooks, or before this) counts as VS Code's.
- A row carries VS Code's icon with the agent as a badge (`opens: "vscode"`).
- Pick up (`VSCodeApp.open`) opens the session's folder in VS Code, waits for a window titled with it, then opens the extension's link (`VSCode.link`): `vscode://anthropic.claude-code/open?session=<id>` or `vscode://openai.chatgpt/local/<id>`. A reply is typed and sent only when a window was already open on that folder, no other folder VS Code has opened shares its name (window titles carry the name, not the path; `VSCode.sharesItsName` reads `workspaceStorage/*/workspace.json`), and VS Code no longer asks before the extension's link (`extensionUrlHandler.confirmedExtensions` in VS Code's `state.vscdb`); otherwise it stays on the clipboard. These checks do not confirm which chat has the focus (the chats are webviews): a link that loads late or fails can leave the reply in another chat of that window. A Claude session opens in the folder it started in, not the last `cd`.
- With VS Code in front, any of its extension chats may be the one you are in (`youAreIn`); its own terminal is told apart like any terminal's.
- Evidence and versions: [the spike](../spikes/vscode.md).

## Things that will bite you here

- herdr's `pane run`, `send-text` and `send-keys` print nothing when they work: judge herdr actions by exit status (`Herdr.act`). A herdr server brings its last layout back when it starts.
- An app started from a tmux pane (an editor opened with `code .`) passes `TMUX` and `TMUX_PANE` on to the shells in its own terminal, so an agent counts as in a tmux pane only when its tty is that pane's (`#{pane_tty}`). tmux's server runs apart from any terminal: before tmux was known, an agent in it had no terminal above it and Pick up started a second copy in a new window.
- macOS hides the environment of system binaries (`/bin/sleep`) from `KERN_PROCARGS2`; agents are not system binaries. node renames itself (pi's argv[0] is `pi`) and leaves empty strings where its arguments were.

## Tests

- `OtherAgentsScanTests`: a real SQLite file and pi files in a fake home.
- `ConductorScanTests`: the database and transcripts.
