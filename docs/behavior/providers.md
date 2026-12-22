# Providers: what Perch can do with each

A provider is anything Perch lists sessions from (an agent or an app) or follows a session into (a host). How each one works
is in [sessions.md](sessions.md), [agents.md](agents.md), [status.md](status.md) and [replies.md](replies.md); this page
is the summary to check before promising a feature, and the row a new provider fills in
([the skill](../../.claude/skills/add-provider/SKILL.md)).

## Agents and apps

✓ works · ~ partly (see the limits below) · ✗ not possible today · — does not apply

| Provider | Listed | Words and recap | Live status | Approvals from the notch | Questions from the notch | Reply | Pick up | New session | Pull requests |
|---|---|---|---|---|---|---|---|---|---|
| Claude Code, terminal | ✓ | ✓ | ✓ hooks | ✓ | ✓ | ✓ typed into its pane or tab | ✓ | ✓ | ✓ from its log |
| Claude Code, Claude app | ✓ | ✓ | ✓ hooks | ✓ | ✓ | ✓ through the app's window | ✓ link | ✓ link | ✓ the app's own list |
| Claude Code, cloud | ✓ | ✗ | ~ the app's cache | ✗ | ✗ | ✗ | ✓ in the browser | ✗ | ✗ |
| Claude tasks | ✓ | ~ | ~ the app's cache | ✗ read only | ✗ read only | ~ pasted | ✓ link | ✗ | ✗ |
| Claude chats (off by default) | ✓ | ~ | ✗ | — | — | ~ pasted | ✓ link | ✗ | — |
| Codex, terminal | ✓ | ✓ | ✓ hooks | ✗ | ✗ | ✓ typed into its pane or tab | ✓ | ✓ | ✓ from its log |
| Codex, Codex app | ✓ | ✓ | ✓ hooks | ✗ | ✗ | ~ pasted | ✓ link | ✓ link | ✓ from its log |
| OpenCode (1 and 2) | ✓ | ✓ | ✓ plugin | ✓ | ✓ | ✓ typed into its pane or tab | ✓ | ✓ | ✓ from its log |
| pi | ✓ | ✓ | ✓ extension | — no prompts | ✗ | ✓ typed into its pane or tab | ✓ | ✓ | ✓ from its log |
| Oh My Pi | ✓ | ✓ | ✓ extension | ~ shown, answered in its terminal | ✓ its extension stands in for `ask` | ✓ typed into its pane or tab | ✓ | ✓ | ✓ from its log |
| Muse | ✓ | ✓ | ✓ hooks | ~ shown, answered in its terminal (not driven) | ~ shown, answered in its terminal (not driven) | ✓ typed into its pane or tab | ✓ | ✓ (not driven) | ✓ from its log (not driven) |
| Cursor, local chats | ✓ | ✓ | ✓ hooks | ✓ through its window | ✗ | ✓ through its window | ✓ link | ✗ | ✗ |
| Cursor, cloud agents | ✓ | ✗ | ~ its cache | ✗ | ✗ | ✗ | ~ link not driven | ✗ | ✗ |
| Grok Bot | ✓ the app's saved state, one row per bot | ~ its chat copy when opened on this Mac, else the last message | ~ waiting on you, working while its window is open, and unread | ✗ shown, answered in Grok Bot | ✓ the choice pressed in its window, in the background | ✓ pasted into its reply box | ✓ link | ✗ | ✗ |
| Dots | ~ the ChatGPT app's saved state, one row per dot (not driven) | ~ last message | ~ paused and unread | ✗ | ✗ | ~ pasted (not driven) | ~ `codex://dots` (not driven) | ✗ | ✗ |
| Claude Duet | ✓ the app's saved state, one row per channel, its own icon | ~ its copy of the channel when opened on this Mac | ~ replied, unread, and at work for ten minutes after you write; a reply you have not read that ends on a question waits for you | ✗ answered in Duet | ✗ answered in Duet | ✓ pasted into the channel's reply box | ✓ the channel chosen in Duet's sidebar | ✗ | ✗ |


## Hosts

| Host | Pick up | Reply | The session you are in |
|---|---|---|---|
| Herdr's app | ✓ the terminal's tab (`herdr-app do agent.focus`); one in no tab attached in your terminal | ✓ `hc send` | ✓ |
| herdr | ✓ the pane | ✓ the pane | ✓ |
| tmux | ✓ the pane | ✓ `send-keys` | ✓ |
| cmux | ✓ the surface | ✓ AppleScript | ✓ |
| agterm | ✓ the pane | ✓ `agtermctl` | ✓ |
| Conductor | ✓ the workspace, through Accessibility | ~ pasted | ✓ |
| Terminal, iTerm2 | ✓ by tty | ✓ | ✓ |
| Warp | ✓ by its tab link (older Warp: tabs 1 to 9) | ✓ | ✓ |
| Ghostty | ~ by folder | ~ only when one terminal is in that folder | ~ |
| Any other terminal | ~ brought forward | ✗ copied | ✗ |

## Limits worth knowing

