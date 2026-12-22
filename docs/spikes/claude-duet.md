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
| ✓ channels from its preferences | ~ its cached copy of each channel | ~ unread from its preferences; working and waiting not written down | ✗ answered in Duet | ✗ answered in Duet | ✓ pasted into the channel's reply box | ✓ the app, then the channel in its sidebar | ✗ | ✗ |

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

## Built and driven (2026-12-22)

- **Pick up ✓.** Setting `AXSelected` on the channel's `AXRow` switches the window; its title then names the channel
  ("Everything" for the main one, a row in `AXOutline` "Top of sidebar"). Driven from Perch: Everything to gym and back.
- **Reply box.** `AXTextArea` "Message Claude Duet" only in the main channel; in a channel it is "Message #<name>", a word
  joiner (U+2060) after the #. The channel's view is built after the title changes and takes the focus as it settles, so
  the box is focused again until the app says it has the keyboard. A reply from the notch was sent into the main channel
  with a channel showing: pasted, sent, and in the channel's file as the next human message.
- **Waiting on you.** `Aibo-Channels-Kept-Home-Needs-You` is one count for the Tasks list, not per channel, and
  `Aibo-Channel-Waits-Seen` lists waits already seen. Nothing per channel says it waits, so Perch goes by the words: an
  unread reply that ends on a question.
- **In front.** The window's title is the channel, so the channel you are in is known without the preferences
  (`Aibo-Channel` lags a switch).

## Channel colours

Not an asset: no `.car` in the app holds them. `Aibo` builds its colour scale in code (around `0x108547000`, each step as sRGB
doubles, two variants picked by a flag; the second is the one drawn). Read out by following the instructions, not by
sampling the screen. A channel's line in the sidebar, dark mode, checked against channels on screen (a screenshot is
Display P3, so convert before comparing):

| `color` | hue | value |
|---|---|---|
| cactus | green | `#72D071` |
| heather | violet | `#B8ABF7` |
| mineral | teal | `#50D3B7` |
| rose | pink | `#F297BB` |
| cornflower | blue | `#84B9F3` |
| clay | orange | `#F39E77` |

Plum `#827DBD`, ochre `#E49C06`, clover `#72D071` and jade `#00B894` come from the tint switch at `0x105e06ae8` (the one that
gives clay, cactus, heather, mineral and plum their brand colours). No channel here wears one, so the sidebar's own step
for them is not checked.
