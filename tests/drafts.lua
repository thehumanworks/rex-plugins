-- Synthetic Rex inputs with the production model, draft store, key and touch
-- handlers, and renderer. No terminal, agent, user state or disk access.
package.path = "lib/?.lua;" .. package.path
local classes, actions, agents, messages = {}, {}, {}, {}
local snapshot = { visible = true, machines = { { agents = agents, messages = messages } } }
local offline, fail_send
local snapshots, saves = 0, {}
local function field(o)
  function o:insert(s) self.text = self.text .. s end
  function o:key(ev) if #ev.key == 1 then self:insert(ev.key) end end
  return o
end
rex = {
  tui = { style = function(o) return o end, field = field },
  text = {
    width = function(s) return #s end,
    truncate = function(s, n) return s:sub(1, n) end,
    wrap = function(s, n)
      local lines = {}
      for i = 1, #s, n do lines[#lines + 1] = s:sub(i, i + n - 1) end
      return lines
    end,
  },
  json = { encode = function(t) return t end },
  time = { monotonic = function() return 100 end },
  on = function() end,
  invoke = function(name, args)
    if name == "agents_snapshot" then
      snapshots = snapshots + 1
      if offline then return nil, "client action request: block_id requires session_id" end
      return snapshot
    end
    assert(name == "agents_user")
    local p = args.payload
    if fail_send and args.op == "send" then return nil, "Not saved" end
    if args.op == "spawn_choices" then
      return { models = { { id = p.app .. "-big" }, { id = p.app .. "-small" } }, efforts = { "low", "high" } }
    elseif args.op == "spawn_default" then
      saves[#saves + 1] = p
      return { ok = true, setup = { app = p.app, agents = {} } }
    end
    actions[#actions + 1] = args
    if args.op == "spawn" then
      if p.cwd == "/missing" then return nil, "there is no folder /missing" end
      return { app = p.app, channel = p.channel, worktree_warning = p.text == "dirty" and "Uncommitted changes aren't in it." or nil }
    end
    if args.op == "archive" then
      local chosen = {}
      for _, t in ipairs(p.threads) do chosen[t.thread] = true end
      for _, m in ipairs(snapshot.machines[1].messages) do
        if chosen[m.thread] then m.archived = not p.restore or nil end
      end
      return { count = #p.threads }
    end
    local thread
    for _, m in ipairs(messages) do
      if m.id == (p.reply_to or p.expected) then thread = m.thread end
    end
    for _, m in ipairs(messages) do
      if m.thread == thread then m.read = true end
    end
    return { status = "delivered" }
  end,
  block_type = function(o)
    classes[o.name:match("%w+$")], o.on = o, {}
    return o
  end,
}
dofile("lib/agents_blocks.lua")

local function frame(width, height, out)
  assert(width > 0 and height > 0)
  local f = { width = width, height = height }
  function f:fill() end
  function f:print(_, _, _, text) out.text = out.text .. text .. "\n" end
  function f:print_right(_, _, text) out.text = out.text .. text .. "\n" end
  function f:row() return frame(width, 1, out) end
  function f:cut_left(n) return frame(n, height, out), frame(width - n, height, out) end
  function f:cut_top(n) return frame(width, n, out), frame(width, height - n, out) end
  function f:field(o) out.draft = o.text end
  return f
end

local function instance(mode, width, height)
  local out = {}
  local o = setmetatable({ cache = {}, state = {} }, { __index = classes[mode] })
  function o:every(_, callback) self.tick = callback end
  function o:set_title(title) self.title = title end
  function o:render()
    out.draft, out.text = "", ""
    self:draw(frame(width, height or 20, out))
    self.text = out.text
    return out.draft
  end
  function o:click(x, y) self.on.mouse(self, { kind = "press", button = "left", x = x, y = y }); return self:render() end
  function o:press(k) self:key{ key = k }; return self:render() end
  function o:paste(text) self.on.paste(self, { text = text }); return self:render() end
  function o:wheel(dy) self.on.mouse(self, { kind = "wheel", dy = dy, x = 1 }); return self:render() end
  -- In the dashboard, a button on the side in use.
  function o:tap2(action)
    local place = self.cache.places[self.state.side]
    for _, h in ipairs(self.cache.panels[place.side].cache.hits) do
      if h.name == action then return self:click(place.x + h.x, place.y + h.y) end
    end
    error("Missing button " .. action)
  end
  function o:tap(action, nth)
    nth = nth or 1
    for _, h in ipairs(self.cache.hits) do
      if h.name == action then
        nth = nth - 1
        if nth == 0 then
          self.on.mouse(self, { kind = "press", button = "left", x = h.x, y = h.y })
          return self:render()
        end
      end
    end
    error("Missing button " .. action)
  end
  o:create()
  o:render()
  return o
end

for _, id in ipairs{ "A", "B" } do
  agents[#agents + 1] = { block_id = id, id = id, app = "codex", session = "project", state = "idle" }
end
local list = instance("list", 110)
assert(list:paste("for A") == "for A")
assert(list:wheel(1) == "")
list:press("enter")
assert(#actions == 1 and actions[1].op == "go" and actions[1].payload.block_id == "B")
assert(list:press("up") == "for A")
fail_send = true
assert(list:press("enter") == "for A")
fail_send = false
assert(list:press("enter") == "")
assert(actions[2].payload.to == "A" and actions[2].payload.text == "for A")

local function ask(from, thread, text)
  local m = { id = "q" .. (#messages + 1), thread = thread, from = from, to = "user", text = text, sent = #messages + 1 }
  messages[#messages + 1] = m
  return m
end
local b = ask("B", "b", "Ship beta?")
local a = ask("A", "a", "Ship stable?")
local inbox = instance("inbox", 40)
inbox:tap("pick")
assert(inbox:paste("for stable") == "for stable")
inbox:tap("back")
inbox:wheel(1)
assert(inbox:press("enter") == "")
inbox:press("enter")
assert(#actions == 2)
assert(inbox:tap("skip") == "for stable")
list:tick()
assert(list:render() == "for stable")
assert(list:press("down") == "")
assert(list:press("up") == "for stable")

-- New explicit request in the same thread. Sending or dismissing the old
-- question must never acknowledge the replacement.
local newer = ask("A", "a", "Publish now?")
inbox:tick()
assert(inbox:press("enter") == "for stable" and #actions == 2)
inbox:press("ctrl+d")
assert(not newer.read and not a.read and #actions == 2)
inbox:tap("clear")
inbox:paste("Hold")
inbox:tap("send")
assert(actions[3].payload.reply_to == newer.id and actions[3].payload.text == "Hold")
assert(inbox.cache.current.thread == b.thread and inbox.state.open)
inbox:tap("done")
assert(actions[4].payload.expected == b.id)

-- A narrow screen scrolls back from the end of a thread. Enter on a
-- selected agent with no draft jumps to that agent, as on a wide screen.
local long = ask("B", "long", ("old text "):rep(180))
local narrow = instance("inbox", 40)
narrow:press("enter")
narrow:press("up")
assert(narrow.cache.scroll == 1)
narrow:wheel(1)
assert(narrow.cache.scroll == 0)
narrow:press("pageup")
assert(narrow.cache.scroll == 8)
narrow:press("pagedown")
assert(narrow.cache.scroll == 0)
local phone = instance("list", 40)
phone:press("enter")
assert(actions[5].op == "go" and actions[5].payload.block_id == "B")
phone:press("right")
assert(phone.state.open)
phone:press("left")
assert(not phone.state.open)
phone:tap("filter")
phone:paste("old text")
phone:tap("pick")
assert(phone.state.open and not phone.cache.finding)
phone:tap("back")
assert(not phone.state.open and phone.cache.search.text == "old text")
phone:press("esc")
assert(phone.cache.search.text == "")

-- A second thread can take over the agent's preview, never its draft.
local pinned = instance("list", 110)
pinned:paste("answer to long")
local other = ask("B", "new", "Something else?")
pinned:tick()
assert(pinned:render() == "answer to long")
pinned:press("enter")
assert(actions[6].payload.reply_to == long.id and not other.read)

-- A process exits while typing and the next row has its own unsent draft.
local changing = instance("list", 110)
changing:paste("only for B")
changing:press("down")
changing:paste("only for A")
local previous = table.remove(agents, 1)
changing:tick()
changing:tick()
changing:press("enter")
assert(#actions == 6)
table.insert(agents, 1, previous)
changing:tick()
assert(changing:render() == "only for A")
local direct = ask("A", "from-a", "A new question")
changing:tick()
assert(changing:render() == "only for A")
changing:press("enter")
assert(actions[7].payload.to == "A" and not direct.read)

-- A remote process with the same IDs uses its own draft. Read-only
-- snapshots must not accept invisible text that could be sent later.
local remote = { host = "other", agents = agents, messages = messages, readonly = true }
snapshot.machines[2] = remote
local cross = instance("list", 110)
cross:press("ctrl+f")
cross:paste("other")
cross:press("enter")
assert(cross.cache.current.machine == remote)
cross:paste("invisible")
cross:press("enter")
assert(#actions == 7)
remote.readonly = false
cross:tick()
assert(cross:render() == "")
cross:paste("remote")
cross:press("enter")
assert(actions[8].host == "other" and actions[8].payload.text == "remote")
snapshot.machines[2] = nil

-- Touch controls must be armed, show the entire prompt, and disarm if
-- that prompt changes even when the process and block are unchanged.
snapshot.machines[1] = { agents = { agents[1] }, messages = {} }
local agent = agents[1]
agent.state = "blocked"
agent.choice = { block_id = "A", pid = 123, text = ("full command "):rep(120),
  count = 2, request = "first" }
local chooser = instance("inbox", 40)
chooser:tap("pick")
chooser:tap("choose")
chooser:press("1")
assert(not chooser.cache.read_all and #actions == 8)
for _ = 1, 5 do
  if chooser.cache.read_all then break end
  chooser:tap("scroll")
end
assert(chooser.cache.read_all)
agent.choice = { block_id = "A", pid = 123, text = "different command",
  count = 2, request = "second" }
chooser:tick()
assert(not chooser.cache.armed and #actions == 8)
chooser:render()
chooser:tap("choose")
chooser:tap("number", 2)
assert(actions[9].op == "choose" and actions[9].payload.n == 2)

-- Opening the selected result explicitly clears its unseen marker.
agent.state, agent.choice = "done", nil
local seen = instance("list", 40)
assert(seen.cache.current.unseen)
seen:press("right")
seen:tick()
assert(not seen.cache.current.unseen)

-- The user can post to a channel from the Inbox, before any agent has.
agent.channels = { "refunds" }
local channel = instance("inbox", 40)
channel:tap("pick")
assert(channel:paste("Start with the API") == "Start with the API")
channel:press("enter")
assert(actions[10].op == "send" and actions[10].payload.channel == "refunds")
assert(actions[10].payload.text == "Start with the API" and not actions[10].payload.to and not actions[10].payload.reply_to)
assert(channel:render() == "")
agent.channels = nil

-- Clear archives what is listed, except requests and unsent drafts. The same
-- key marks a question done, then archives it, and restores it later.
local function note(thread, to, read)
  return { id = thread .. "1", thread = thread, from = "A", to = to, text = thread, sent = 1, read = read }
end
local open = note("open", "user", false)
snapshot.machines[1].messages = { note("answered", "user", true), note("between", "B"), note("drafted", "user", true), open }
local tidy = instance("inbox", 40)
local function titles(view)
  while tidy.state.view ~= view do tidy:press("tab") end
  local out = {}
  for i, r in ipairs(tidy.cache.rows) do out[i] = r.thread end
  table.sort(out)
  return table.concat(out, " ")
end
tidy:press("ctrl+f")
tidy:paste("drafted")
tidy:tap("pick")
tidy:paste("not sent")
tidy:press("ctrl+d")
assert(#actions == 10, "archived a conversation with an unsent draft")
tidy:press("esc")
tidy:press("esc")
assert(titles(1) == "answered between drafted open", titles(1))
tidy:tap("archive")
assert(actions[11].op == "archive" and #actions[11].payload.threads == 2)
assert(titles(1) == "drafted open" and titles(5) == "answered between")
tidy:press("ctrl+l")
assert(#actions == 11)
tidy:press("ctrl+d")
assert(actions[12].payload.restore and #titles(5) < #"answered between")
titles(2)
tidy:press("ctrl+d")
assert(actions[13].op == "done")
snapshot.machines[1].messages = {}

-- The dashboard is an inbox and an agent list. Keys go to one side at a time,
-- and a click uses the side it lands on.
agent.state = "idle"
snapshot.machines[1] = { agents = { agent, { block_id = "Z", id = "Z", app = "pi", state = "idle" } },
  messages = { note("ship", "user", false), note("docs", "user", false) } }
local before = snapshots
local both = instance("dashboard", 130, 30)
assert(snapshots == before + 1, "the sides must share one snapshot")
both:tick()
assert(snapshots == before + 2 and both.title == "Agent Dashboard (2)", both.title)
local inbox_side, list_side = both.cache.panels[1], both.cache.panels[2]
assert(#inbox_side.cache.rows == 2 and #list_side.cache.rows == 2)
both:press("enter")
assert(inbox_side.state.open and not list_side.state.open)
assert(both:paste("Yes") == "Yes")
assert(both:press("tab") == "" and both.state.side == 2)
assert(both.text:find("Yes", 1, true), "the other side's draft is still shown")
both:press("down")
assert(both:paste("for Z") == "for Z")
local sent = #actions
both:press("enter")
assert(#actions == sent + 1 and actions[#actions].payload.to == "Z" and actions[#actions].payload.text == "for Z")
both:press("shift+tab")
assert(inbox_side.state.view == 2 and both.state.side == 2)
both:click(3, 1)
assert(both.state.side == 1 and both:press("enter") == "Yes")
both:press("enter")
assert(actions[#actions].payload.reply_to and actions[#actions].payload.text == "Yes")
-- Hits are relative to a side. The right one starts after the divider.
for _, hit in ipairs(list_side.cache.hits) do
  if hit.name == "back" then both:click(65 + hit.x, hit.y) end
end
assert(both.state.side == 2 and not list_side.state.open)
for _, size in ipairs{ { 60, 40 }, { 40, 24 }, { 24, 12 }, { 5, 3 }, { 81, 5 }, { 200, 50 } } do
  local sized = instance("dashboard", size[1], size[2])
  sized:press("tab")
  sized:press("down")
  assert(sized.state.side == 2)
end
local small = instance("dashboard", 40, 24)
assert(#small.cache.places == 1 and small.text:find("Inbox (", 1, true))
small:click(small.cache.tabs[2].x + 1, 1)
assert(small.state.side == 2 and small.cache.places[1].side == 2)

-- The form starts an agent in the selected channel. A mistake or closing the
-- form keeps the task.
agent.channels, agent.cwd = { "refunds" }, "/work"
snapshot.machines[1] = { agents = { agent }, messages = {}, apps = { "claude", "codex", "pi" } }
local form = instance("dashboard", 130, 30)
form:press("ctrl+t")
assert(form.text:find("Start an agent in a channel", 1, true) and form.text:find("/work", 1, true))
form:paste("Review the API")
form:press("esc")
assert(not form.text:find("Start an agent", 1, true))
assert(form:press("ctrl+t") == "Review the API")
form:press("up")
form:press("up")
assert(form:press("ctrl+u") == "" and form:paste("/missing") == "/missing")
for _ = 1, 3 do form:press("up") end
form:press("right")
for _ = 1, 5 do form:press("tab") end
assert(form.state.side == 1, "Tab stays in the form")
local starts = #actions
form:press("enter")
assert(#actions == starts + 1 and form.text:find("there is no folder /missing", 1, true))
form:press("up")
form:press("up")
form:press("ctrl+u")
form:paste("/work")
form:tap2("start")
local request = actions[#actions]
assert(request.op == "spawn" and request.payload.app == "codex" and request.payload.channel == "refunds")
assert(request.payload.cwd == "/work" and request.payload.text == "Review the API")
assert(request.payload.model == "default" and request.payload.worktree == false and not request.payload.worktree_name)
assert(form.text:find("Started codex in #refunds", 1, true))
assert(form:press("ctrl+t") == "", "the next task starts empty")
form:press("enter")
assert(#actions == starts + 2, "started an agent with no task")
-- A worktree warning stays until it is read, and the default is saved.
form:paste("dirty")
form:tap2("save")
assert(saves[#saves].app == "claude" and saves[#saves].worktree == false)
form:press("enter")
assert(form.text:find("Uncommitted changes", 1, true) and form.text:find("OK", 1, true))
form:tick()
form:press("x")
assert(form.text:find("Uncommitted changes", 1, true) and #actions == starts + 3)
form:press("enter")
assert(not form.text:find("Uncommitted changes", 1, true) and #actions == starts + 3)
-- With nothing selected, start with the channel's name.
snapshot.machines[1] = { agents = {}, messages = {}, apps = { "codex" } }
local first = instance("list", 40)
first:tap("spawn")
assert(first:paste("new-channel") == "new-channel")
first:tap("back")
snapshot.machines[1].apps = nil
first = instance("list", 40)
first:tap("spawn")
assert(not first.cache.form and first.text:find("Update the agents plugin", 1, true))
agent.channels, agent.cwd = nil, nil
snapshot.machines[1] = { agents = { agent }, messages = {} }

-- First Rex invocation can precede the session attaching to the block.
offline = true
local connecting = instance("list", 40)
assert(not connecting.cache.notice)
connecting:press("tab")
offline = false
connecting:tick()
assert(connecting.cache.current)
print("Drafts and navigation passed")
