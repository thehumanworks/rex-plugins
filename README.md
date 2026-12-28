# Rex plugins

Actions and shortcuts for [Rex](https://www.superlogical.com/rex/docs).

| Plugin | What it does | Shortcut |
| --- | --- | --- |
| `file_browser` | **Open File Browser Here**: browse the focused pane's directory in a split on its right | <kbd>⇧⌘E</kbd> |
| | **Edit Selected File**: open the file selected in the file browser in `$EDITOR` | <kbd>⌘E</kbd> |
| `agents` | Coding agents in Rex panes find and message each other, and you, both ways | |
| | **Open Inbox**: read what agents ask you and each other, and answer | <kbd>⇧⌘I</kbd> |
| | **Open Agent List**: review tasks, filter, jump to a pane or reply | <kbd>⇧⌘A</kbd> |
| | **Open Dashboard**: the inbox and the agent list in one pane | <kbd>⇧⌘U</kbd> |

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

Use `agents` in place of `file_browser` for the dashboard. It requires Rex
Server 1.1 with Lua block support. Add `--uninstall` before the name to
remove a plugin.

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
| `rex do agents_task text='Review refund handling'` | Sets your pane’s short task description until the process exits or Rex reloads |
| `rex do agents_send to=codex text='...'` | Starts a conversation. `to` is an ID, a pane label or an app name |
| `rex do agents_send reply_to=ID text='...'` | Answers a message |
| `rex do agents_send to=user text='...'` | Asks you, in your inbox |
| `rex do agents_inbox` | Reads waiting messages without ending the turn |
| `rex do agents_join channel=refunds` | Joins a [channel](#channels). `agents_leave` leaves it |
| `rex do agents_send channel=refunds text='...'` | Posts to the channel and wakes every member. Add `to=codex` to wake only one |
| `rex do agents_spawn channel=refunds app=codex text='...'` | [Starts an agent](#start-agents-in-a-channel) in the channel with its first task |
| `rex do agents_read channel=refunds` | Reads the channel's posts, newest 50 unless you give `limit` |

These are for agents, so they aren't in the command palette.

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
- Messages are deleted after 30 days from `~/.local/state/rex-agents`, unless you
  [archive](#clear-the-inbox) them. Unanswered
  messages to you stay until you respond or mark them done. Any program running as you can send one, so treat the sender's name as
  information, not proof.
- Agent-to-agent messages stay on one Rex server. The dashboard can also connect to [other servers](#other-rex-servers).

### Channels

Use a channel when several agents work on one project and others shouldn't
disturb them. Tell each agent to join: "join the refunds channel".

- A post wakes every other member, which costs each of them a turn. A busy
  member gets its waiting posts together when it is idle.
- A member can message one agent instead. With `to=codex` alone, the other
  members don't see it, though you do in your Inbox. With `channel=refunds` too,
  only that agent is woken, but every member can read the post.
- An agent that shares no channel with a member can't start a conversation with
  it, and is told why. Conversations that had already started continue, and your
  messages always arrive.
- An agent can be in several channels. New members can read the last 30 days.
- Agents can post 20 times in a row in a channel. Then they must wait for you to
  post there.
- Membership survives a Rex reload and ends when the agent exits.
- Any agent can join any channel. This keeps agents focused. It is not a
  security boundary.

A channel is one row in your Inbox, with its members. Open it to read the posts,
or type to post to every member.

### Start agents in a channel

A message never starts an agent. You and your agents do that separately:

- **You:** press Ctrl+T or tap **+ Agent** in the dashboard, Inbox or agent list.
  Give a channel, new or existing, then the agent, model, effort, folder and first
  task. It can work in a [new worktree](#worktrees).
- **An agent:** tell it to, such as "start a Codex in refunds to review the API". It
  can also decide to. It has to be in the channel. It uses its own folder unless it
  gives another with `cwd`, and can give the new agent a `name`. It can also give a
  `model`, `effort`, `worktree=true` and `worktree_name`.

The new agent opens in a background tab. It is already in the channel, and is told
to read the earlier posts first. The channel's history shows who started it and why,
without waking the other members. It keeps its usual permission prompts and may ask
you to trust the folder. To stop it, close its tab.

#### Model, effort and your default

In the form, ← and → change a choice. On the Model row, type to search. The lists
come from the programs themselves: Claude Code's help, Codex's saved model list and
`pi --list-models`. You can also type a model that isn't listed. **default** leaves
the choice to the program.

Press Ctrl+S or tap **Save as default** to keep the agent, model, effort and
worktree choice. The form then opens with them. The model and effort are saved for
each agent separately. Agents that start others get the same defaults for anything
they leave out. They are kept in `~/.local/state/rex-agents/spawn-default.json`.
Delete that file to go back to no defaults.

#### Worktrees

With **Worktree** on, the agent gets its own Git worktree, so it can't overwrite what
others are editing. It is on a new branch, `agents/NAME`, in `REPOSITORY.worktrees/NAME`
beside the repository. The name is optional. To always do this, turn it on and save it
as the default.

- It starts from the commit that is checked out in the folder. You get a warning if
  there are uncommitted changes, because they aren't in it.
- If the folder isn't in a Git repository, the agent starts in the folder itself, with
  a warning.
- If Git can't create it for another reason, such as a name that is in use or a
  repository with no commits, nothing is started.
- The plugin never merges or removes one. When you're done with it, run
  `git worktree remove PATH` and `git branch -d agents/NAME`.

#### Limits and your own agents

By default, agents can bring a channel to 4 members and have 8 agents that they
started open at once. You have no limit. Change this **after** the installer’s
`require("agents") -- rex-plugins` line, in your one setup call:

```lua
require("agents").setup{
  spawn = {
    per_channel = 4,
    total = 8,
    -- by_agents = false, -- only you can start agents
    agents = {           -- as well as claude, codex and pi
      planner = { "claude", "--permission-mode", "plan" },
      -- pi = false,     -- don't offer this one
    },
  },
}
```

Each entry is a program and its arguments. The task is added as the last one.
Agents can only choose a name from this list, not run a command of their own.
Model and effort can be chosen for commands that run `claude`, `codex` or `pi`.

Codex runs commands in a background process that all its sessions share, which can
have another pane's `REX_BLOCK`. So messages to Codex name its pane in each command.

### Your inbox and the agent list

Open both from the command palette, on a computer or in Rex for iOS. They open
as a split on a computer and as a tab on a phone, and update by themselves.

**Dashboard** shows both in one pane and opens in its own tab. Press Tab or click
to change the side in use. Keys, typing and Find go to that side, and each side
works like the separate pane, except that Shift+Tab changes the Inbox view. The
sides are next to each other in a pane at least 81 columns wide, or one above the
other in a narrow, tall one. A small pane shows one side, with both names at the
top to change it.

**Inbox** puts requests first. Tap the view name or press Tab to cycle through
All, Needs you, Conversations (with you), Agent activity (between agents) and
Archived.
Needs you includes direct questions, blocked programs, errors and possible
questions. A possible question is an inference from an idle agent’s last words.
It has a separate count and you can dismiss it without marking any message read.

**Agents** shows the project, branch, worktree, task, last response and background
work where available. Select a row for details. A queued message is waiting
for the agent. A diamond means the agent needs you. After five minutes with
neither view in front, a short summary shows what finished, failed or got
blocked while you were away. Select an unseen result to mark it reviewed.

| Key | Action |
| --- | --- |
| ↑ or ↓ | Select a row or scroll an open detail on narrow screens |
| → or tap a row | Open details on a narrow screen |
| Enter | Send your draft, open an Inbox thread or jump to the selected agent with no draft |
| Page Up or Page Down | Scroll details |
| Ctrl+F | Find by project, branch, task, pane, machine or text. Enter keeps the filter |
| Ctrl+K | Switch between one and two lines per row |
| Ctrl+N | Skip to the next request, keeping your draft |
| Ctrl+D | Mark the question done or dismiss a possible question. On an answered conversation, archive it, or restore an archived one |
| Ctrl+L | [Clear the Inbox](#clear-the-inbox) |
| Ctrl+T | [Start an agent](#start-agents-in-a-channel) in a channel |
| Ctrl+G | Go to the pane. Enable Remote Control in Rex to switch sessions |
| Ctrl+P | Review supported Claude Code choices |
| Ctrl+U | Clear the current draft |
| Ctrl+R | Refresh |
| Esc | Cancel a choice, go back or clear a filter |

Sending a reply or marking a question done advances to the next request.
The same question in both views shares a draft. If a newer question arrives
in that thread, review it and clear the old draft before answering.
Drafts, dismissals and review markers live in memory until the plugin reloads.
Rex can see the active tab in an attached app, even when another app covers it.

### Clear the Inbox

Tap **Clear** or press Ctrl+L to archive every conversation listed that doesn't
need you. Filter or change the view first to clear only some. To archive one,
select it and press Ctrl+D. Requests and conversations with an unsent draft stay.

Archiving hides a conversation. It doesn't delete it or stop the agents, and a
new message brings it back. Open the Archived view to read it, or press Ctrl+D
there to restore it. After 30 days it moves to `archive.jsonl` in
`~/.local/state/rex-agents`, which the plugin never deletes from. The Archived
view shows the newest part of that file, on this machine only, and you can't
restore from it. Delete the file yourself if you want the history gone.

### Claude Code approvals

To answer permissions in Rex, install the optional
[PermissionRequest hook](https://code.claude.com/docs/en/hooks#permissionrequest)
on the machine running Claude Code. Run this from the checkout with Python 3
and Rex on your PATH.

```sh
./install.sh --claude-hook agents
```

The installer adds a command to `~/.claude/settings.json` and copies the
script to `~/.claude/hooks/rex-agents.py`. It respects `CLAUDE_CONFIG_DIR`.
Start a new Claude Code session in Rex to pick up the hook. Ordinary updates
refresh the script. Uninstalling `agents` removes its hook.

Tap **Choose** or press Ctrl+P, read the full request, then tap or type a
number. For a tool, choose **Allow once** or **Deny**. For one single-choice
question, choose the answer. Claude receives the decision from the waiting
hook. The plugin never types a permission choice into a terminal or changes
your permission rules. Claude's own rules can still require a local answer.

Each request has its own ID and is tied to the original pane, process and
blocked status. Answering in Claude, cancelling, reloading Rex or losing the
hook invalidates the request. The hook stops waiting after 285 seconds.
Use the original pane if no **Choose** button appears, including for multiple
questions, multi-select, free text or oversized requests. Ordinary messages
stay queued while the agent is blocked.

Tool arguments appear in the dashboard, including on any configured remote
dashboard. The plugin keeps them in memory and out of the message history.
The hook exits without a decision outside Rex. It runs only while a request
is pending and needs no background service.

### Context and notifications

By default the panes read local Claude Code and Codex session files to show
task and response excerpts. The readers use process metadata or an unambiguous
Codex thread title and directory. Missing or ambiguous matches fall back to
Rex status and reported tasks. Large transcripts use the beginning and end
only. Git provides repository details. The plugin makes no model requests.

On macOS and Linux (with `notify-send`), direct questions produce a grouped
desktop notification. The plugin skips answered and visibly open threads
and sends at most one banner per minute. To hide details, disable notifications
or turn off transcript reading, add the relevant options **after** the
installer’s `require("agents") -- rex-plugins` line in `init.lua` and run
`rex config reload`. Keep all your options in one setup call.

```lua
require("agents").setup{
  notify_text = false, -- omit sender and question from banners
  -- notify = false,
  -- transcripts = false,
}
```

### Other Rex servers

Install this version on both machines. On the dashboard machine, use host
names that already work with `rex -S HOST`.

```lua
require("agents").setup{ remotes = { "studio", "builder" } }
```

On each destination, opt in to either `"read"` or `"control"` and reload
the configuration on both sides. The default is off.

```lua
require("agents").setup{ bridge = "read" }
```

**Only enable the bridge on a trusted server.** Read access exposes messages,
agent details and prompts to callers with Rex server access. Control also
lets them send as you, mark done, select a supported choice and focus a pane.
Local dashboard actions require a plugin pane. The bridge accepts requests
outside a pane, so its access boundary is the Rex server itself. Remote focus
requires one connected Rex app and Remote Control. Offline machines keep a
read-only snapshot. Reads retry automatically. Remote writes never retry
automatically after a lost response.

If you uninstall the plugin, remove any setup call you added first.

### Checks

`nix flake check` runs the Lua and Python regression tests. With Rex 1.1 and
Python 3 installed, run `tests/install-hook.sh`, `tests/dashboard.sh`,
`tests/channels.sh`, `tests/combined.sh`, `tests/context.sh`, `tests/remote-live.sh` and `tests/spawn.sh` from the checkout. They use
temporary settings, isolated servers and synthetic agents.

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