- **Claude Code.** Claude sends no hook for Stop or Esc, so the transcript wins there. In Bypass permissions mode questions need the extra PreToolUse hook, which blocks the app's own prompt while held.
- **Claude app replies** lean on its page internals (`ClaudeComposer`); an update can drop them to the paste fallback.
- **Claude tasks, chats and cloud sessions** come from the app's cache of claude.ai: words only for what was opened on this Mac, no hooks, approvals shown but not answerable. Read every 5 s, not watched.
- **Codex** runs its hook before its own prompt, so Perch can only show that it asks. Codex skips a new hook until you trust it once.
- **OpenCode** requests are held beside OpenCode's own prompt and never block it. OpenCode 2's questions are forms, answered through `opencode api`. OpenCode 1.3 and older are not reached by the plugin.
- **pi** has no permission prompts; its extension prompts are answered in the terminal.
- **Muse**'s PermissionRequest hook fires before Muse decides whether to ask you at all, so Perch does not hold it: its Notification hook (sent only once a request still waits on you) shows that it asks, answered in the terminal. Its resume takes no words, so a reply to a closed Muse session opens it and leaves the words on the clipboard. `muse exec` runs and subagents get no row.
- **Cursor** approvals are read from its database (about 15 s late) and pressed in its window; a request older than four hours is dropped. Its hooks that can allow or deny are not installed, since they fire for every command. No questions, no new session (its `prompt` link cannot name a folder), and its transcripts hold no tool results, so no pull requests.
- **Cloud agents** (Claude Code cloud, Cursor cloud) are a list only: no transcript on this Mac, no hooks.
- **Herdr's app** (Herdr 0.1.11, hc 0.1.16) is a host: approvals and questions in it are shown on the card and answered in Herdr, as in any terminal; Open Herdr lands on them. hc's own status (working, blocked, done, idle) counts below hooks. A session opens again, or New session starts one, in a new Herdr tab. Its window shows the default core only. Driven in the real app with Claude Code and Codex: listing, Pick up across tabs, replies from the notch, an approval and a question shown and followed, the session you are in, reopening, New session through Where, a tmux pane inside a Herdr terminal, Pick up through a tmux client in a Herdr tab, a second hc core (Pick up attaches it in your terminal, a reply goes in through hc), and the attach fallback for a terminal in no tab. A session Herdr's window cannot show (another core, or in no tab) names the terminal it is attached in, not Herdr. Start Herdr with a clean environment: opened from inside the Claude app, its agents inherit `CLAUDE_CODE_CHILD_SESSION` and Claude Code stops saving its transcript ([spike](../spikes/herdr-app.md)).
- **Running detection** (`Agent.recognise`) knows Claude Code, Codex, OpenCode, pi, Oh My Pi (`omp`) and Muse (`muse`, `muse-bin-*`); one Perch does not recognise never counts as running, so Pick up starts a second copy.

- **Grok Bot and Dots** are personal agents in the cloud, each one long chat, with no transcript, hook or process on this Mac: a row per bot or dot from its app's saved state, written only while the app runs. A Grok Bot question with choices is answered from the notch (the choice pressed in its window in the background; words of your own go in as your next message); Dots has nothing to answer from the notch. They start on, like every new source. Grok Bot was driven in the real app against a throwaway bot: its avatar, its question on the card with its choices, Pick up to that bot with its reply box focused, the card following its answer within seconds, and a reply from the notch landing in its chat with you put back where you were. Dots was not: on this Mac its page in ChatGPT never loaded, and its saved copy was 17 days old, past the list's 14 days. Muse's own app (a personal agent) is not available in Israel and is not built.
- **Claude Duet** is Anthropic's personal agent app: channels in the cloud, each one long chat, with no hook, link or process per channel. A row per channel from the app's saved state, wearing the channel's own icon (its glyph from Duet's asset catalog, in the channel's colour). Duet writes down no state for a channel, so its words say it: you wrote last and it is at work, for ten minutes; it replied, which is news until you read it in Duet; an unread reply that ends on a question waits for you. What it asks is plain text, answered by your next message, so nothing is answered from the notch. Driven in the real app against Claude Duet 1.261214: the channels listed with their icons and words, the card, Pick up from the main channel to a channel and back (the window followed, and the reply box had the keyboard), and the channel in front known by the window's title. A reply from the notch was driven too: with another channel showing, Duet switched to the main channel, the words were pasted and sent, they showed in the channel's file, and you were put back where you were. Not driven: Duet started cold by Pick up, light mode's colours.
- **Oh My Pi** is pi with its own folder (`~/.omp`) and a title line before the header. Its approvals (only in an asking mode; the default never asks) are shown and answered in its terminal: no extension call can answer one. Its questions are held beside omp's own picker by Perch's extension, which stands in for omp's `ask` tool; whichever answers first wins. Driven against omp 18.14.1 with a local stand-in model (no omp login on this Mac): listing, status, a question answered from the notch, an approval shown, a reply, Pick up to its tmux pane, and New session (Perch ran `omp '<words>'` in a new Terminal window and found the session).
