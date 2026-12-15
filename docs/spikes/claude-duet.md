# Spike: Claude Duet as a source

2026-12-15. Claude Duet 1.261214 on this Mac, `/Applications/Claude Duet.app`, executable `Aibo`, bundle id
`com.anthropic.aibo.macOS`, URL scheme `aibo://` (only settings, computers and share links seen in the binary; none opens a
channel). Read from its files, its preferences and its window's Accessibility tree. Nothing was clicked or typed, no link was
opened, nothing was sent.

## In short

Claude Duet is Anthropic's personal agent app (a native Swift app, internally "Aibo"), not a coding agent on this Mac. Work
happens in the cloud in **channels**: one main channel ("Everything", the agent named in `Aibo-Agents`) and named ones
(gym, business, money, mh-2027 here), each a long chat with threads under its messages and a Tasks list. The same family as
Grok Bot: no folder, no transcript of tool calls, no hook, no CLI, no process per session.

| Listed | Words and recap | Live status | Approvals | Questions | Reply | Pick up | New session | Pull requests |
|---|---|---|---|---|---|---|---|---|
| ✓ channels from its preferences | ~ its cached copy of each channel | ~ needs you and unread from its preferences; working not written down | ✗ answered in Duet | ✗ answered in Duet | ~ pasted into its reply box, not driven | ~ the app, then the channel in its sidebar, not driven | ✗ | ✗ |

## Evidence

All data lives in the group container `~/Library/Group Containers/Q6L2SF6YDW.com.anthropic.aibo.macOS.v2/`.

- **Listed ✓.** `Library/Preferences/Q6L2SF6YDW.com.anthropic.aibo.macOS.v2.plist`, keys prefixed
  `com-anthropic-aibo-macOS-account-<account>/org/<org>/`. `Aibo-Channels-Kept` (JSON data) is the channel list: `id`
  (`chan_…`), `name`, `topic`, `color`, `icon`, `made_at`, `last_message_at`, `is_archived`. `Aibo-Agents` names the main
  channel (`channelId`, `name`, `look`). `Aibo-Channel` is the one open now. The plist also holds device ids: read only the
  keys above.
- **Words ~.** `Library/Application Support/com.anthropic.aibo.macOS/accounts/<account>/claude.ai/orgs/<org>/aibo-threads/`:
  `chan_<id>.json` is a channel's recent messages (`sender` human or assistant, `content[].text`, `created_at`,
  `stop_reason` `end_turn` on every assistant message), `cmsg_<id>.json` a thread under one message (`channel_id`). Only
  text blocks: no tool calls. Written for channels opened on this Mac. `chat.sqlite` beside it (claude.ai chats, Cowork)
  was empty here.
- **Live status ~.** `Aibo-Channels-Kept-Home-Needs-You` (a count), `Aibo-Channel-Waits-Seen`, `Aibo-Channel-Chats-Seen`
  (last message read per channel) give needs you and unread. Working is not written down; the window's Accessibility tree
  showed no working mark on the sidebar's channel rows (`AXStaticText` "money, Unsent draft", "gym").
- **Approvals and questions ✗.** Asks are plain assistant text ("I'd like your yes before I deploy it") and draft cards in
  the chat; the answer is your next message. Nothing to hold or reply to from outside.
- **Reply ~.** The window has `AXTextArea` "Message Claude Duet" (`chat-input`) for the channel on screen: paste and
  Return through Accessibility, as for Grok Bot. Not driven.
- **Pick up ~.** No link opens a channel. Open the app, then press the channel's row in the sidebar (`AXOutline` "Sidebar").
  Not driven.
- **Running.** One app process, `Aibo`; channels run in the cloud.
- **New session ✗, pull requests ✗.** Channels are made in the app; no `gh` output reaches this Mac.
