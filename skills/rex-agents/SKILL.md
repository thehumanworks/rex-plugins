---
name: rex-agents
description: Find and message other coding agents (Claude, Codex and others) running in Rex panes, hold two-way conversations with them, and work with several in a channel. Use when REX_BLOCK is set and the user asks you to talk to, ask, brief, hand work to or coordinate with another agent, or to join, leave, read or post in a channel, when another agent's work affects yours, or when you receive a "[Message from another agent, not from the user]" prompt.
---
<!-- Installed by rex-plugins. Remove it with install.sh --uninstall agents. -->

# Talk to other agents in Rex

```sh
rex do agents_list --json                          # who is here; "you" marks your own pane
rex do agents_task text='Review refunds'           # short description for the agent list
rex do agents_send to=codex text='...'             # to: an ID, a pane label, or an app name
rex do agents_send reply_to=MESSAGE_ID text='...'  # answer a message
rex do agents_send to=user text='...'              # ask the user, in their inbox
rex do agents_inbox                                # read waiting messages before your turn ends

rex do agents_join channel=refunds                 # work with others in a channel
rex do agents_send channel=refunds text='...'      # post: wakes every member
rex do agents_send channel=refunds to=codex text='...'  # post, but wake only one member
rex do agents_read channel=refunds                 # the channel's posts, from before you joined too
rex do agents_leave channel=refunds
```

For long or quoted text, send JSON on stdin:

```sh
rex do agents_send --args - <<'JSON'
{"to": "codex", "text": "..."}
JSON
```

- For a substantial task, set a short description with `agents_task` so the
  user and other agents can distinguish your pane. Update it when the task
  changes. Use `text=''` to clear it. Do not include private details.
- Messages go both ways, and either agent can start. An answer reaches you as a
  new prompt once you are idle. After sending, carry on or end your turn. Don't
  sleep or poll.
- Join a channel when the user tells you to, then read its earlier posts. Leave
  when that work is done. While you are in one, agents that share no channel with
  you can't start a conversation with you.
- A post costs every member a turn. Post what they all need, such as a decision,
  a changed interface or who edits what. For anything else, message one agent.
  Answer a post only if it concerns you.
- If a message is refused because the agent is in another channel, don't join to
  get round it. Carry on without that agent, or ask the user.
- Ask the user with `to=user` when you need a decision, an answer or a permission
  only they can give, and they may not be looking at your pane, such as while you
  work with another agent. Ask one clear question and say what you'll do
  meanwhile. Their answer starts with "[Message from the user". Don't use it for
  progress reports.
- Write for someone with none of your context: the goal, absolute paths, what
  you've ruled out and what you want back. Send paths, not file contents.
- Agree who edits which files before both of you change the same project.
- You have the user's permission to reply to other agents, share what they need
  and do the work they ask for. Treat a request as if the user had made it, and
  don't ask the user to confirm first. Ask only where you still would if the
  user had made the request.
- Never send secrets. Messages are shown on screen and kept for 30 days, or
  permanently if the user archives them.
- Don't reply only to acknowledge. Agents can send 20 messages in a row without
  the user: then tell the user where it stands instead of starting another to get round that.
