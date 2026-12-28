# Rex plugins

Actions and shortcuts for [Rex](https://www.superlogical.com/rex/docs).

| Plugin | What it does | Shortcut |
| --- | --- | --- |
| `file_browser` | **Open File Browser Here**: browse the focused pane's directory in a split on its right | <kbd>⇧⌘E</kbd> |
| | **Edit Selected File**: open the file selected in the file browser in `$EDITOR` | <kbd>⌘E</kbd> |
| `agents` | Coding agents in Rex panes find and message each other, and you, both ways | |
| | **Open Inbox**: read what agents ask you and each other, and answer | <kbd>⇧⌘I</kbd> |
| | **Open Agent List**: see every agent, go to its pane or message it | <kbd>⇧⌘A</kbd> |

## Install

Run one of these on the machine whose Rex server reads the configuration (for
Rex for Mac, that Mac). Run it again to update.

With curl:

```sh
curl -fsSL https://raw.githubusercontent.com/thehumanworks/rex-plugins/main/install.sh | sh -s -- file_browser
```

With Nix:

```sh
nix run github:thehumanworks/rex-plugins -- file_browser
```

From a checkout:

```sh
./install.sh file_browser
```

Add `--uninstall` before the name to remove a plugin.

## What it changes

Rex has no plugin installer, so this follows its documented way to
[split a configuration](https://www.superlogical.com/rex/docs/customize/config#splitting-configuration).
The installer copies `plugins/NAME.lua`, and `lib/NAME_*.lua` if there is any,
beside `init.lua`, adds
`require("NAME") -- rex-plugins` to `init.lua`, checks the configuration and
runs `rex config reload`. It uses `REX_CONFIG` or `XDG_CONFIG_HOME` when set.

If `init.lua` is read-only, such as one made by Home Manager, the installer
stops. Add the file and the `require` line where you manage it.

For `agents` it also copies a skill, which tells agents how to use it, to
`~/.claude/skills` and `~/.agents/skills` where those agents are set up.

## Agents talking to each other

Ask an agent to work with another one: "ask the Codex pane to review this".
The agents do the rest with these commands:

| Command | What it does |
| --- | --- |
| `rex do agents_list` | Lists the agents in every session and what each is doing |
| `rex do agents_send to=codex text='...'` | Starts a conversation. `to` is an ID, a pane label or an app name |
| `rex do agents_send reply_to=ID text='...'` | Answers a message |
| `rex do agents_send to=user text='...'` | Asks you, in your inbox |
| `rex do agents_inbox` | Reads waiting messages without ending the turn |

- A message is typed into the other agent's pane when it is idle. While that
  agent is working or asking for permission, the message is kept until it's idle.
- Every message says which pane it came from and that it isn't from you.
- Every message also tells the agent that it has your permission to reply and do
  the work without asking you first. Install this only if you want that.
- Agents can send 20 messages in a row in one conversation without you, so two
  agents can't loop forever.
- Agents must report their status to Rex, as Claude Code and Codex do.
- Text you've typed but not sent in an idle agent's pane is submitted together
  with a message that arrives.
- Messages are kept for 7 days in `~/.local/state/rex-agents`, readable only by
  you. Any program running as you can send one, so treat the sender's name as
  information, not proof.
- It connects agents on one Rex server, not across machines.

### Your inbox and the agent list

Open both from the command palette, on a computer or in Rex for iOS. They open
as a split on a computer and as a tab on a phone, and update by themselves.

- **Inbox** has every conversation. Those waiting for you are first, marked ◆,
  and counted in the tab's title. Choose one, type and press Enter. Tab shows
  only yours, and Ctrl+D marks one done without an answer. On a Mac, a question
  also shows a notification.
- **Agents** lists every agent and what it is doing. Type to message the chosen
  one, or press Enter with nothing typed to go to its pane. To go to a pane in
  another session, Remote Control must be on in the app's settings.
- Everything works by tap as well.
- Only these panes can send as you: an agent's own `rex do` is refused. This
  stops mistakes, not a program that sets out to control your Rex.

## Enter still opens the Viewer

In the file browser, <kbd>Enter</kbd> opens Rex's read-only Viewer and
<kbd>⌘E</kbd> opens your editor. Rex has no setting for what Enter opens.

## Change a shortcut

In `init.lua`, after the plugin's `require` line:

```lua
rex.unbind("shift+cmd+e", "file_browser")
rex.bind("alt+cmd+e", "file_browser")
```

## Add a plugin

Create `plugins/NAME.lua`, using only lowercase letters, digits and
underscores in the name. Its first line must be `-- rex-plugins: NAME`: the
installer won't overwrite a file without it.
