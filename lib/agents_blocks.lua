-- rex-plugins: agents
-- The Agents and Inbox panes. agents.lua declares this file with rex.plugin,
-- keeps the messages and does everything that changes something.

local st = rex.tui.style
local S = {
  plain = st{}, bold = st{ bold = true }, dim = st{ dim = true },
  you = st{ fg = "#d08a2e", bold = true }, agent = st{ fg = "#4a86e8", bold = true },
  bad = st{ fg = "#e0566f" }, good = st{ fg = "#4f9d57" },
  picked = st{ reverse = true }, button = st{ reverse = true, bold = true },
}
local STATE = {
  working = { "●", S.agent }, blocked = { "◆", S.you }, idle = { "○", S.dim },
  done = { "✓", S.good }, failed = { "✗", S.bad }, error = { "✗", S.bad },
}
local STATE_TEXT = { blocked = "needs you", idle = "ready", done = "ready" }
local USER = "user"

local file = (os.getenv("XDG_STATE_HOME") or rex.fs.home_dir() .. "/.local/state") .. "/rex-agents/messages.json"

-- Goes up when an agent starts, stops or changes state.
local changes = 0
for _, event in ipairs{ "terminal.program_status_changed", "terminal.program_status_removed", "block_closed", "session_destroyed" } do
  rex.on(event, function() changes = changes + 1 end)
end

local function flat(s) return (tostring(s or ""):gsub("%s+", " ")) end

local function cut(s, width) return rex.text.truncate(s, math.max(0, width)) end

local function ago(t)
  local s = math.max(0, os.time() - t)
  if s < 60 then return "now" end
  if s < 3600 then return math.floor(s / 60) .. "m" end
  if s < 86400 then return math.floor(s / 3600) .. "h" end
  return math.floor(s / 86400) .. "d"
end

local function who(m, side)
  if m[side] == USER then return "You" end
  local a = m[side .. "_agent"]
  if a then return a.app .. " · " .. a.session end
  -- Messages from before the panes existed.
  return side == "from" and (m.from_name or ""):match("%((%w+)") or "agent"
end

-- Drawing ---------------------------------------------------------------

