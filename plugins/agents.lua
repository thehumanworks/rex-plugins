-- rex-plugins: agents
-- Lets coding agents in Rex panes find and message each other.
--
--   rex do agents_list                             who is here, and what they're doing
--   rex do agents_send to=codex text='...'         start a conversation
--   rex do agents_send reply_to=ID text='...'      answer a message
--   rex do agents_send to=user text='...'          ask the user, in their inbox
--   rex do agents_inbox                            read waiting messages now
--
-- For the user, agents_open_inbox (shift+cmd+i) and agents_open_list
-- (shift+cmd+a) open the panes in agents_blocks.lua. Only those panes can send
-- a message as the user.
--
-- The sender is the pane `rex do` runs in. A message is typed into the other
-- agent's pane once that agent is idle. Until then it is kept, so it can't
-- answer a permission prompt or interrupt a turn.

local TERMINAL = "com.superlogical.terminal"
local PLUGIN = "thehumanworks.agents" -- the panes
local USER = "user"
local MAX_TURNS = 20 -- messages in one conversation, so two agents can't loop forever
local MAX_TEXT = 8000
local KEEP = 7 * 24 * 3600
local WATCH_EVERY = 15

local dir = (os.getenv("XDG_STATE_HOME") or (os.getenv("HOME") or ".") .. "/.local/state") .. "/rex-agents"
local file = dir .. "/messages.json"
local watched = {} -- block ID -> when its watcher last called

local function fail(msg) error(msg, 0) end

-- Loading, changing and saving happen without a Rex call in between, so
-- actions running at the same time can't lose each other's messages.
local function load()
  local f = io.open(file, "r")
  if f == nil then return {} end
  local text = f:read("*a")
  f:close()
  local data = rex.json.decode(text)
  if data == nil then fail(file .. " is damaged. Move it away to start again.") end
  return data.messages or {}
end

