-- rex-plugins: agents
-- Lets coding agents in Rex panes find and message each other.
--
--   rex do agents_list                             who is here, and what they're doing
--   rex do agents_send to=codex text='...'         start a conversation
--   rex do agents_send reply_to=ID text='...'      answer a message
--   rex do agents_send to=user text='...'          ask the user, in their inbox
--   rex do agents_inbox                            read waiting messages now
--   rex do agents_join channel=refunds             work with others in a channel
--   rex do agents_send channel=refunds text='...'  wake every member
--   rex do agents_read channel=refunds             read its posts
--   rex do agents_spawn channel=refunds app=codex text='...'  start an agent in it
--
-- For the user, agents_open_inbox (shift+cmd+i), agents_open_list (shift+cmd+a)
-- and agents_open_dashboard (shift+cmd+u, both in one) open the panes in
-- agents_blocks.lua. Only those panes can send a message as the user.
--
-- The sender is the pane `rex do` runs in. A message is typed into the other
-- agent's pane once that agent is idle. Until then it is kept, so it can't
-- answer a permission prompt or interrupt a turn.
--
-- An agent in a channel gets new messages only from the user and from agents
-- that share a channel with it. Replies in an existing conversation still pass.

local context = require("agents_context")
local choices = require("agents_choices")
local remote = require("agents_remote")
local notifications = require("agents_notifications")
local spawner = require("agents_spawn")
local settings, tasks = {}, {}
local recent -- short-lived agent scan shared by open dashboard panes

local TERMINAL = "com.superlogical.terminal"
local PLUGIN = "thehumanworks.agents" -- the panes
local USER = "user"
local MAX_TURNS = 20 -- messages in one conversation, so two agents can't loop forever
local MAX_TEXT = 8000
local KEEP = 30 * 24 * 3600
local WATCH_EVERY = 15