-- A button at the bottom of the pane. Tapping it calls `run`.
local function button(self, f, x, y, top, label, run)
  local text = " " .. label .. " "
  local w = rex.text.width(text)
  if x + w - 1 > f.width then return x end
  f:print(x, y, S.button, text)
  self.cache.hits[#self.cache.hits + 1] = { x = x, w = w, y = top + y, run = run }
  return x + w + 1
end

-- Two lines for each item, scrolled so that the selected one shows.
local function rows(self, f, top, items, selected, draw, pick)
  local fit = math.max(1, math.floor(f.height / 2))
  local at = 1
  for i, item in ipairs(items) do if item.key == selected then at = i end end
  local first = math.min(self.cache.first or 1, math.max(1, #items - fit + 1))
  if at < first then first = at elseif at >= first + fit then first = at - fit + 1 end
  self.cache.first = first
  for i = first, math.min(#items, first + fit - 1) do
    local item, y = items[i], (i - first) * 2 + 1
    local mark = item.key == selected
    local left, right, below = draw(item)
    right = " " .. right .. " "
    local room = f.width - 3 - rex.text.width(right)
    f:print(1, y, mark and S.bold or S.plain, mark and "▌" or " ")
    f:print(2, y, left.style, left.mark .. " ")
    f:print(4, y, mark and S.bold or S.plain, cut(left.text, room))
    f:print_right(y, left.right_style or S.dim, right)
    if y < f.height then
      f:print(1, y + 1, S.bold, mark and "▌" or " ")
      f:print(4, y + 1, S.dim, cut(flat(below), f.width - 4))
    end
    self.cache.hits[#self.cache.hits + 1] = { x = 1, w = f.width, y = top + y, h = 2, run = function() pick(item) end }
  end
end

-- The line to type on. Typing always goes here, so letters aren't shortcuts.
local function compose(self, f, hint)
  f:print(1, 1, S.dim, ("─"):rep(f.width))
  f:print(1, 2, S.agent, "› ")
  local _, line = f:row(2):cut_left(2)
  if self.cache.field.text == "" then line:print(1, 1, S.dim, cut(hint, line.width)) end
  if self.cache.field.text ~= "" then line:field(self.cache.field) end
end

local function header(self, f, title, note)
  f:print(2, 1, S.bold, title)
  f:print_right(1, S.dim, note .. " ")
end

-- Shows how the last thing went, for a few seconds.
local function say(self, text, bad)
  self.cache.said = { text = flat(text), bad = bad, at = rex.time.monotonic() }
end

local function said(self, f, y)
  local s = self.cache.said
  if s and rex.time.monotonic() - s.at < 6 then
    f:print(1, y, s.bad and S.bad or S.good, cut(" " .. s.text, f.width))
    return true
  end
end

local function invoke(self, name, args)
  local result, err = rex.invoke(name, args)
  if err ~= nil then
    err = tostring(err):gsub('^stream response "[^"]*" failed: ', ""):gsub(" %(status=%d+ code=[%w_]+%)$", "")
    say(self, err, true)
    return nil, err
  end
  return result or true
end

local function send(self, args)
  args.text = self.cache.field.text
  if not args.text:find("%S") then return end
  local r = invoke(self, "agents_user_send", args)
  if r then
    self.cache.field = rex.tui.field{ text = "" }
    say(self, r.status == "delivered" and "Sent" or "Saved. " .. r.status:gsub("^saved%. ", ""))
    self.cache.seen = nil
  end
end

local function step(items, selected, by)
  for i, item in ipairs(items) do
    if item.key == selected then return items[math.max(1, math.min(#items, i + by))].key end
  end
  return items[1] and items[1].key
end

local function tap(self, ev)
  if ev.kind ~= "press" or ev.button ~= "left" then return end
  for _, h in ipairs(self.cache.hits or {}) do
    if ev.x >= h.x and ev.x < h.x + h.w and ev.y >= h.y and ev.y < h.y + (h.h or 1) then return h.run() end
  end
end

local function paste(self, ev) self.cache.field:insert(flat(ev.text)) end

-- Inbox -------------------------------------------------------------------

local Inbox = rex.block_type{
  name = "thehumanworks.agents.inbox", title = "Agent Inbox",
  description = "What agents ask you and each other.",
}

-- Conversations, the ones waiting for you first, then the newest.
local function threads(messages, mine)
  local by, out = {}, {}
  for _, m in ipairs(messages) do
    local t = by[m.thread]
    if t == nil then
      t = { key = m.thread, messages = {} }
      by[m.thread], out[#out + 1] = t, t
    end
    t.messages[#t.messages + 1] = m
    t.last = m
    if m.to == USER then
      t.user, t.answer = true, m
      if not m.read then t.waiting = true end
    elseif m.from == USER then
      t.user = true
    end
  end
  if mine then
    local only = {}
    for _, t in ipairs(out) do if t.user then only[#only + 1] = t end end
    out = only
  end
  for i, t in ipairs(out) do t.order = i end
  table.sort(out, function(a, b)
    if a.waiting ~= b.waiting then return a.waiting == true end
    if a.last.sent ~= b.last.sent then return a.last.sent > b.last.sent end
    return a.order > b.order
  end)
  return out
end

local function refresh_inbox(self)
  local stat = rex.fs.stat(file)
  local seen = stat and (tostring(stat.mtime) .. "/" .. tostring(stat.size)) or "none"
  if seen ~= self.cache.seen then
    local data = stat and rex.json.decode(rex.fs.read(file) or "") or nil
    if stat == nil or data ~= nil then
      self.cache.messages, self.cache.seen = data and data.messages or {}, seen
    end
  end
  local all = threads(self.cache.messages or {}, false)
  local waiting = 0
  for _, t in ipairs(all) do if t.waiting then waiting = waiting + 1 end end
  self.cache.waiting = waiting
  self.cache.threads = self.state.mine and threads(self.cache.messages or {}, true) or all
  -- Something is always chosen. What was typed for another conversation goes.
  local found = false
  for _, t in ipairs(self.cache.threads) do found = found or t.key == self.state.thread end
  if not found then
    self.state.thread, self.state.open = self.cache.threads[1] and self.cache.threads[1].key, false
    self.cache.field = rex.tui.field{ text = "" }
  end
  local title = waiting > 0 and "Inbox (" .. waiting .. ")" or "Inbox"
  if title ~= self.cache.title then self.cache.title = title; self:set_title(title) end
end

local function current(self)
  for _, t in ipairs(self.cache.threads) do if t.key == self.state.thread then return t end end
end

function Inbox:create()
  self.cache.field = rex.tui.field{ text = "" }
  refresh_inbox(self)
  self:every(1, refresh_inbox)
end

local reply, done

local function open_thread(self, t)
  if t.key ~= self.state.thread then self.cache.field = rex.tui.field{ text = "" } end
  self.state.thread, self.state.open, self.cache.up = t.key, true, 0
end

local function draw_thread(self, f, top, t)
  local body, foot = f:cut_bottom(t.user and 3 or 1)
  local lines = {}
  for _, m in ipairs(t.messages) do
    lines[#lines + 1] = { m.from == USER and S.you or S.agent, who(m, "from"), S.dim, " → " .. who(m, "to") .. "  " .. os.date("%H:%M", m.sent) }
    for _, l in ipairs(rex.text.wrap(m.text, math.max(10, body.width - 2))) do lines[#lines + 1] = { S.plain, l } end
    lines[#lines + 1] = {}
  end
  -- Counted up from the newest line.
  self.cache.up = math.max(0, math.min(self.cache.up or 0, #lines - body.height))
  local first = math.max(0, #lines - body.height - self.cache.up)
  for y = 1, math.min(body.height, #lines) do
    local l = lines[first + y]
    if l and l[1] then body:print(2, y, unpack(l)) end
  end
  if t.user then compose(self, foot, t.answer and "Type your answer to " .. who(t.answer, "from") or "No answer yet") end
  local y = foot.height
  if said(self, foot, y) then return end
  local x = 1
  local ftop = top + body.height
  if not self.cache.wide then x = button(self, foot, x, y, ftop, "‹ Back", function() self.state.open = false end) end
  if t.answer then x = button(self, foot, x, y, ftop, "Send", function() reply(self) end) end
  if t.waiting then x = button(self, foot, x, y, ftop, "Mark done", function() done(self) end) end
  if t.last.from ~= USER then
    x = button(self, foot, x, y, ftop, "Go to pane", function() invoke(self, "agents_user_go", { block_id = t.last.from }) end)
  end
end

local function draw_threads(self, f, top)
  local list, foot = f:cut_bottom(1)
  if #self.cache.threads == 0 then
    list:print(2, 2, S.dim, self.state.mine and "Nothing addressed to you." or "No messages yet.")
  end
  rows(self, list, top, self.cache.threads, self.state.thread, function(t)
    local m = t.last
    return {
      mark = t.waiting and "◆" or " ", style = S.you, text = who(m, "from") .. " → " .. who(m, "to"),
      right_style = t.waiting and S.you or S.dim,
    }, (t.waiting and "answer · " or "") .. ago(m.sent), m.text
  end, function(t) open_thread(self, t) end)
  if self.cache.wide or not said(self, foot, 1) then
    button(self, foot, 1, 1, top + list.height, self.state.mine and "Show all" or "Only mine",
      function() self.state.mine = not self.state.mine; refresh_inbox(self) end)
    foot:print_right(1, S.dim, "tab ")
  end
end

function Inbox:draw(f)
  self.cache.hits = {}
  self.cache.wide = f.width >= 90
  f:fill(S.plain)
  local head, body = f:cut_top(2)
  local n = self.cache.waiting
  header(self, head, "Agent Inbox", n == 0 and "nothing waiting for you" or n .. " waiting for you")
  local t = current(self)
  if self.cache.wide then
    local left, right = body:cut_left(math.floor(body.width * .38))
    draw_threads(self, left, 2)
    local bar, rest = right:cut_left(2)
    for y = 1, bar.height do bar:print(1, y, S.dim, "│") end
    self.cache.shift = left.width + 2
    local from = #self.cache.hits + 1
    if t then draw_thread(self, rest, 2, t) else rest:print(2, 2, S.dim, "Choose a conversation.") end
    for i = from, #self.cache.hits do self.cache.hits[i].x = self.cache.hits[i].x + self.cache.shift end
  elseif self.state.open and t then
    draw_thread(self, body, 2, t)
  else
    draw_threads(self, body, 2)
  end
end

function reply(self)
  local t = current(self)
  if t and t.answer then
    send(self, { reply_to = t.answer.id })
    self.cache.up = 0
    refresh_inbox(self)
  end
end

function done(self)
  local t = current(self)
  if t and t.waiting and invoke(self, "agents_user_done", { thread = t.key }) then
    say(self, "Marked done")
    self.cache.seen = nil
    refresh_inbox(self)
  end
end

function Inbox:key(ev)
  local t = current(self)
  local reading = t and (self.state.open or self.cache.wide)
  if ev.key == "tab" then
    self.state.mine = not self.state.mine
    refresh_inbox(self)
  elseif ev.key == "esc" then
    self.state.open = false
  elseif ev.key == "pgup" or ev.key == "pageup" or ev.key == "page_up" then
    self.cache.up = (self.cache.up or 0) + 8
  elseif ev.key == "pgdown" or ev.key == "pagedown" or ev.key == "page_down" then
    self.cache.up = (self.cache.up or 0) - 8
  elseif ev.key == "up" or ev.key == "down" then
    local by = ev.key == "up" and -1 or 1
    if reading and not self.cache.wide then
      self.cache.up = (self.cache.up or 0) - by
    else
      local key = step(self.cache.threads, self.state.thread, by)
      if key ~= self.state.thread then
        self.cache.field, self.cache.up = rex.tui.field{ text = "" }, 0
        self.state.thread = key
      end
    end
  elseif ev.key == "enter" then
    if reading then reply(self) elseif t then open_thread(self, t) end
  elseif ev.key == "ctrl+d" then
    done(self)
  elseif reading and t.answer then
    self.cache.field:key(ev)
  end
end

function Inbox.on.mouse(self, ev)
  if ev.kind == "wheel" then
    if self.state.open or self.cache.wide then
      self.cache.up = (self.cache.up or 0) - ev.dy
    else
      self.state.thread = step(self.cache.threads, self.state.thread, ev.dy > 0 and 1 or -1)
    end
    return
  end
  tap(self, ev)
end

function Inbox.on.paste(self, ev)
  local t = current(self)
  if t and t.answer and (self.state.open or self.cache.wide) then paste(self, ev) end
end

-- Agents ------------------------------------------------------------------

local List = rex.block_type{
  name = "thehumanworks.agents.list", title = "Agents",
  description = "Every agent in this Rex server and what it is doing.",
}

local ORDER = { blocked = 1, working = 2 }

local function refresh_list(self)
  self.cache.changes, self.cache.at = changes, rex.time.monotonic()
  local list, err = rex.invoke("agents_list", { full = true })
  if err ~= nil then
    -- The first call can come before the pane is in a session, so try again.
    self.cache.changes, self.cache.failed = nil, (self.cache.failed or 0) + 1
    if self.cache.failed > 3 then self.cache.err = tostring(err) end
    return
  end
  self.cache.err, self.cache.failed = nil, 0
  local need = 0
  for i, a in ipairs(list or {}) do
    a.key, a.order = a.block_id, i
    if a.state == "blocked" then need = need + 1 end
  end
  table.sort(list, function(a, b)
    local x, y = ORDER[a.state] or 3, ORDER[b.state] or 3
    if x ~= y then return x < y end
    return a.order < b.order
  end)
  self.cache.agents = list
  local found = false
  for _, a in ipairs(list) do found = found or a.key == self.state.agent end
  if not found then
    self.state.agent = list[1] and list[1].key
    self.cache.field = rex.tui.field{ text = "" }
  end
  local title = need > 0 and "Agents (" .. need .. ")" or "Agents"
  if title ~= self.cache.title then self.cache.title = title; self:set_title(title) end
end

function List:create()
  self.cache.field, self.cache.agents = rex.tui.field{ text = "" }, {}
  self:every(1, function(b)
    if b.cache.changes ~= changes or rex.time.monotonic() - (b.cache.at or 0) > 30 then refresh_list(b) end
  end)
end

local function chosen(self)
  for _, a in ipairs(self.cache.agents) do if a.key == self.state.agent then return a end end
end

local function go(self)
  local a = chosen(self)
  if a then invoke(self, "agents_user_go", { block_id = a.block_id }) end
end

local function message(self)
  local a = chosen(self)
  if a then send(self, { to = a.block_id }) end
end

function List:draw(f)
  self.cache.hits = {}
  f:fill(S.plain)
  local head, rest = f:cut_top(2)
  local list, foot = rest:cut_bottom(3)
  header(self, head, "Agents", self.cache.failed == 0 and #self.cache.agents .. " running" or "")
  if self.cache.err then
    list:print(2, 2, S.bad, cut(self.cache.err, list.width - 2))
  elseif #self.cache.agents == 0 then
    list:print(2, 2, S.dim, self.cache.failed ~= 0 and "Looking for agents…" or "No agents are running in Rex.")
  end
  rows(self, list, 2, self.cache.agents, self.state.agent, function(a)
    local s = STATE[a.state] or STATE.idle
    local wait = a.waiting > 0 and a.waiting .. (a.waiting == 1 and " message waiting. " or " messages waiting. ") or ""
    local below = wait .. (a.doing or "")
    return { mark = s[1], style = s[2], text = a.app .. " · " .. a.session, right_style = s[2] },
      STATE_TEXT[a.state] or a.state, below ~= "" and below or "pane " .. a.id
  end, function(a)
    if a.key ~= self.state.agent then self.cache.field = rex.tui.field{ text = "" } end
    self.state.agent = a.key
  end)
  local a = chosen(self)
  compose(self, foot, a and "Message " .. a.app .. " · " .. a.session or "Choose an agent to message it")
  if said(self, foot, 3) or not a then return end
  local x = button(self, foot, 1, 3, 2 + list.height, "Go to pane", function() go(self) end)
  button(self, foot, x, 3, 2 + list.height, "Send", function() message(self) end)
end

function List:key(ev)
  if ev.key == "up" or ev.key == "down" then
    local key = step(self.cache.agents, self.state.agent, ev.key == "up" and -1 or 1)
    if key ~= self.state.agent then self.cache.field = rex.tui.field{ text = "" } end
    self.state.agent = key
  elseif ev.key == "enter" then
    if self.cache.field.text:find("%S") then message(self) else go(self) end
  elseif ev.key == "esc" then
    self.cache.field = rex.tui.field{ text = "" }
  elseif chosen(self) then
    self.cache.field:key(ev)
  end
end

function List.on.mouse(self, ev)
  if ev.kind == "wheel" then
    self.state.agent = step(self.cache.agents, self.state.agent, ev.dy > 0 and 1 or -1)
    return
  end
  tap(self, ev)
end

function List.on.paste(self, ev) if chosen(self) then paste(self, ev) end end