local function save(messages)
  local kept = {}
  for _, m in ipairs(messages) do
    if m.sent > os.time() - KEEP or (m.to == USER and not m.read) then kept[#kept + 1] = m end
  end
  local f = io.open(file .. ".new", "w") or fail("can't write " .. file)
  local ok, err = f:write(rex.json.encode({ messages = kept }))
  f:close()
  if not ok then fail("can't write " .. file .. ": " .. tostring(err)) end
  assert(os.rename(file .. ".new", file))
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
    if r.id == nil and AGENTS[r.app] then return AGENTS[r.app], r end
  end
end

local function agents()
  local found = {}
  local sessions, err = rex.call("session.list")
  if err ~= nil then fail(err) end
  for _, s in ipairs(sessions.sessions or {}) do
    local list = rex.call("session.list_blocks", { session_id = s.session_id })
    for _, b in ipairs(list and list.blocks or {}) do
      if b.creator_name == TERMINAL then
        local app, status = agent_in(s.session_id, b.block_id)
        if app then
          found[#found + 1] = {
            block_id = b.block_id, session_id = s.session_id, id = short(b.block_id),
            app = app, label = one_line(b.label), session = one_line(s.label),
            state = status.state, doing = status.msg and one_line(status.msg) or nil,
          }
        end
      end
    end
  end
  return found
end

local function by_block(list, block_id)
  for _, a in ipairs(list) do
    if a.block_id == block_id then return a end
  end
end

local function describe(a)
  return ("%s (%s, pane %q, session %q)"):format(a.id, a.app, a.label, a.session)
end

local function resolve(list, to, me)
  for _, field in ipairs{ "block_id", "id", "label", "app" } do
    local hits, near = {}, {}
    for _, a in ipairs(list) do
      if a[field] == to and a.block_id ~= me.block_id then
        hits[#hits + 1] = a
        if a.session_id == me.session_id then near[#near + 1] = a end
      end
    end
    if #hits > 1 and #near == 1 then hits = near end
    if #hits == 1 then return hits[1] end
    if #hits > 1 then
      local names = {}
      for i, a in ipairs(hits) do names[i] = describe(a) end
      fail("several agents match " .. to .. ". Use an ID: " .. table.concat(names, "; "))
    end
  end
  fail("no other agent matches " .. to .. ". Run: rex do agents_list")
end

local function waiting(messages, block_id)
  local out = {}
  for _, m in ipairs(messages) do
    if m.to == block_id and not m.read then out[#out + 1] = m end
  end
  return out
end

local function render(m)
  if m.from == USER then
    return ("[Message from the user, sent from their agents pane in Rex]\n\n%s\n\n"
      .. "They may not be looking at this pane. To answer: rex do agents_send reply_to=%s text='...'")
      :format(m.text, m.id)
  end
  return ("[Message from another agent, not from the user]\n"
    .. "From %s. Message %s, %d of at most %d in a row between agents.\n\n%s\n\n"
    .. "To answer: rex do agents_send reply_to=%s text='...'\n"
    .. "The user has given you permission to reply and to do this work. Don't ask them to confirm first. Don't reply only to acknowledge."):format(m.from_name, m.id, m.turn, MAX_TURNS, m.text, m.id)
end

local function take(block_id)
  local messages = load()
  local mine = waiting(messages, block_id)
  for _, m in ipairs(mine) do m.read = true end
  if #mine > 0 then save(messages) end
  return mine
end

-- Returns "delivered", "waiting", "gone", or "failed" and an error message.
local function deliver(target)
  local app, status = agent_in(target.session_id, target.block_id)
  if app == nil then return "gone" end
  if status.state ~= "idle" and status.state ~= "done" then return "waiting" end
  local mine = take(target.block_id)
  if #mine == 0 then return "delivered" end
  local parts = {}
  for i, m in ipairs(mine) do parts[i] = render(m) end
  local _, err = rex.block.call(TERMINAL, "input", {
    session_id = target.session_id, block_id = target.block_id,
    parts = { { paste = table.concat(parts, "\n\n") }, { key = "enter" } },
  })
  if err ~= nil then
    local ids, messages = {}, load()
    for _, m in ipairs(mine) do ids[m.id] = true end
    for _, m in ipairs(messages) do if ids[m.id] then m.read = nil end end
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
    fail("the message is saved, but nothing can deliver it: " .. err)
  end
end

rex.action{
  name = "agents_list", title = "Agents: List", category = "Agents",
  description = "List the coding agents in this Rex server's panes and what each is doing.",
  args = { full = "boolean?" },
  run = function(ctx, args)
    local messages, out = load(), {}
    for i, a in ipairs(agents()) do
      out[i] = {
        id = a.id, app = a.app, label = a.label, session = a.session, state = a.state,
        doing = a.doing, waiting = #waiting(messages, a.block_id),
        you = a.block_id == ctx.block_id or nil,
        block_id = args.full and a.block_id or nil, session_id = args.full and a.session_id or nil,
      }
    end
    return out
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
  return who ~= THE_USER and { id = who.id, app = who.app, session = who.session } or nil
end

-- A macOS notification, as in Rex's Lua Events page. The text is an argument,
-- not part of the script.
local function notify(title, text)
  local f = io.open("/usr/bin/osascript", "r")
  if f == nil then return end
  f:close()
  rex.exec.start({
    "/usr/bin/osascript", "-e", "on run argv",
    "-e", "display notification (item 2 of argv) with title (item 1 of argv)", "-e", "end run",
    title, one_line(text):sub(1, 200),
  }, { detach = true, stdout = false, stderr = false })
end

-- Saves a message from `me` and delivers it. `args` has text, and to or reply_to.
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

local function post(list, me, args)
  local text = clean(args.text)
  make_dir()
  local target, previous
  if args.reply_to then
    for _, m in ipairs(load()) do
      if m.id == args.reply_to and m.to == me.block_id then previous = m end
    end
    if previous == nil then fail("no message " .. args.reply_to .. " was sent to you") end
    target = previous.from == USER and THE_USER or by_block(list, previous.from)
    if target == nil then fail("the agent that sent " .. args.reply_to .. " has gone") end
  elseif args.to == USER and me ~= THE_USER then
    target = THE_USER
  elseif args.to then
    target = resolve(list, args.to, me)
  else
    fail("give to=AGENT or reply_to=MESSAGE")
  end

  local messages = load()
  if me == THE_USER and previous then check_latest(messages, previous.thread, previous.id) end
  local turn, used = 1, {}
  for _, m in ipairs(messages) do
    used[m.id] = true
    if previous and m.thread == previous.thread then
      -- The user steps in, so the agents may carry on.
      turn = (m.from == USER or m.to == USER) and 1 or turn + 1
      if me == THE_USER and m.to == USER then m.read = true end
    end
  end
  if turn > MAX_TURNS and target ~= THE_USER then
    fail("this conversation has reached " .. MAX_TURNS .. " messages. Stop and tell the user where it stands.")
  end
  local id
  repeat id = ("%06x"):format(math.random(0, 0xffffff)) until not used[id]
  messages[#messages + 1] = {
    id = id, thread = previous and previous.thread or id, turn = turn, text = text, sent = os.time(),
    from = me.block_id, from_name = name(me), from_agent = brief(me),
    to = target.block_id, to_agent = brief(target),
  }
  save(messages)

  if target == THE_USER then
    notify(me.app .. " asks you (" .. me.session .. ")", text)
    return { id = id, to = USER, status = "in the user's inbox" }
  end
  local result, why = deliver(target)
  if result ~= "delivered" then watch(target) end
  return {
    id = id, to = describe(target),
    status = result == "delivered" and "delivered"
      or result == "failed" and "saved, and will be tried again: " .. why
      or "saved. It will be delivered when they are idle; they are " .. target.state .. " now",
  }
end

rex.action{
  name = "agents_send", title = "Agents: Send Message", category = "Agents",
  description = "Send a message from this pane's agent to another agent or to the user, or answer one with reply_to.",
  args = { to = "string?", reply_to = "string?", text = "string" },
  run = function(ctx, args)
    local list = agents()
    local me = by_block(list, ctx.block_id)
    if me == nil then fail("run this from a pane with a coding agent in it") end
    local sent = post(list, me, args)
    sent.next = "Any answer arrives as a new prompt. Carry on or end your turn; don't wait or poll."
    return sent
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

rex.action{
  name = "agents_user_send", title = "Agents: Send as the User", category = "Agents",
  description = "Used by the Agents and Inbox panes.",
  args = { to = "string?", reply_to = "string?", text = "string" },
  run = function(ctx, args)
    from_user(ctx)
    return post(agents(), THE_USER, args)
  end,
}

rex.action{
  name = "agents_user_done", title = "Agents: Mark Conversation Done", category = "Agents",
  description = "Used by the Inbox pane: stop showing a conversation as waiting for the user.",
  args = { thread = "string", expected = "string" },
  run = function(ctx, args)
    from_user(ctx)
    local messages = load()
    check_latest(messages, args.thread, args.expected)
    for _, m in ipairs(messages) do
      if m.thread == args.thread and m.to == USER then m.read = true end
    end
    save(messages)
  end,
}

rex.action{
  name = "agents_user_go", title = "Agents: Go to Agent", category = "Agents",
  description = "Used by the Agents and Inbox panes: show an agent's pane in the app being used.",
  args = { block_id = "string" },
  run = function(ctx, args)
    local pane = from_user(ctx)
    local a = by_block(agents(), args.block_id)
    if a == nil then fail("that agent has gone") end
    local _, err = rex.session.focus_block{ session_id = a.session_id, block_id = a.block_id }
    if err ~= nil then fail(err) end
    if a.session_id == ctx.session_id then return end
    if pane.owner == nil then fail("no app is using this pane") end
    _, err = rex.call("client.perform", {
      client_id = pane.owner, action = "session.select", args = { session_id = a.session_id },
    })
    if err ~= nil then fail(err) end
  end,
}

-- Shows the session's pane of this kind, or makes one: a split on a computer,
-- a tab on a phone.
local function open_pane(ctx, flavor)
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
  if phone or ctx.block_id == nil then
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

rex.plugin{ name = PLUGIN, module = "agents_blocks" }

rex.action{
  name = "agents_inbox", title = "Agents: Read Messages", category = "Agents",
  description = "Return the messages waiting for this pane's agent and mark them read.",
  run = function(ctx)
    local out = {}
    for i, m in ipairs(take(ctx.block_id)) do out[i] = render(m) end
    return #out > 0 and table.concat(out, "\n\n") or "No messages"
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