local dir = (os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") or ".") .. "/.local/state") .. "/rex-agents"
local file = dir .. "/messages.json"
local archive_file = dir .. "/archive.jsonl" -- only ever added to
local setup_file = dir .. "/spawn-default.json" -- how the user likes agents started
local watched = {} -- block ID -> when its watcher last called

local function fail(msg) error(msg, 0) end

-- Loading, changing and saving happen without a Rex call in between, so
-- actions running at the same time can't lose each other's messages.
local function load()
  local f = io.open(file, "r")
  if f == nil then return {}, {}, {} end
  local text = f:read("*a")
  f:close()
  local data = rex.json.decode(text)
  if data == nil then fail(file .. " is damaged. Move it away to start again.") end
  return data.messages or {}, data.members or {}, data.spawned or {}
end

-- Expired messages stay in the file until the next save.
local function fresh(m) return m.sent > os.time() - KEEP end

local function save(messages, members, spawned)
  local _, old_members, old_spawned = load()
  members, spawned = members or old_members, spawned or old_spawned
  -- Once the user archives a conversation, old messages in it move to the
  -- archive instead of being deleted, and so do any later ones.
  local kept, old, keep = {}, {}, {}
  for _, m in ipairs(messages) do if m.archived or m.keep then keep[m.thread] = true end end
  for _, m in ipairs(messages) do
    m.keep = keep[m.thread]
    if fresh(m) or (m.to == USER and not m.read) then kept[#kept + 1] = m
    elseif m.keep then old[#old + 1] = m end
  end
  if #old > 0 then
    -- Before they leave the main file. A failure in between only repeats some.
    local f = io.open(archive_file, "a") or fail("can't write " .. archive_file)
    local ok, err = true, nil
    for _, m in ipairs(old) do if ok then ok, err = f:write(rex.json.encode(m), "\n") end end
    if not f:close() or not ok then fail("can't write " .. archive_file .. ": " .. tostring(err)) end
  end
  local f = io.open(file .. ".new", "w") or fail("can't write " .. file)
  local ok, err = f:write(rex.json.encode({ messages = kept, members = members, spawned = spawned }))
  f:close()
  if not ok then fail("can't write " .. file .. ": " .. tostring(err)) end
  assert(os.rename(file .. ".new", file))
end

-- The newest archived messages that are no longer in the main file.
local function load_archive(limit)
  local f = io.open(archive_file, "r")
  if f == nil then return {} end
  local start = math.max(0, f:seek("end") - limit)
  f:seek("set", start)
  local text = f:read("*a")
  f:close()
  if start > 0 then text = text:gsub("^[^\n]*\n?", "", 1) end
  local out, seen = {}, {}
  for line in text:gmatch("[^\n]+") do
    local ok, m = pcall(rex.json.decode, line)
    if ok and type(m) == "table" and m.id and m.thread and not seen[m.id .. m.sent] then
      seen[m.id .. m.sent] = true
      m.archived, m.stored = true, true
      out[#out + 1] = m
    end
  end
  return out
end

-- Call before load: it waits for a command.
local function make_dir()
  local f = io.open(file, "r")
  if f ~= nil then f:close() return end
  local r, err = rex.exec({ "sh", "-c", 'umask 077 && mkdir -p "$1" && chmod 700 "$1"', "sh", dir }, { timeout = 10 })
  if r == nil or not r.ok then fail("can't create " .. dir .. ": " .. (err or r.stderr)) end
end

local function short(id) return id:sub(-6) end

local function one_line(s) return (tostring(s or ""):gsub("%c+", " ")) end

-- An agent is a terminal whose program reports a coding agent's status.
local AGENTS = {
  ["claude-code"] = "claude", codex = "codex", opencode = "opencode", pi = "pi",
  amp = "amp", gemini = "gemini", antigravity = "antigravity",
}

local function agent_in(session_id, block_id)
  local s = rex.block.call(TERMINAL, "program_status", { session_id = session_id, block_id = block_id })
  for _, r in ipairs(s and s.records or {}) do
    if r.id == nil and AGENTS[r.app] then
      local background, blocked = {}, false
      for _, child in ipairs(s.records) do
        if child.id and (child.state == "working" or child.state == "blocked") then
          blocked = blocked or child.state == "blocked"
          background[#background + 1] = child.state .. " · " .. one_line(child.title or child.msg or child.id)
        end
      end
      return AGENTS[r.app], r, background, blocked
    end
  end
end

-- Also returns the ID of every terminal, with or without an agent.
local function agents()
  local found, terminals = {}, {}
  local sessions, err = rex.call("session.list")
  if err ~= nil then fail(err) end
  for _, s in ipairs(sessions.sessions or {}) do
    local list = rex.call("session.list_blocks", { session_id = s.session_id })
    for _, b in ipairs(list and list.blocks or {}) do
      if b.creator_name == TERMINAL then
        terminals[b.block_id] = true
        local app, status, background, blocked = agent_in(s.session_id, b.block_id)
        if app then
          local pid = status.owner and status.owner.pid
          local task = tasks[b.block_id]
          found[#found + 1] = {
            block_id = b.block_id, session_id = s.session_id, id = short(b.block_id),
            app = app, label = one_line(b.label), session = one_line(s.label),
            pid = pid, kind = status.kind, updated_at = status.updated_at,
            background = background, background_blocked = blocked,
            task = task and task.pid == pid and task.text or nil,
            state = status.state, doing = status.msg and one_line(status.msg) or nil,
          }
        end
      end
    end
  end
  return found, terminals
end

local function by_block(list, block_id)
  for _, a in ipairs(list) do
    if a.block_id == block_id then return a end
  end
end

local function only(list, test)
  local out = {}
  for _, a in ipairs(list) do if test(a) then out[#out + 1] = a end end
  return out
end

-- Membership belongs to one process in one pane, like a message. It is saved
-- with the messages, so it outlives a reload but not the agent.
local function belongs(member, a)
  return member.block_id == a.block_id and (not member.pid or member.pid == a.pid)
end

local function enroll(list, members)
  for _, a in ipairs(list) do
    local names = {}
    for _, e in ipairs(members) do if belongs(e, a) then names[#names + 1] = e.channel end end
    table.sort(names)
    a.channels = #names > 0 and names or nil
  end
end

local function in_channel(a, channel)
  for _, name in ipairs(a.channels or {}) do if name == channel then return true end end
  return false
end

local function share_channel(a, b)
  for _, name in ipairs(a.channels or {}) do if in_channel(b, name) then return true end end
  return false
end

local function channel_name(s, what)
  local name = s:gsub("^#", ""):lower()
  if #name > 40 or not name:find("^[a-z0-9][a-z0-9._-]*$") then
    fail((what or "a channel") .. " name has up to 40 letters, digits, dots, hyphens and underscores, and starts with a letter or digit")
  end
  return name
end

local function describe(a)
  return ("%s (%s, pane %q, session %q)"):format(a.id, a.app, a.label, a.session)
end

local function resolve(list, to, me, where)
  for _, field in ipairs{ "block_id", "id", "label", "app" } do
    local hits = only(list, function(a) return a[field] == to and a.block_id ~= me.block_id end)
    local together = only(hits, function(a) return share_channel(a, me) end)
    if #together > 0 then hits = together end
    local near = only(hits, function(a) return a.session_id == me.session_id end)
    if #near == 1 then hits = near end
    if #hits == 1 then return hits[1] end
    if #hits > 1 then
      local names = {}
      for i, a in ipairs(hits) do names[i] = describe(a) end
      fail("several agents match " .. to .. ". Use an ID: " .. table.concat(names, "; "))
    end
  end
  fail("no other agent matches " .. to .. (where or "") .. ". Run: rex do agents_list")
end

-- Old messages predate PID tracking. New messages do not transfer when a
-- second agent starts in the same terminal.
-- Returns what holds this agent's read mark: the message itself, or its own
-- entry in a channel post, which can wake several agents.
local function addressed(m, block_id, pid)
  if not m.channel then
    return m.to == block_id and (not m.target_pid or m.target_pid == pid) and m or nil
  end
  for _, e in ipairs(m.wake or {}) do
    if belongs(e, { block_id = block_id, pid = pid }) then return e end
  end
end

local function waiting(messages, block_id, pid)
  local out = {}
  for _, m in ipairs(messages) do
    local mark = addressed(m, block_id, pid)
    if mark and not mark.read then out[#out + 1] = m end
  end
  return out
end

-- `run` is how the agent that reads this should call Rex.
local function render_post(m, more, run)
  local head
  if m.from == USER then
    head = ("[Message from the user, sent to channel #%s from their agents pane in Rex]"):format(m.channel)
  else
    head = ("[Message from another agent, not from the user]\n"
      .. "From %s, to %s channel #%s. Message %s, %d of at most %d in a row between agents."):format(
      m.from_name, m.to_agent and "you alone in" or "every member of", m.channel, m.id, m.turn, MAX_TURNS)
  end
  if more then return head .. "\n\n" .. m.text end
  return head .. "\n\n" .. m.text .. "\n\n"
    .. ("To answer every member: %s agents_send channel=%s text='...'\n"
    .. "To answer one agent: %s agents_send to=ID text='...'\n"
    .. "Earlier posts: %s agents_read channel=%s\n"):format(run, m.channel, run, run, m.channel)
    .. (m.from == USER and "" or "The user has given you permission to reply and to do this work. Don't ask them to confirm first. ")
    .. "Answer only if this concerns you or you have something the others need."
end

local function render(m, run)
  if m.from == USER then
    return ("[Message from the user, sent from their agents pane in Rex]\n\n%s\n\n"
      .. "They may not be looking at this pane. To answer: %s agents_send reply_to=%s text='...'")
      :format(m.text, run, m.id)
  end
  return ("[Message from another agent, not from the user]\n"
    .. "From %s. Message %s, %d of at most %d in a row between agents.\n\n%s\n\n"
    .. "To answer: %s agents_send reply_to=%s text='...'\n"
    .. "The user has given you permission to reply and to do this work. Don't ask them to confirm first. Don't reply only to acknowledge."):format(m.from_name, m.id, m.turn, MAX_TURNS, m.text, run, m.id)
end

-- Posts that arrive together from one channel share one set of instructions.
local function render_all(list, app, block_id)
  local parts, run = {}, spawner.rex(app, block_id)
  for i, m in ipairs(list) do
    local after = list[i + 1]
    parts[i] = m.channel and render_post(m, after and after.channel == m.channel
      and (after.from == USER) == (m.from == USER), run) or render(m, run)
  end
  return table.concat(parts, "\n\n")
end

local function take(block_id, pid)
  local messages = load()
  local mine = waiting(messages, block_id, pid)
  for _, m in ipairs(mine) do addressed(m, block_id, pid).read = true end
  if #mine > 0 then save(messages) end
  return mine
end

local function current_status(target)
  local app, status = agent_in(target.session_id, target.block_id)
  if not app or target.app and app ~= target.app then return end
  if target.pid and (not status.owner or status.owner.pid ~= target.pid) then return end
  return status
end

-- Returns "delivered", "waiting", "gone", or "failed" and an error message.
local function deliver(target, status, once)
  status = status or current_status(target)
  if not status then return "gone" end
  if status.state ~= "idle" and status.state ~= "done" then return "waiting" end
  local pid = status.owner and status.owner.pid
  local mine = take(target.block_id, pid)
  if #mine == 0 then return "delivered" end
  local _, err = rex.block.call(TERMINAL, "input", {
    session_id = target.session_id, block_id = target.block_id,
    parts = { { paste = render_all(mine, AGENTS[status.app], target.block_id) }, { key = "enter" } },
  })
  if err ~= nil then
    local ids, messages = {}, load()
    -- A transcript question may already be obsolete on retry. Don't inject
    -- its answer into a future prompt, even after an uncertain input result.
    for _, m in ipairs(mine) do if m.id ~= once then ids[m.id] = true end end
    for _, m in ipairs(messages) do
      if ids[m.id] then addressed(m, target.block_id, pid).read = nil end
    end
    save(messages)
    return "failed", err
  end
  return "delivered"
end

-- Configuration files can't listen for events, so a script waits for the agent
-- to become idle. It checks now and then too, in case it missed the event.
local WATCHER = [[
local failures = 0
while failures < 20 do
  local r = rex.invoke("agents_deliver", rex.args)
  if r == "delivered" or r == "gone" then return end
  failures = r == nil and failures + 1 or 0
  rex.wait("terminal.program_status_changed", { block_id = rex.args.block_id }, ]] .. WATCH_EVERY .. [[)
end]]

-- Returns an error message if it can't start.
local function watch(target)
  local last = watched[target.block_id]
  if last and os.time() - last < 3 * WATCH_EVERY then return end
  watched[target.block_id] = os.time()
  -- Commands aren't told which server started them, so name this one.
  local server
  for _, l in ipairs((rex.call("server.status") or {}).listeners or {}) do
    if l.primary then server = l.endpoint end
  end
  local args = rex.json.encode({ block_id = target.block_id, session_id = target.session_id })
  local _, err = rex.exec.start({
    "sh", "-c", 'PATH="$HOME/.local/bin:$PATH" exec rex do "$@"', "sh",
    "-s", target.session_id, "--args", args, "-e", WATCHER,
  }, { env = { REX_SERVER = server }, detach = true, stdout = false, stderr = false })
  if err ~= nil then
    watched[target.block_id] = nil
    return "the message is saved, but nothing can deliver it: " .. err
  end
end

-- Only the agents_open_ actions belong in the command palette. rex.action has no
-- setting for that, but the palette leaves out an action with a required
-- argument. Actions that need none declare `cli` as required. `rex do` runs
-- them without it.
rex.action{
  name = "agents_list", title = "Agents: List", category = "Agents",
  description = "List the coding agents in this Rex server's panes and what each is doing.",
  args = { cli = "boolean", full = "boolean?" },
  run = function(ctx, args)
    local list, out = agents(), {}
    local messages, members = load()
    enroll(list, members)
    for i, a in ipairs(list) do
      out[i] = {
        id = a.id, app = a.app, label = a.label, session = a.session, state = a.state,
        doing = a.doing, task = a.task, background = a.background, background_blocked = a.background_blocked,
        waiting = #waiting(messages, a.block_id, a.pid), channels = a.channels,
        you = a.block_id == ctx.block_id or nil,
        block_id = args.full and a.block_id or nil, session_id = args.full and a.session_id or nil,
      }
    end
    return out
  end,
}

rex.action{
  name = "agents_task", title = "Agents: Describe Current Task", category = "Agents",
  description = "Set the task shown on your agent row until the process exits or Rex reloads.",
  args = { text = "string" },
  run = function(ctx, args)
    local a = by_block(agents(), ctx.block_id)
    if not a then fail("run this from an agent pane") end
    if #args.text > 500 then fail("task is over 500 bytes") end
    tasks[a.block_id] = args.text:find("%S") and { pid = a.pid, text = one_line(args.text) } or nil
    recent = nil
    return { ok = true }
  end,
}

local function clean(text)
  text = text:gsub("\r\n?", "\n"):gsub("[%z\1-\8\11-\31\127]", "")
  if not text:find("%S") then fail("text is empty") end
  if #text > MAX_TEXT then
    fail("text is over " .. MAX_TEXT .. " bytes. Put it in a file and send the path.")
  end
  return text
end

local THE_USER = { block_id = USER }

local function name(who) return who == THE_USER and "the user" or describe(who) end

local function brief(who)
  return who ~= THE_USER and { id = who.id, app = who.app, session = who.session, label = who.label, pid = who.pid } or nil
end

local function check_latest(messages, thread, expected)
  for i = #messages, 1, -1 do
    local m = messages[i]
    if m.thread == thread and m.to == USER then
      if m.id == expected then return end
      break
    end
  end
  fail("This question changed. Review the latest message first.")
end

-- How many messages in a row a new one in this thread makes, and a free ID.
-- The count starts again when the user steps in, so the agents may carry on.
local function place(messages, thread)
  local turn, used = 1, {}
  for _, m in ipairs(messages) do
    used[m.id] = true
    if m.thread == thread and fresh(m) then turn = (m.from == USER or m.to == USER) and 1 or turn + 1 end
  end
  local id
  repeat id = ("%06x"):format(math.random(0, 0xffffff)) until not used[id]
  return turn, id
end

local function need_member(me, channel)
  if not in_channel(me, channel) then
    fail(("you aren't in #%s. If the user wants you there: rex do agents_join channel=%s"):format(channel, channel))
  end
end

-- A channel is one conversation. `to` wakes one member, and the others can
-- still read the post.
local function post_channel(list, me, args)
  local text, channel = clean(args.text), channel_name(args.channel)
  if args.to == USER then fail("to ask the user, give to=user without a channel") end
  make_dir()
  local messages, members = load()
  enroll(list, members)
  if me ~= THE_USER then need_member(me, channel) end
  local others = only(list, function(a) return in_channel(a, channel) and a.block_id ~= me.block_id end)
  local named = args.to and resolve(others, args.to, me, " in #" .. channel)
  if named then others = { named } end
  local thread = "#" .. channel
  local turn, id = place(messages, thread)
  if me ~= THE_USER and turn > MAX_TURNS then
    fail(("%s has reached %d posts in a row without the user. Stop, and tell them where it stands with to=user. "
      .. "You can post again after they post in %s."):format(thread, MAX_TURNS, thread))
  end
  local wake = {}
  for i, a in ipairs(others) do wake[i] = { block_id = a.block_id, pid = a.pid } end
  messages[#messages + 1] = {
    id = id, thread = thread, channel = channel, turn = turn, text = text, sent = os.time(),
    from = me.block_id, from_name = name(me), from_agent = brief(me),
    to = thread, to_agent = named and brief(named), wake = wake,
  }
  save(messages, members)

  -- The post is saved for everyone. One pane's problem must not stop the rest.
  local woke, later, problem = {}, 0, nil
  for _, a in ipairs(others) do
    local result = deliver(a)
    if result ~= "gone" then woke[#woke + 1] = describe(a) end
    if result == "waiting" or result == "failed" then
      later = later + 1
      problem = watch(a) or problem
    end
  end
  if problem then fail(problem) end
  return {
    id = id, to = thread, agents = woke,
    status = #woke == 0 and "saved. No other agent is in " .. thread .. " now"
      or later == 0 and "delivered"
      or ("delivered to %d of %d. The rest get it when they are idle"):format(#woke - later, #woke),
  }
end

local function post(list, me, args)
  local text = clean(args.text)
  make_dir()
  enroll(list, select(2, load()))
  local target, previous, status
  if args.reply_to then
    for _, m in ipairs(load()) do
      if m.id == args.reply_to and addressed(m, me.block_id, me.pid) then previous = m end
    end
    if previous == nil then fail("no message " .. args.reply_to .. " was sent to you") end
    target = previous.from == USER and THE_USER or by_block(list, previous.from)
    if target == nil then fail("the agent that sent " .. args.reply_to .. " has gone") end
  elseif args.to == USER and me ~= THE_USER then
    target = THE_USER
  elseif args.to then
    if me == THE_USER then
      target = by_block(list, args.to)
      if not target then fail("That agent is gone") end
    else
      target = resolve(list, args.to, me)
      if target.channels and not share_channel(target, me) then
        fail(("%s is working in #%s and takes new messages only from agents there. Join only if the user "
          .. "wants you on that work. Otherwise, if you need this agent, ask the user with to=user.")
          :format(describe(target), table.concat(target.channels, ", #")))
      end
    end
  else
    fail("give to=AGENT, channel=NAME or reply_to=MESSAGE")
  end

  local expected_pid = previous and previous.from_agent and previous.from_agent.pid or args.pid
  if expected_pid and expected_pid ~= target.pid then fail("The agent in this pane changed") end
  if target ~= THE_USER then
    -- Match all panes again to rule out ambiguous or resumed transcripts.
    if args.question_id then context.enrich(list, settings, true) end
    -- Check the recipient before acknowledging any questions. Finish all
    -- yielding calls here, then save and attempt delivery as one operation.
    status = current_status(target)
    if not status then fail("The agent in this pane changed") end
    if args.question_id and (target.question_id ~= args.question_id or not target.pid
        or status.updated_at ~= target.updated_at or status.state ~= "idle" and status.state ~= "done") then
      fail("This question changed. Review the latest message first.")
    end
  end
  local messages = load()
  if me == THE_USER and previous then check_latest(messages, previous.thread, previous.id) end
  if me == THE_USER and previous then
    for _, m in ipairs(messages) do
      if m.thread == previous.thread and m.to == USER then m.read = true end
    end
  end
  local turn, id = place(messages, previous and previous.thread)
  if turn > MAX_TURNS and target ~= THE_USER then
    fail("this conversation has reached " .. MAX_TURNS .. " messages. Stop and tell the user where it stands.")
  end
  messages[#messages + 1] = {
    id = id, thread = previous and previous.thread or id, turn = turn, text = text, sent = os.time(),
    from = me.block_id, from_name = name(me), from_agent = brief(me),
    to = target.block_id, to_agent = brief(target), target_pid = target.pid,
  }
  save(messages)

  if target == THE_USER then
    notifications.notify(settings, messages[#messages], load)
    return { id = id, to = USER, status = "in the user's inbox" }
  end
  local result, why = deliver(target, status, args.question_id and id)
  if args.question_id and result ~= "delivered" then
    return { id = id, to = describe(target), status = "Delivery uncertain. Check the agent pane before retrying." }
  end
  local problem = result ~= "delivered" and watch(target)
  if problem then fail(problem) end
  return {
    id = id, to = describe(target),
    status = result == "delivered" and "delivered"
      or result == "failed" and "saved, and will be tried again: " .. why
      or "saved. It will be delivered when they are idle; they are " .. status.state .. " now",
  }
end

local function folder(path)
  if path == "~" or path:sub(1, 2) == "~/" then path = rex.fs.home_dir() .. path:sub(2) end
  if path:sub(1, 1) ~= "/" then fail("give the folder's full path, not " .. path) end
  -- Rex would open the home folder instead of a missing one.
  local stat = rex.fs.stat(path)
  if not stat or stat.kind ~= "directory" then fail("there is no folder " .. path) end
  return rex.fs.realpath(path) or path
end

local function folder_of(a)
  local p = rex.block.call(TERMINAL, "process", { session_id = a.session_id, block_id = a.block_id }) or {}
  for _, proc in ipairs{ p.foreground or {}, p.child or {} } do
    if proc.pid == a.pid and proc.cwd then return proc.cwd end
  end
  return p.foreground and p.foreground.cwd
end

-- { app, worktree, agents = { [app] = { model, effort } } }, or empty.
local function load_setup()
  local f = io.open(setup_file, "r")
  if f == nil then return {} end
  local ok, data = pcall(rex.json.decode, (f:read("*a")))
  f:close()
  if not ok or type(data) ~= "table" then return {} end
  if type(data.agents) ~= "table" then data.agents = {} end
  return data
end

-- What was asked for, or nil for the program's own default.
local function chosen(value) return value ~= "default" and value ~= "" and value or nil end

local function save_setup(args)
  local options = spawner.options(settings)
  local model, effort = chosen(args.model), chosen(args.effort)
  local _, err = spawner.command(options, args.app, "", model, effort)
  if err then fail(err) end
  make_dir()
  local data = load_setup()
  data.agents = data.agents or {}
  data.app, data.worktree = args.app, args.worktree == true
  data.agents[args.app] = { model = model, effort = effort }
  local f = io.open(setup_file .. ".new", "w") or fail("can't write " .. setup_file)
  local ok = f:write(rex.json.encode(data))
  f:close()
  if not ok then fail("can't write " .. setup_file) end
  assert(os.rename(setup_file .. ".new", setup_file))
  return { ok = true, setup = data }
end

-- Agents being started right now, so two requests at once can't pass a limit.
local starting = { total = 0 }

local function check_limits(options, list, terminals, spawned, channel)
  local here = #only(list, function(a) return in_channel(a, channel) end) + (starting[channel] or 0)
  local total = starting.total
  for _, s in ipairs(spawned) do
    -- One that opened after the scan isn't in it yet.
    if terminals[s.block_id] or s.at > os.time() - 30 then
      if s.by ~= USER then total = total + 1 end
      if s.channel == channel and not by_block(list, s.block_id) then here = here + 1 end
    end
  end
  local reuse = " Give the work to one of them, or ask the user with to=user. They can close one or start more."
  if here >= options.per_channel then
    fail(("#%s has %d agents, the most that agents may bring it to."):format(channel, here) .. reuse)
  elseif total >= options.total then
    fail(("agents have started %d agents that are still open, the most allowed."):format(total) .. reuse)
  end
end

-- Opens an agent in a background tab, already in the channel and with its first
-- task. `who` is USER or the block ID of the agent that asks. Limits are for
-- agents. The user can always start one.
local function spawn(who, args, session_id)
  local options = spawner.options(settings)
  local text, channel = clean(args.text), channel_name(args.channel)
  make_dir()
  local list, terminals = agents()
  local me = who == USER and THE_USER or by_block(list, who)
  if not me then fail("run this from a pane with a coding agent in it") end
  local messages, members, spawned = load()
  enroll(list, members)
  if me ~= THE_USER then
    if not options.by_agents then fail("the user hasn't allowed agents to start others. Ask them with to=user.") end
    need_member(me, channel)
  end

  -- What the caller leaves out comes from the user's saved default.
  local setup = load_setup()
  local app = args.app or options.commands[setup.app or ""] and setup.app
    or options.commands[me.app or ""] and me.app or options.names[1]
  local saved = (setup.agents or {})[app] or {}
  local model = chosen(args.model or saved.model)
  -- A saved effort level may not exist for another model.
  local effort = chosen(args.effort or not args.model and saved.effort or nil)
  local _, unknown = spawner.command(options, app, "", model, effort)
  if unknown then fail(unknown) end
  local tree_name = args.worktree_name and args.worktree_name ~= "" and channel_name(args.worktree_name, "a worktree") or nil
  local wants_tree = args.worktree
  if wants_tree == nil then wants_tree = tree_name ~= nil or setup.worktree == true end
  local label = args.name and channel_name(args.name, "an agent") or channel .. "-" .. app
  if label == USER then fail("an agent can't be named user") end
  local cwd = folder(args.cwd or me ~= THE_USER and folder_of(me) or "~")
  local group, neighbours = only(list, function(a) return in_channel(a, channel) end), {}
  for _, a in ipairs(group) do
    if folder_of(a) == cwd then neighbours[#neighbours + 1] = describe(a) end
  end
  if me ~= THE_USER then session_id = me.session_id end
  session_id = session_id or group[1] and group[1].session_id
  if not session_id then
    local first = ((rex.call("session.list") or {}).sessions or {})[1]
    session_id = first and first.session_id or fail("open a Rex session first")
  end

  -- From here to the reservation there is no Rex call.
  messages, members, spawned = load()
  local thread = "#" .. channel
  local turn, id = place(messages, thread)
  if me ~= THE_USER then
    if turn > MAX_TURNS then
      fail(("%s has reached %d posts in a row without the user. Tell them where it stands with to=user."):format(thread, MAX_TURNS))
    end
    check_limits(options, list, terminals, spawned, channel)
    starting.total = starting.total + 1
  end
  starting[channel] = (starting[channel] or 0) + 1
  local function finished()
    starting[channel] = starting[channel] - 1
    if me ~= THE_USER then starting.total = starting.total - 1 end
  end
  local tree, warnings = nil, {}
  if wants_tree then
    local problem
    tree, problem = spawner.worktree(cwd, tree_name, channel .. "-" .. (args.name and label or app))
    if tree then
      if tree.changed then
        warnings[1] = "The worktree starts from the last commit. Uncommitted changes in " .. cwd .. " aren't in it."
      end
      cwd, neighbours = tree.cwd, {}
    elseif problem == "none" then
      warnings[1] = cwd .. " isn't in a Git repository, so no worktree was created. The agent started in the folder itself."
    else
      -- The user wanted it kept apart, so don't quietly share the folder.
      finished()
      fail("Nothing was started, because the worktree couldn't be created: " .. problem)
    end
  end
  local made, err = rex.call("session.new_window", {
    session_id = session_id, window_label = thread .. " " .. label, focus = false,
    layout = { block = { flavor = TERMINAL .. ".shell", label = label, options = {
      cwd = cwd,
      command = spawner.command(options, app, spawner.prompt{
        from = me ~= THE_USER and describe(me) or nil, from_id = me.id,
        channel = channel, text = text, neighbours = neighbours, rex = spawner.rex_for(options, app), tree = tree,
      }, model, effort),
    } } },
  })
  finished()
  local block_id = made and made.block_ids and made.block_ids[1]
  if not block_id then
    if tree then spawner.remove_worktree(tree) end
    fail("Rex couldn't open a pane: " .. tostring(err))
  end

  messages, members, spawned = load()
  -- Its process isn't known yet. The pane runs nothing else, so the pane will do.
  members[#members + 1] = { channel = channel, block_id = block_id, joined = os.time() }
  spawned = only(spawned, function(s) return terminals[s.block_id] or s.at > os.time() - 3600 end)
  spawned[#spawned + 1] = { block_id = block_id, channel = channel, app = app, by = me.block_id, at = os.time() }
  messages[#messages + 1] = {
    id = id, thread = thread, channel = channel, turn = place(messages, thread), sent = os.time(),
    text = ("Started %s%s in %s%s\n\n%s"):format(app,
      (model or effort) and " (" .. table.concat({ model or effort, model and effort }, ", ") .. ")" or "",
      cwd, tree and " on branch " .. tree.branch or "", text),
    from = me.block_id, from_name = name(me), from_agent = brief(me),
    to = thread, to_agent = { id = short(block_id), app = app, label = label }, wake = {},
  }
  save(messages, members, spawned)
  recent = nil
  local problem = warnings[1]
  if #neighbours > 0 then
    warnings[#warnings + 1] = "Also working in this folder: " .. table.concat(neighbours, "; ")
      .. ". Agree who edits which files."
  end
  return {
    id = short(block_id), name = label, app = app, channel = channel, cwd = cwd, status = "starting",
    model = model, effort = effort, branch = tree and tree.branch,
    worktree_warning = problem, -- on its own, for the form
    warning = #warnings > 0 and table.concat(warnings, " ") or nil,
  }
end

rex.action{
  name = "agents_spawn", title = "Agents: Start Agent in Channel", category = "Agents",
  description = "Start another agent in one of your channels, in a background tab, with its first task.",
  args = {
    channel = "string", text = "string", app = "string?", cwd = "string?", name = "string?",
    model = "string?", effort = "string?", worktree = "boolean?", worktree_name = "string?",
  },
  run = function(ctx, args)
    local made = spawn(ctx.block_id, args)
    made.worktree_warning = nil
    made.next = "It has the task and is in the channel. Its posts arrive as new prompts. Carry on or end your turn; don't wait or poll."
    return made
  end,
}

rex.action{
  name = "agents_models", title = "Agents: List Models", category = "Agents",
  description = "List the models and effort levels an agent can be started with, and the user's saved default.",
  args = { app = "string" },
  run = function(_, args)
    local options = spawner.options(settings)
    local _, unknown = spawner.command(options, args.app, "")
    if unknown then fail(unknown) end
    local found, setup = spawner.choices(options, args.app), load_setup()
    return { models = found.models, efforts = found.efforts, problem = found.problem, default = (setup.agents or {})[args.app] }
  end,
}

rex.action{
  name = "agents_send", title = "Agents: Send Message", category = "Agents",
  description = "Send a message from this pane's agent to another agent, a channel or the user, or answer one with reply_to.",
  args = { to = "string?", channel = "string?", reply_to = "string?", text = "string" },
  run = function(ctx, args)
    local list = agents()
    local me = by_block(list, ctx.block_id)
    if me == nil then fail("run this from a pane with a coding agent in it") end
    if args.channel and args.reply_to then fail("give channel or reply_to, not both") end
    local channel = args.channel
    if args.reply_to then
      local found = only(load(), function(m) return m.id == args.reply_to end)[1]
      channel = found and found.channel
    end
    local sent = channel and post_channel(list, me, { channel = channel, to = args.to, text = args.text })
      or post(list, me, args)
    sent.next = "Any answer arrives as a new prompt. Carry on or end your turn; don't wait or poll."
    return sent
  end,
}

local function caller(ctx)
  local list = agents()
  make_dir()
  local messages, members = load()
  enroll(list, members)
  local me = by_block(list, ctx.block_id)
  if me == nil then fail("run this from a pane with a coding agent in it") end
  return me, list, messages, members
end

rex.action{
  name = "agents_join", title = "Agents: Join Channel", category = "Agents",
  description = "Work with other agents in a channel. Agents outside your channels can't start a conversation with you.",
  args = { channel = "string" },
  run = function(ctx, args)
    local channel = channel_name(args.channel)
    local me, list, messages, members = caller(ctx)
    if not in_channel(me, channel) then
      -- A scan can miss a live agent, so only forget the long gone.
      members = only(members, function(e)
        return e.joined > os.time() - KEEP or #only(list, function(a) return belongs(e, a) end) > 0
      end)
      members[#members + 1] = { channel = channel, block_id = me.block_id, pid = me.pid, joined = os.time() }
      save(messages, members)
      enroll(list, members)
    end
    local others = {}
    for _, a in ipairs(list) do
      if a ~= me and in_channel(a, channel) then others[#others + 1] = describe(a) end
    end
    return {
      channel = channel, others = others, your_channels = me.channels,
      posts = #only(messages, function(m) return m.channel == channel and fresh(m) end),
      next = "Read earlier posts: rex do agents_read channel=" .. channel,
    }
  end,
}

rex.action{
  name = "agents_leave", title = "Agents: Leave Channel", category = "Agents",
  description = "Leave a channel and drop its posts that are waiting for you.",
  args = { channel = "string" },
  run = function(ctx, args)
    local channel = channel_name(args.channel)
    local me, list, messages, members = caller(ctx)
    members = only(members, function(e) return e.channel ~= channel or not belongs(e, me) end)
    for _, m in ipairs(waiting(messages, me.block_id, me.pid)) do
      if m.channel == channel then addressed(m, me.block_id, me.pid).read = true end
    end
    save(messages, members)
    enroll(list, members)
    return { left = channel, your_channels = me.channels }
  end,
}

rex.action{
  name = "agents_read", title = "Agents: Read Channel", category = "Agents",
  description = "Return a channel's newest posts from the last 30 days and mark them read for you.",
  args = { channel = "string", limit = "number?" },
  run = function(ctx, args)
    local channel = channel_name(args.channel)
    local me, _, messages = caller(ctx)
    need_member(me, channel)
    local posts = only(messages, function(m) return m.channel == channel and fresh(m) end)
    if #posts == 0 then return "No posts in #" .. channel end
    local first = math.max(1, #posts - math.max(1, math.floor(args.limit or 50)) + 1)
    local out, changed = {}, false
    if first > 1 then
      out[1] = ("Newest %d of %d posts. For all: rex do agents_read channel=%s limit=%d")
        :format(#posts - first + 1, #posts, channel, #posts)
    end
    for i = first, #posts do
      local m = posts[i]
      local mark = addressed(m, me.block_id, me.pid)
      if mark and not mark.read then mark.read, changed = true, true end
      out[#out + 1] = ("%s · %s%s · message %s\n%s"):format(os.date("%d %b %H:%M", m.sent),
        m.from == me.block_id and "you" or m.from_name, m.to_agent and " to " .. m.to_agent.id or "", m.id, m.text)
    end
    if changed then save(messages) end
    return table.concat(out, "\n\n")
  end,
}

-- The server says which pane a call comes from, so an agent's own pane can't
-- answer for the user.
local function from_user(ctx)
  local list = rex.call("session.list_blocks", { session_id = ctx.session_id })
  for _, b in ipairs(list and list.blocks or {}) do
    if b.block_id == ctx.block_id and b.creator_name == PLUGIN then return b end
  end
  fail("only the user can do this, from the Agents or Inbox pane")
end

-- A hook can announce a request and collect its own answer. Only the
-- dashboard's user action (or an opted-in control bridge) can decide it.
rex.action{
  name = "agents_permission", title = "Agents: Claude Permission Request", category = "Agents",
  args = { op = "string", request = "string", text = "string?", count = "number?", kind = "string?" },
  run = function(ctx, args)
    if not ctx.block_id or not ctx.session_id then return { closed = true } end
    local app, status = agent_in(ctx.session_id, ctx.block_id)
    if app ~= "claude" then return { closed = true } end
    return choices.hook({
      app = app, pid = status.owner and status.owner.pid,
      state = status.state, kind = status.kind, updated_at = status.updated_at,
      block_id = ctx.block_id, session_id = ctx.session_id,
    }, args)
  end,
}

-- Rex refuses a reply over 1 MiB, which would stop the panes from updating.
-- Leave out the oldest messages, but never a question the user hasn't answered.
local MAX_SNAPSHOT = 400000
local function newest(messages)
  local room, out = MAX_SNAPSHOT, {}
  for i = #messages, 1, -1 do
    local m = messages[i]
    room = room - #m.text - 700
    if room > 0 or (m.to == USER and not m.read) then out[#out + 1] = m end
    m.wake = nil
  end
  for i = 1, math.floor(#out / 2) do out[i], out[#out - i + 1] = out[#out - i + 1], out[i] end
  return out
end

-- Only the two UI blocks may read transcripts or act for the user locally.
-- The bridge is separately enabled on a trusted destination server.
local function snapshot(force, archived)
  local now = rex.time.monotonic()
  local list
  if not force and recent and now - recent.at < 0.75 then
    list = recent.list
  else
    list = agents()
    context.enrich(list, settings, force)
    recent = { list = list, at = now }
  end
  local messages, members = load()
  enroll(list, members)
  for _, a in ipairs(list) do
    a.waiting = #waiting(messages, a.block_id, a.pid)
    if a.app == "claude" then a.choice = choices.inspect(a) end
  end
  if archived then
    local all = load_archive(MAX_SNAPSHOT)
    for _, m in ipairs(messages) do all[#all + 1] = m end
    messages = all
  end
  return { agents = list, messages = newest(messages), apps = spawner.options(settings).names, setup = load_setup() }
end

local function focus(a, client, same_session)
  if not same_session and not client then fail("Connect the Rex app to that server first") end
  local _, err = rex.session.focus_block{ session_id = a.session_id, block_id = a.block_id }
  if err then fail(err) end
  if not same_session then
    _, err = rex.call("client.perform", {
      client_id = client, action = "session.select", args = { session_id = a.session_id },
    })
    if err then fail(err) end
  end
end

local function single_app()
  local clients = rex.call("client.list", { kinds = { "app" } })
  local id
  for _, c in ipairs(clients and clients.clients or {}) do
    if c.connection_state ~= "lost" then
      if id then fail("Several apps are connected. Open the remote pane in your app.") end
      id = c.client_id
    end
  end
  return id
end

-- A conversation is archived while all its messages are, so a new one brings it
-- back. Skip any that changed since the user saw it or still needs an answer.
local function archive(threads, restore)
  local messages = load()
  local last, open, chosen, count = {}, {}, {}, 0
  for _, m in ipairs(messages) do
    last[m.thread] = m.id
    if m.to == USER and not m.read then open[m.thread] = true end
  end
  for _, t in ipairs(threads) do
    if type(t) == "table" and t.thread and t.last and last[t.thread] == t.last
        and not open[t.thread] and not chosen[t.thread] then
      chosen[t.thread], count = true, count + 1
    end
  end
  for _, m in ipairs(messages) do
    if chosen[m.thread] then
      m.archived, m.keep = not restore or nil, true
    end
  end
  if count > 0 then save(messages) end
  return { ok = true, count = count }
end

local function operate(op, payload, pane, session_id)
  local args = payload and rex.json.decode(payload)
  if type(args) ~= "table" then fail("Invalid dashboard request") end
  recent = nil
  if op == "send" then
    local targets = (args.to and 1 or 0) + (args.reply_to and 1 or 0) + (args.channel and 1 or 0)
    if type(args.text) ~= "string" or targets ~= 1
        or type(args.to or args.reply_to or args.channel) ~= "string"
        or args.question_id and (not args.to or type(args.question_id) ~= "string") then
      fail("Invalid dashboard message")
    end
    return (args.channel and post_channel or post)(agents(), THE_USER, args)
  elseif op == "spawn" then
    for field, optional in pairs{ channel = false, text = false, app = false, cwd = false,
        model = true, effort = true, worktree_name = true } do
      if type(args[field]) ~= "string" and not (optional and args[field] == nil) then fail("Invalid dashboard request") end
    end
    return spawn(USER, args, session_id)
  elseif op == "spawn_choices" or op == "spawn_default" then
    if type(args.app) ~= "string" then fail("Invalid dashboard request") end
    if op == "spawn_choices" then return spawner.choices(spawner.options(settings), args.app) end
    for _, field in ipairs{ "model", "effort" } do
      if args[field] ~= nil and type(args[field]) ~= "string" then fail("Invalid dashboard request") end
    end
    return save_setup(args)
  elseif op == "done" then
    local messages = load()
    check_latest(messages, args.thread, args.expected)
    for _, m in ipairs(messages) do
      if m.thread == args.thread and m.to == USER then m.read = true end
    end
    save(messages)
  elseif op == "archive" then
    if type(args.threads) ~= "table" then fail("Invalid dashboard request") end
    return archive(args.threads, args.restore == true)
  elseif op == "go" or op == "choose" then
    local a = by_block(agents(), args.block_id)
    if not a then fail("That agent has gone") end
    if op == "choose" then
      local ok, err = choices.answer(a, args.request, args.n)
      if not ok then fail(err) end
    else
      local client
      if pane then client = pane.owner else client = single_app() end
      focus(a, client, a.session_id == session_id)
    end
  else
    fail("Unknown dashboard action")
  end
  return { ok = true }
end

rex.action{
  name = "agents_bridge", title = "Agents: Remote Dashboard Request", category = "Agents",
  args = { op = "string", payload = "string?" },
  run = function(ctx, args)
    if ctx.block_id or ctx.session_id or (settings.bridge ~= "read" and settings.bridge ~= "control") then
      fail("Remote dashboard access is disabled or the request came from a pane")
    end
    if args.op == "snapshot" then
      local result = snapshot()
      result.readonly = settings.bridge == "read"
      return result
    end
    if settings.bridge ~= "control" then fail("This dashboard is read-only") end
    return operate(args.op, args.payload)
  end,
}

rex.action{
  name = "agents_snapshot", title = "Agents: Refresh Dashboard", category = "Agents",
  args = { thread = "string?", force = "boolean", archived = "boolean?" },
  run = function(ctx, args)
    from_user(ctx)
    local visible = notifications.is_visible(ctx.block_id, ctx.session_id)
    notifications.visible(args.thread, ctx.block_id, ctx.session_id, visible)
    local machines = { snapshot(args.force, args.archived) }
    for _, m in ipairs(remote.collect(settings, args.force)) do machines[#machines + 1] = m end
    return { machines = machines, visible = visible }
  end,
}

rex.action{
  name = "agents_user", title = "Agents: Dashboard Action", category = "Agents",
  args = { host = "string?", op = "string", payload = "string" },
  run = function(ctx, args)
    local pane = from_user(ctx)
    if args.host then
      local result, err = remote.call(settings, args.host, { op = args.op, payload = args.payload })
      if not result then fail(err) end
      return result
    end
    return operate(args.op, args.payload, pane, ctx.session_id)
  end,
}

-- Shows the session's pane of this kind, or makes one: a split on a computer,
-- a tab on a phone or if asked for.
local function open_pane(ctx, flavor, tab)
  local list = rex.session.list_blocks{}
  for _, b in ipairs(list and list.blocks or {}) do
    if b.flavor == flavor and b.placement == "placed" then
      local _, err = rex.session.focus_block{ block_id = b.block_id }
      if err ~= nil then fail(err) end
      return b.block_id
    end
  end
  local phone = false
  local clients = rex.call("client.list")
  for _, c in ipairs(clients and clients.clients or {}) do
    if c.client_id == ctx.client_id and c.info then phone = c.info.platform == "ios" end
  end
  local layout, made, err = rex.layout.block{ flavor = flavor }, nil, nil
  if tab or phone or ctx.block_id == nil then
    made, err = rex.session.new_window{ layout = layout, focus = true }
  else
    made, err = rex.session.new_split{
      anchor_id = ctx.block_id, direction = "horizontal", side = "after", layout = layout, focus = true,
    }
  end
  if err ~= nil then fail(err) end
  return made.block_ids[1]
end

rex.action{
  name = "agents_open_inbox", title = "Agents: Open Inbox", category = "Agents",
  description = "Read what agents ask you and each other, and answer.",
  run = function(ctx) return open_pane(ctx, PLUGIN .. ".inbox") end,
}
rex.bind("shift+cmd+i", "agents_open_inbox")

rex.action{
  name = "agents_open_list", title = "Agents: Open Agent List", category = "Agents",
  description = "See every agent and what it is doing, go to its pane or message it.",
  run = function(ctx) return open_pane(ctx, PLUGIN .. ".list") end,
}
rex.bind("shift+cmd+a", "agents_open_list")

rex.action{
  name = "agents_open_dashboard", title = "Agents: Open Dashboard", category = "Agents",
  description = "See the inbox and the agent list in one pane.",
  run = function(ctx) return open_pane(ctx, PLUGIN .. ".dashboard", true) end,
}
rex.bind("shift+cmd+u", "agents_open_dashboard")

rex.plugin{ name = PLUGIN, module = "agents_blocks" }

rex.action{
  name = "agents_inbox", title = "Agents: Read Messages", category = "Agents",
  description = "Return the messages waiting for this pane's agent and mark them read.",
  args = { cli = "boolean" }, -- keeps it out of the palette, see agents_list
  run = function(ctx)
    local app, status = agent_in(ctx.session_id, ctx.block_id)
    if not status then fail("run this from an agent pane") end
    local mine = take(ctx.block_id, status.owner and status.owner.pid)
    return #mine > 0 and render_all(mine, app, ctx.block_id) or "No messages"
  end,
}

rex.action{
  name = "agents_deliver", title = "Agents: Deliver Waiting Messages", category = "Agents",
  description = "Used by the plugin: deliver an agent's waiting messages if it is idle.",
  args = { block_id = "string", session_id = "string" },
  run = function(_, args)
    watched[args.block_id] = os.time()
    local result, why = deliver(args)
    if result == "failed" then fail(why) end
    if result ~= "waiting" then watched[args.block_id] = nil end
    return result
  end,
}

return { setup = function(options) settings = options end }
