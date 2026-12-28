-- rex-plugins: agents
-- Both panes use the same decisions, drafts, navigation and detail renderer.
-- The dashboard holds one of each, and gives keys to the side in use.
local model = require("agents_model")
local drafts = require("agents_drafts")
local screen = require("agents_screen")
local Inbox = rex.block_type{
  name = "thehumanworks.agents.inbox", title = "Agent Inbox",
  description = "Requests, conversations and agent activity.",
}
local List = rex.block_type{
  name = "thehumanworks.agents.list", title = "Agents",
  description = "Tasks, status and messages across Rex servers.",
}
local Dashboard = rex.block_type{
  name = "thehumanworks.agents.dashboard", title = "Agent Dashboard",
  description = "The inbox and the agent list side by side.",
}

local function say(self, text, bad)
  self.cache.notice = { text = tostring(text), bad = bad, until_at = rex.time.monotonic() + 5 }
end

local function invoke(self, name, args)
  local result, err = rex.invoke(name, args)
  if err then
    -- A block can be created before it belongs to a session. Retry on the
    -- regular first tick without showing a transient startup error.
    if name == "agents_snapshot" and not self.cache.unavailable and not self.cache.data
      and tostring(err):find("block_id requires session_id", 1, true) then return end
    say(self, tostring(err):gsub('^stream response "[^"]*" failed: ', ""):gsub(" %(status=%d+ code=[%w_]+%)$", ""), true)
    return
  end
  return result
end

local function reading(self)
  return self.cache.wide or self.state.open
end

-- A waiting thread also appears on its agent. Both editors address the same
-- question. A plain message and a reply never share an editor by accident.
local function destination(r)
  if not r then return end
  if r.pending then return r.pending.key, r.pending.answer.id end
  if r.thread then
    if r.stored then return end
    if r.answer then return r.key, r.answer.id end
    return r.channel and r.key or nil
  end
  return r.agent_key, r.hint
end

local function locked(self, r)
  return self.cache.unavailable or r.machine.stale or r.machine.readonly
end

local function editor(r)
  local key, question = destination(r)
  if key then return drafts.get(key, question) end
end

local function select_row(self, index, open)
  local c = self.cache
  local r = c.rows[math.max(1, math.min(#c.rows, index))]
  if not r or self.state.selected ~= r.key then
    c.scroll, c.armed = 0, nil
    if not r then self.state.open = false end
  end
  c.current, self.state.selected, c.editing = r, r and r.key, nil
  if open and r then
    self.state.open = true
    if c.visible then model.seen(r) end
  end
end

-- Rex may reorder the list while a keypress is in flight. Never let the
-- replacement row's existing draft take the place of one being edited.
local function apply(self, polling)
  local c = self.cache
  if not c.data then return end
  c.rows = model.filter(c.data[c.mode], self.state.view, c.search.text)
  local editing = polling and (c.editing or destination(c.current))
  if not drafts.has(editing) then editing = nil end
  for i, r in ipairs(c.rows) do
    if r.key == self.state.selected then
      if editing and c.mode == "list" and destination(r) ~= editing then
        -- A second question arrived. Keep showing the original thread (or
        -- the original plain message) until this draft has been dealt with.
        r.pending = nil
        for _, t in ipairs(c.data.inbox) do
          if t.key == editing and t.waiting and t.agent_key == r.key then
            r.pending, r.preview = t, t.preview
          end
        end
      end
      if not editing or destination(r) == editing then return select_row(self, i) end
      break
    end
  end
  if editing then
    if not c.editing then say(self, "Recipient changed. Draft kept. Select a row.", true) end
    c.current, c.armed, c.editing, self.state.open = nil, nil, editing, false
    return
  end
  self.state.open = false
  select_row(self, 1)
end

local function same_prompt(c)
  local a = c.current and c.current.agent
  local p = a and a.choice
  return p and c.armed and p.request and p.request == c.armed.request
    and p.text == c.armed.text and p.count == c.armed.count and p.kind == c.armed.kind
end

local function receive(self, visible, data)
  local c = self.cache
  c.visible, c.unavailable, c.data = visible, false, data
  apply(self, true)
  if c.armed and not same_prompt(c) then
    c.armed = nil
    say(self, "Prompt changed. Nothing sent.", true)
  end
  local n = c.mode == "list" and c.data.need or c.data.waiting
  local title = (c.mode == "list" and "Agents" or "Inbox") .. (n > 0 and " (" .. n .. ")" or "")
  if c.title ~= title then c.title = title; self:set_title(title) end
end

-- The dashboard's two sides share one snapshot, whichever of them asks for it.
local function refresh(self, force)
  local panels = self.panels or { self }
  local first = panels[1].cache
  if first.refreshing then return end
  first.refreshing = true
  local thread, archived = "", false
  for _, p in ipairs(panels) do
    local c = p.cache
    local t = c.current and (c.current.pending or c.current)
    if reading(p) and t and not t.machine.host and t.thread and (thread == "" or not c.aside) then thread = t.thread end
    if c.mode == "inbox" and p.state.view == model.archive_view then archived = true end
  end
  local snapshot = invoke(self, "agents_snapshot", { thread = thread, force = force or false, archived = archived })
  first.refreshing = false
  local data = snapshot and model.build(snapshot)
  for _, p in ipairs(panels) do
    if data then receive(p, snapshot.visible, data) else p.cache.unavailable = true end
  end
end

local function setup(self, mode)
  local c = self.cache
  c.mode, c.search, c.rows, c.scroll = mode, rex.tui.field{ text = "" }, {}, 0
  self.state.view = mode == "inbox" and self.state.view or 1
end

local function create(self, mode)
  setup(self, mode)
  refresh(self)
  self:every(1, function(b) refresh(b) end)
end

function Inbox:create() create(self, "inbox") end
function List:create() create(self, "list") end

local function index_of(rows, key)
  for i, r in ipairs(rows) do if r.key == key then return i end end
end

local function next_key(self)
  local c = self.cache
  local at = index_of(c.rows, self.state.selected) or 1
  for i = 1, #c.rows - 1 do
    local r = c.rows[(at + i - 1) % #c.rows + 1]
    if r.need and not locked(self, r) then return r.key end
  end
end

local function advance(self, next_id)
  local c = self.cache
  c.scroll, c.armed = 0, nil
  refresh(self, true)
  local i = next_id and index_of(c.rows, next_id)
  if i and c.rows[i].need then select_row(self, i, true)
  elseif not c.wide then self.state.open = false end
end

local function act(self, r, op, payload)
  if locked(self, r) then
    say(self, "Read only. Check the connection or server settings.", true)
    return
  end
  return invoke(self, "agents_user", { host = r.machine.host, op = op, payload = rex.json.encode(payload) })
end

local function go(self, r)
  if not r.agent then return say(self, "Agent has gone", true) end
  if act(self, r, "go", { block_id = r.agent.block_id }) then model.seen(r) end
end

local function send(self, r)
  local field, changed = editor(r)
  if not field or not field.text:find("%S") then
    if not r.thread then go(self, r) end
    return
  end
  if changed then return say(self, "Question changed. Clear the old draft before answering.", true) end
  local t = r.pending or r
  local args = { text = field.text }
  if t.answer then args.reply_to = t.answer.id
  elseif t.channel then args.channel = t.channel
  else args.to, args.pid, args.question_id = r.agent.block_id, r.agent.pid, r.hint end
  local next_id, key = next_key(self), destination(r)
  local result = act(self, r, "send", args)
  if not result then return end
  drafts.clear(key)
  if r.hint then model.dismiss(r) end
  say(self, result.status == "delivered" and "Sent" or result.status)
  if r.need then advance(self, next_id) else refresh(self, true) end
end

-- Returns how many moved. Each machine keeps its own messages.
local function archive(self, rows, restore)
  local machines, count = {}, 0
  for _, r in ipairs(rows) do
    local group = machines[r.machine]
    if not group then
      group = {}
      machines[r.machine] = group
    end
    group[#group + 1] = { thread = r.thread, last = r.last.id }
  end
  for machine, threads in pairs(machines) do
    local result = act(self, { machine = machine }, "archive", { threads = threads, restore = restore or false })
    if not result then return end
    count = count + result.count
  end
  return count
end

local function clear_inbox(self)
  local rows = {}
  for _, r in ipairs(self.cache.rows) do
    if r.thread and r.last and not r.need and not r.archived and not locked(self, r) and not drafts.has(r.key) then
      rows[#rows + 1] = r
    end
  end
  if #rows == 0 then return say(self, "Nothing to clear") end
  local count = archive(self, rows)
  if not count then return end
  say(self, "Archived " .. count .. (count == 1 and " conversation" or " conversations"))
  refresh(self, true)
end

local function done(self, r)
  if r.thread and not r.waiting then
    if not r.last then return say(self, "No posts to archive") end
    if r.stored then return say(self, "Older than 30 days, so it stays in the archive") end
    if drafts.has(r.key) then return say(self, "Send or clear your draft first.", true) end
    local count = archive(self, { r }, r.archived)
    if not count then return end
    say(self, count == 0 and "Conversation changed. Review it first." or r.archived and "Restored" or "Archived", count == 0)
    return refresh(self, true)
  end
  local _, changed = editor(r)
  if changed then return say(self, "Question changed. Clear the old draft before marking done.", true) end
  local t, next_id = r.pending or r, next_key(self)
  if t.waiting then
    if not act(self, r, "done", { thread = t.thread, expected = t.answer.id }) then return end
  elseif r.hint then
    model.dismiss(r)
  else return end
  say(self, r.hint and "Suggestion dismissed" or "Marked done")
  advance(self, next_id)
end

local function choose(self, n)
  local c = self.cache
  if not same_prompt(c) then return say(self, "Prompt changed. Nothing sent.", true) end
  if not c.read_all then return say(self, "Read the rest with ↓ first.", true) end
  local r, choice, next_id = c.current, c.armed, next_key(self)
  if n < 1 or n > choice.count then return end
  c.armed = nil
  if act(self, r, "choose", { block_id = r.agent.block_id, request = choice.request, n = n }) then
    say(self, "Decision queued for Claude")
    advance(self, next_id)
  end
end

-- A form to start an agent, on the selected row's machine. The fields are the
-- channel, the agent, the folder and the task, in the order shown.
local function open_form(self)
  local c, r = self.cache, self.cache.current
  local machine = r and r.machine or c.data and c.data.here
  if not machine then return end
  if locked(self, { machine = machine }) then
    return say(self, "Read only. Check the connection or server settings.", true)
  end
  if type(machine.apps) ~= "table" or #machine.apps == 0 then
    return say(self, "Update the agents plugin on " .. (machine.host or "this machine") .. " first", true)
  end
  local a = r and r.agent or {}
  local channel, folder = r and r.channel or (a.channels or {})[1], a.cwd
  for _, other in ipairs(machine.agents or {}) do
    if folder then break end
    for _, name in ipairs(other.channels or {}) do if name == channel then folder = other.cwd end end
  end
  c.finding = false
  c.form = {
    machine = machine, apps = machine.apps, app = 1, at = channel and 4 or 1,
    [1] = rex.tui.field{ text = channel or "" }, [3] = rex.tui.field{ text = folder or "~" },
    [4] = c.task or rex.tui.field{ text = "" }, -- kept if the form was closed
  }
end

local function close_form(self)
  local c = self.cache
  c.task, c.form = c.form[4], nil
end

local function submit_form(self)
  local c, form = self.cache, self.cache.form
  if form.busy then return end
  for _, i in ipairs{ 1, 3, 4 } do
    if not form[i].text:find("%S") then form.at = i; return end
  end
  form.busy, form.problem = true, nil
  local app = form.apps[form.app]
  local made = act(self, form, "spawn", {
    channel = form[1].text:match("^%s*(.-)%s*$"), app = app, cwd = form[3].text:match("^%s*(.-)%s*$"), text = form[4].text,
  })
  form.busy = nil
  if not made then
    form.problem = c.notice and c.notice.text -- it may not fit on the notice line
    return
  end
  if c.form == form then c.form = nil end
  c.task = nil
  say(self, "Started " .. made.app .. " in #" .. made.channel)
  refresh(self, true)
end

local function form_action(self, name, arg)
  local form = self.cache.form
  if name == "back" then close_form(self)
  elseif name == "start" then submit_form(self)
  elseif name == "field" then
    if arg == 2 then form.app = form.app % #form.apps + 1 end
    form.at = arg
  end
end

local function form_key(self, ev)
  local form, k = self.cache.form, ev.key
  if k == "esc" then close_form(self)
  elseif k == "up" or k == "shift+tab" then form.at = (form.at - 2) % 4 + 1
  elseif k == "down" or k == "tab" then form.at = form.at % 4 + 1
  elseif k == "enter" then
    if form.at == 4 then submit_form(self) else form.at = form.at + 1 end
  elseif form.at == 2 then
    if k == "left" then form.app = (form.app - 2) % #form.apps + 1
    elseif k == "right" or k == "space" or k == " " then form.app = form.app % #form.apps + 1 end
  elseif k == "ctrl+u" then form[form.at] = rex.tui.field{ text = "" }
  else form[form.at]:key(ev) end
end

local function move(self, by)
  local c = self.cache
  local i = index_of(c.rows, self.state.selected) or 0
  select_row(self, i + by)
  if c.visible and c.wide and c.current then model.seen(c.current) end
end

local function action(self, name, arg)
  local c, s = self.cache, self.state
  local r = c.current
  if c.form then return form_action(self, name, arg) end
  if name == "back" then
    if c.armed then c.armed, c.scroll = nil, 0
    elseif s.open and not c.wide and not c.finding then s.open = false
    elseif c.finding or c.search.text ~= "" then
      c.finding, c.search = false, rex.tui.field{ text = "" }
      apply(self)
    else s.open = false end
  elseif name == "scroll" then
    -- Threads start at the newest line. Agent details start at the top.
    c.scroll = math.max(0, c.scroll + (r and r.thread and -arg or arg))
  elseif c.armed then
    if name == "number" then choose(self, arg) end
  elseif name == "pick" then
    local i = index_of(c.rows, arg)
    if i then c.finding = false; select_row(self, i, true) end
  elseif name == "filter" then
    c.finding = not c.finding
    if c.finding then s.open = false end
  elseif name == "compact" then s.compact = not s.compact
  elseif name == "view" and c.mode == "inbox" then
    s.view, s.open = s.view % #model.views + 1, false
    apply(self)
    if s.view == model.archive_view then refresh(self) end
  elseif name == "refresh" then refresh(self, true)
  elseif name == "spawn" then open_form(self)
  elseif name == "archive" and c.mode == "inbox" then clear_inbox(self)
  elseif r then
    if name == "skip" then
      local i = index_of(c.rows, next_key(self))
      if i then select_row(self, i, true) else say(self, "No other requests") end
    elseif locked(self, r) then return say(self, "Read only. Check the connection or server settings.", true)
    elseif name == "clear" then
      local key = destination(r)
      if key then drafts.clear(key) end
    elseif name == "send" then send(self, r)
    elseif name == "done" then done(self, r)
    elseif name == "go" then go(self, r)
    elseif name == "choose" and r.agent and r.agent.choice and not r.thread then
      c.armed, c.scroll, c.read_to, c.read_all = r.agent.choice, 0, 0, false
      s.open = true
    end
  end
end

local shortcuts = {
  ["ctrl+f"] = "filter", ["ctrl+k"] = "compact", ["ctrl+n"] = "skip", ["ctrl+d"] = "done",
  ["ctrl+g"] = "go", ["ctrl+p"] = "choose", ["ctrl+u"] = "clear", ["ctrl+r"] = "refresh",
  ["ctrl+l"] = "archive", ["ctrl+t"] = "spawn",
  tab = "view", ["shift+tab"] = "view", esc = "back",
}

local function key(self, ev)
  local c, k = self.cache, ev.key
  if c.form then return form_key(self, ev) end
  if k == "esc" then return action(self, "back") end
  if c.finding then
    if k == "enter" or k == "ctrl+f" then c.finding = false; return end
    if k == "up" or k == "down" then c.finding = false; return move(self, k == "up" and -1 or 1) end
    c.search:key(ev)
    return apply(self)
  end
  if k == "up" or k == "down" then
    local by = k == "up" and -1 or 1
    if c.armed or reading(self) and not c.wide then return action(self, "scroll", by) end
    return move(self, by)
  elseif k == "pgup" or k == "pageup" or k == "page_up" then return action(self, "scroll", -8)
  elseif k == "pgdown" or k == "pagedown" or k == "page_down" then return action(self, "scroll", 8)
  elseif c.armed then
    if tonumber(k) then choose(self, tonumber(k)) end
    return
  elseif shortcuts[k] then return action(self, shortcuts[k]) end
  local r = c.current
  if not r then return end
  local field = editor(r)
  if k == "right" and not reading(self) then
    select_row(self, index_of(c.rows, r.key), true)
  elseif k == "left" and not c.wide and self.state.open and (not field or field.text == "") then
    action(self, "back")
  elseif k == "enter" then
    if reading(self) then action(self, "send")
    elseif c.mode == "list" and field.text == "" and not locked(self, r) then go(self, r)
    else select_row(self, index_of(c.rows, r.key), true) end
  elseif (reading(self) or c.mode == "list") and not locked(self, r) then
    if field then self.state.open = true; field:key(ev) end
  end
end

local function paste(self, ev)
  local c = self.cache
  if c.armed then return end
  local text = ev.text:gsub("%s+", " ")
  if c.form then
    if c.form.at ~= 2 then c.form[c.form.at]:insert(text) end
    return
  end
  if c.finding then c.search:insert(text); return apply(self) end
  if c.current and not locked(self, c.current) and (reading(self) or c.mode == "list") then
    local field = editor(c.current)
    if field then self.state.open = true; field:insert(text) end
  end
end

local function mouse(self, ev)
  local c = self.cache
  if ev.kind == "wheel" then
    if c.form then return end
    if c.armed or reading(self) and (not c.wide or ev.x and ev.x > c.split) then
      return action(self, "scroll", ev.dy)
    end
    return move(self, ev.dy > 0 and 1 or -1)
  end
  if ev.kind ~= "press" or ev.button ~= "left" then return end
  for _, hit in ipairs(c.hits or {}) do
    if ev.x >= hit.x and ev.x < hit.x + hit.w and ev.y >= hit.y and ev.y < hit.y + hit.h then
      if hit.key == self.state.selected then action(self, hit.name, hit.arg) end
      return
    end
  end
end

local function draw(self, f)
  local field, changed = editor(self.cache.current)
  screen.draw(self, f, field, changed)
end

for _, block in ipairs{ Inbox, List } do
  block.draw, block.key, block.on.mouse, block.on.paste = draw, key, mouse, paste
end

-- Each side is an ordinary pane with its own selection, filter and scroll
-- position. Side 1 is the inbox and side 2 is the agent list.
local function use(self, side)
  self.state.side = side
  for i, p in ipairs(self.cache.panels) do
    p.cache.aside = i ~= side
    if i ~= side then p.cache.finding = false end
  end
end

function Dashboard:create()
  local block, s = self, self.state
  s.inbox, s.list = s.inbox or {}, s.list or {}
  local inbox = { state = s.inbox, cache = { other = "Agents" },
    set_title = function(_, title) block:set_title((title:gsub("^Inbox", "Agent Dashboard"))) end }
  local list = { state = s.list, cache = { other = "Inbox" }, set_title = function() end }
  self.cache.panels = { inbox, list }
  inbox.panels, list.panels = self.cache.panels, self.cache.panels
  setup(inbox, "inbox")
  setup(list, "list")
  use(self, s.side == 2 and 2 or 1)
  refresh(inbox)
  self:every(1, function() refresh(inbox) end)
end

-- Side by side if both fit, or one above the other. In a small pane, only the
-- side in use, with a row to change it.
function Dashboard:draw(f)
  local c = self.cache
  local side, places = self.state.side, {}
  c.places, c.tabs = places, nil
  local function show(i, frame, x, y)
    places[#places + 1] = { side = i, x = x, y = y, w = frame.width, h = frame.height }
    draw(c.panels[i], frame)
  end
  if f.width >= 81 then
    local half = math.floor((f.width - 1) / 2)
    local left, rest = f:cut_left(half)
    local line, right = rest:cut_left(1)
    show(1, left, 0, 0)
    screen.divider(line)
    show(2, right, half + 1, 0)
  elseif f.height >= 27 then
    local half = math.floor((f.height - 1) / 2)
    local top, rest = f:cut_top(half)
    local line, bottom = rest:cut_top(1)
    show(1, top, 0, 0)
    screen.divider(line)
    show(2, bottom, 0, half + 1)
  else
    local bar, body = f:cut_top(1)
    c.tabs = screen.tabs(bar, side, c.panels[1].cache.data)
    show(side, body, 0, 1)
  end
end

function Dashboard:key(ev)
  local panel = self.cache.panels[self.state.side]
  if panel.cache.form then return key(panel, ev) end
  if ev.key == "tab" then return use(self, 3 - self.state.side) end
  -- Only the inbox has views, so its key works from either side.
  key(ev.key == "shift+tab" and self.cache.panels[1] or panel, ev)
end

function Dashboard.on.paste(self, ev) paste(self.cache.panels[self.state.side], ev) end

function Dashboard.on.mouse(self, ev)
  local c, press = self.cache, ev.kind == "press" and ev.button == "left"
  if c.tabs and press and ev.y == 1 then
    for i, tab in ipairs(c.tabs) do
      if ev.x >= tab.x and ev.x < tab.x + tab.w then return use(self, i) end
    end
    return
  end
  for _, p in ipairs(c.places or {}) do
    local x, y = (ev.x or 0) - p.x, (ev.y or 0) - p.y
    if x >= 1 and x <= p.w and y >= 1 and y <= p.h then
      if press then use(self, p.side) end
      return mouse(c.panels[p.side], { kind = ev.kind, button = ev.button, dy = ev.dy, x = x, y = y })
    end
  end
end
