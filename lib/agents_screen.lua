-- rex-plugins: agents
local model = require("agents_model")
local forms = require("agents_form")
local join = model.join
local M = {}
local style = rex.tui.style
local normal, dim, bold = style{}, style{ dim = true }, style{ bold = true }
local active, button = style{ reverse = true, bold = true }, style{ reverse = true }
local ask = style{ fg = "#d08a2e", bold = true }
local blue = style{ fg = "#4a86e8", bold = true }
local bad, good = style{ fg = "#e0566f" }, style{ fg = "#4f9d57" }

local function flat(s) return (tostring(s or ""):gsub("%s+", " ")) end
local function cut(s, width) return rex.text.truncate(flat(s), math.max(0, width)) end
local function age(when)
  local d = os.time() - when
  if d < 60 then return "now" end
  if d < 3600 then return math.floor(d / 60) .. "m" end
  if d < 86400 then return math.floor(d / 3600) .. "h" end
  return math.floor(d / 86400) .. "d"
end

local function badge(r)
  if r.machine.stale then
    if r.machine.problem == "Refreshing…" then return "·", "refreshing", dim end
    return "?", "offline", bad
  end
  if r.waiting or r.pending then return "◆", "answer", ask end
  if r.error then return "✗", "failed", bad end
  if r.blocked then return "◆", r.agent.kind or "blocked", ask end
  if r.hint then return "?", "possible", ask end
  if r.thread then return " ", r.last and age(r.time) or "new", dim end
  if r.working then return "●", "working", blue end
  if r.unseen then return "✓", "unseen", good end
  return "○", r.agent.state or "ready", dim
end

local function hit(self, x, y, w, h, name, arg)
  local hits = self.cache.hits
  hits[#hits + 1] = { x = x, y = y, w = w, h = h, name = name, arg = arg, key = self.state.selected }
end

local function buttons(self, f, x0, y0, width, height)
  local x, y = 0, 0
  return function(label, name, arg)
    local w = rex.text.width(label) + 2
    if x + w > width then x, y = 0, y + 1 end
    if w > width or y >= height then return end
    f:print(x0 + x, y0 + y, button, " " .. label .. " ")
    hit(self, x0 + x, y0 + y, w, 1, name, arg)
    x = x + w + 1
  end
end

local function list(self, f, y, width, height)
  local c, s = self.cache, self.state
  local step = s.compact and 1 or 2
  local fit = math.floor(height / step)
  local at = 1
  for i, row in ipairs(c.rows) do if row == c.current then at = i end end
  local first = math.min(c.first or 1, math.max(1, #c.rows - fit + 1))
  if at < first then first = at elseif at >= first + fit then first = at - fit + 1 end
  c.first = first
  if #c.rows == 0 then
    local none = c.search.text ~= "" and "No matches" or c.mode == "list" and "No active agents"
      or s.view == 2 and "Nothing needs you" or s.view == model.archive_view and "Nothing archived" or "No messages"
    f:print(2, y, dim, cut(none, width - 2))
  end
  for i = first, math.min(#c.rows, first + fit - 1) do
    local r = c.rows[i]
    local mark, label, color = badge(r)
    local room = width - 5 - rex.text.width(label)
    local title = join(r.machine.host and cut(r.machine.host, math.max(8, math.floor(room / 3))), r.title)
    local project = r.agent and model.project(r.agent)
    local detail = join(project, r.preview)
    if s.compact then
      if not r.thread and r.agent then
        local a = r.agent
        title = join(r.machine.host, a.app .. " #" .. a.id, a.branch or a.repo, a.label ~= "shell" and a.label, r.preview)
      else title = join(title, detail) end
    end
    f:print(1, y, r == c.current and bold or normal, r == c.current and "▌" or " ")
    f:print(2, y, color, mark)
    f:print(4, y, r == c.current and (c.aside and bold or active) or normal, cut(title, room))
    f:print(width - rex.text.width(label), y, color, label)
    if step == 2 then
      f:print(1, y + 1, bold, r == c.current and "▌" or " ")
      f:print(4, y + 1, dim, cut(detail, width - 4))
    end
    hit(self, 1, y, width, step, "pick", r.key)
    y = y + step
  end
end

local function lines_for(r, width, armed)
  local lines = {}
  local function add(color, text)
    if not text or text == "" then return end
    for _, l in ipairs(rex.text.wrap(text, width)) do lines[#lines + 1] = { color, l } end
  end
  local function section(title, body)
    if body and body ~= "" then add(blue, title); add(normal, body) end
  end
  if armed then
    add(ask, "Read before choosing")
    for l in (armed.text .. "\n"):gmatch("([^\n]*)\n") do
      if l == "" then lines[#lines + 1] = { normal, "" } else add(normal, l) end
    end
  elseif r.thread then
    if r.machine.host then add(dim, r.machine.host) end
    if r.channel then
      add(dim, "In #" .. r.channel .. " · " .. (#r.members > 0 and table.concat(r.members, ", ") or "no agents now"))
      lines[#lines + 1] = { normal, "" }
      if not r.last then add(dim, r.preview) end
    end
    for _, m in ipairs(r.messages) do
      add(m.from == "user" and ask or blue, model.who(m, "from") .. " → " .. model.who(m, "to") .. os.date("  %H:%M", m.sent))
      add(normal, m.text)
      lines[#lines + 1] = { normal, "" }
    end
  else
    local a = r.agent
    add(bold, join(r.machine.host, model.name(a), a.label ~= "shell" and a.label ~= "" and a.session))
    add(dim, join(model.project(a), a.cwd))
    if a.channels then add(dim, "In #" .. table.concat(a.channels, ", #")) end
    if r.pending then section("Waiting for your reply", r.pending.answer.text) end
    if r.hint then section("Possible question", a.question) end
    if a.waiting and a.waiting > 0 then add(dim, "Queued for this agent · " .. a.waiting) end
    if r.blocked and not a.choice then add(ask, "Open the agent pane to respond to this prompt.") end
    if a.choice then add(ask, "Choose to review this prompt · Ctrl+P") end
    section(join(a.state, a.kind), a.doing)
    section("Task", a.task)
    section("Recap", a.summary)
    for i, task in ipairs(a.background or {}) do
      if i == 1 then add(blue, "Background tasks") end
      add(normal, "• " .. task)
    end
    section("Last response", a.last)
  end
  return lines
end

local function detail(self, f, x, y, width, height, field, changed)
  local c, r = self.cache, self.cache.current
  if not r then return end
  local locked = r.machine.stale or r.machine.readonly or c.unavailable
  local compose = field and not c.armed and not locked
  local nbuttons = width < 31 and 3 or width < 60 and 2 or 1
  local body = height - nbuttons - (compose and 2 or 0)
  local lines = lines_for(r, width - 2, c.armed)
  local max = math.max(0, #lines - body)
  if c.armed then
    local shape = width .. "/" .. body
    if c.shape ~= shape then c.shape, c.read_to, c.scroll = shape, 0, 0 end
    c.scroll = math.min(c.scroll, c.read_to)
    c.read_to = math.max(c.read_to, math.min(c.scroll, max) + body)
    c.read_all = c.read_to >= #lines
  end
  c.scroll = math.min(max, c.scroll)
  local first = r.thread and not c.armed and max - c.scroll or c.scroll
  for i = 1, math.min(#lines, body) do
    local line = lines[first + i]
    f:print(x, y + i - 1, line[1], line[2])
  end
  if max > 0 then
    if first > 0 then f:print(x + width - 1, y, dim, "↑") end
    if first < max then f:print(x + width - 1, y + body - 1, dim, "↓") end
  end
  local bar = buttons(self, f, x, y + height - nbuttons, width, nbuttons)
  if c.armed then
    bar("Cancel", "back")
    if c.read_all then
      for n = 1, c.armed.count do bar(tostring(n), "number", n) end
    else bar("Read more ↓", "scroll", body) end
    return
  end
  if compose then
    local who = r.agent or r.answer and r.answer.from_agent
    local title = changed and "Question changed · clear draft" or join(r.machine.host, r.channel and "#" .. r.channel or model.name(who))
    f:print(x, y + body, changed and bad or dim, cut("─ " .. title, width))
    f:print(x, y + body + 1, blue, "› ")
    local _, line = f:row(y + body + 1):cut_left(x + 1)
    if field.text == "" then line:print(1, 1, dim, cut(r.channel and "Post to every member"
      or (r.thread or r.pending) and "Type your reply" or "Type a message", width - 2))
    elseif c.aside then line:print(1, 1, normal, cut(field.text, width - 2)) -- no cursor
    else line:field(field) end
  end
  if not c.wide then bar("Back", "back") end
  if locked then return end
  if r.agent and r.agent.choice and not r.thread then bar("Choose", "choose") end
  if changed then bar("Clear draft", "clear") elseif compose then bar("Send", "send") end
  if r.waiting or r.pending or r.hint then bar(r.hint and "Dismiss" or "Done", "done")
  elseif r.thread and r.last and not r.stored then bar(r.archived and "Restore" or "Archive", "done") end
  if r.need then bar("Skip", "skip") end
  if r.channel and not c.wide then bar("+ Agent", "spawn") end
  if r.agent then bar(width < 38 and "Go" or "Go to pane", "go") end
end

function M.divider(f)
  local line = f.width == 1 and "│" or ("─"):rep(f.width)
  for y = 1, f.height do f:print(1, y, dim, line) end
end

-- The value of a row with a choice, and a note about it.
local function choice(o, row)
  if row == "agent" then return forms.app(o) end
  if row == "worktree" then return o.worktree and "yes" or "no", o.worktree and "a new branch and folder" or "works in the folder itself" end
  if row == "effort" then return o.effort end
  local found = o.choices[forms.app(o)]
  local note = not found and "loading…" or found.problem
  if o.at == "model" then
    if o.query.text ~= "" then note = "search: " .. o.query.text
    elseif not note then note = "type to search " .. #found.models end
  end
  return o.model, note
end

local function form(self, f, y)
  local c, bottom = self.cache, f.height - 1
  local o, w = c.form, f.width - 10
  local bar = buttons(self, f, 1, f.height, f.width, 1)
  if o.done then
    for i, line in ipairs(rex.text.wrap(o.done, f.width)) do
      if y + i - 1 <= bottom then f:print(1, y + i - 1, i == 1 and good or normal, line) end
    end
    return bar("OK", "start")
  end
  local rows, at = forms.rows(o), 1
  for i, row in ipairs(rows) do if row == o.at then at = i end end
  if bottom - y + 1 > #rows then
    f:print(1, y, bold, cut(join(o.machine.host, "Start an agent in a channel"), f.width))
    y = y + 1
  end
  -- A short pane scrolls to keep the row in use in view.
  local fit = math.min(#rows, bottom - y + 1)
  local first = math.max(1, math.min(at - math.floor(fit / 2), #rows - fit + 1))
  for i = first, first + fit - 1 do
    local row = rows[i]
    local on = row == o.at and not c.aside
    f:print(1, y, row == o.at and blue or dim, forms.labels[row])
    if forms.pick[row] then
      local value, note = choice(o, row)
      value = cut("‹ " .. value .. " ›", w)
      f:print(11, y, on and active or normal, value)
      local x = 11 + rex.text.width(value) + 2
      if note and x + 8 < f.width then f:print(x, y, dim, cut(note, f.width - x)) end
    else
      local _, line = f:row(y):cut_left(10)
      if on then line:field(o[row])
      elseif o[row].text ~= "" then line:print(1, 1, normal, cut(o[row].text, w))
      else line:print(1, 1, dim, cut(forms.hints[row] or "", w)) end
    end
    hit(self, 1, y, f.width, 1, "field", row)
    y = y + 1
  end
  if o.problem then
    for i, line in ipairs(rex.text.wrap(o.problem, f.width)) do
      if y + i - 1 <= bottom then f:print(1, y + i - 1, bad, line) end
    end
  elseif o.at == "model" and bottom - y >= 1 then
    local models, i = forms.models(o), 1
    for n, id in ipairs(models) do if id == o.model then i = n end end
    local room = bottom - y + 1
    local from = math.max(1, math.min(i - math.floor(room / 2), #models - room + 1))
    for n = from, math.min(#models, from + room - 1) do
      if n == i then f:print(11, y, bold, "▌") end
      f:print(13, y, n == i and bold or dim, cut(models[n], w - 2))
      hit(self, 11, y, w, 1, "model", models[n])
      y = y + 1
    end
  end
  bar(o.busy or "Start", "start")
  bar("Cancel", "back")
  bar("Save as default", "save")
end

-- Returns where each tab is, in order.
function M.tabs(f, side, data)
  local out, x = {}, 1
  f:fill(normal)
  for i, name in ipairs{ "Inbox", "Agents" } do
    local n = data and (i == 1 and data.waiting or i == 2 and data.need) or 0
    local label = " " .. name .. (n > 0 and " (" .. n .. ")" or "") .. " "
    f:print(x, 1, i == side and active or dim, label)
    out[i] = { x = x, w = #label }
    x = x + #label + 1
  end
  return out
end

function M.draw(self, f, field, changed)
  local c, s = self.cache, self.state
  c.hits, c.wide = {}, f.width >= 90
  f:fill(normal)
  if f.width < 24 or f.height < 11 then f:print(1, 1, dim, "Expand pane"); return end
  local d = c.data
  if not d then f:print(1, 1, bad, cut(c.notice and c.notice.text or "Connecting…", f.width)); return end
  local inbox = c.mode == "inbox"
  local title = inbox and "Inbox" or "Agents"
  local count = inbox and d.waiting or d.need
  local note = count .. (count == 1 and " needs you" or " need you")
  if d.hints > 0 then note = join(note, d.hints .. " possible") end
  if not inbox then
    for _, item in ipairs{ d.working .. " working", (#d.list - count - d.hints - d.working) .. " ready" } do
      if rex.text.width(join(note, item)) <= f.width - 8 then note = join(note, item) end
    end
  end
  f:print(1, 1, c.aside and dim or c.other and active or bold, c.other and " " .. title .. " " or title)
  f:print_right(1, ask, cut(note, f.width - 8))
  local y = 2
  if not c.finding and c.notice and c.notice.until_at > rex.time.monotonic() then
    f:print(1, y, c.notice.bad and bad or good, cut(c.notice.text, f.width))
  elseif c.finding or c.search.text ~= "" then
    f:print(1, y, blue, "Find ")
    local _, line = f:row(y):cut_left(5)
    if c.finding then line:field(c.search) else line:print(1, 1, dim, cut(c.search.text, line.width)) end
  else
    local hint = c.aside and "Tab or click to use this side" or c.form and (c.form.done and "Enter close"
      or forms.pick[c.form.at] and "←→ choose · Tab next · Ctrl+S save as default" or "Tab next · Ctrl+S save as default · Esc cancel")
      or c.other and "Tab " .. c.other or ""
    for _, entry in ipairs((c.aside or c.form) and {} or { inbox and "Ctrl+F find · Ctrl+L clear" or "Ctrl+F find", "Ctrl+T start agent", "Ctrl+K compact", "Ctrl+N next", "Ctrl+G go", "Ctrl+P choose" }) do
      local longer = hint == "" and entry or join(hint, entry)
      if rex.text.width(longer) > f.width then break end
      hint = longer
    end
    f:print(1, y, dim, cut(d.away or hint, f.width))
  end
  y = y + 1
  if #d.hosts > 0 then
    f:print(1, y, dim, cut(join("Local", table.concat(d.hosts, "  ")), f.width))
    y = y + 1
  end
  if c.form then return form(self, f, y) end
  local height = f.height - y + 1
  c.split = c.wide and math.floor(f.width * .41) or f.width
  if c.wide or not s.open then
    list(self, f, y, c.split, height - 1)
    local bar = buttons(self, f, 1, f.height, c.split, 1)
    if inbox then bar(model.views[s.view], "view") end
    bar(c.finding and "OK" or "Find", "filter")
    bar("+ Agent", "spawn")
    if inbox and s.view ~= model.archive_view then bar("Clear", "archive") end
    bar(s.compact and "Full" or "Compact", "compact")
    bar("Refresh", "refresh")
  end
  if c.wide then
    for i = y, f.height do f:print(c.split + 1, i, dim, "│") end
    detail(self, f, c.split + 3, y, f.width - c.split - 2, height, field, changed)
  elseif s.open then detail(self, f, 1, y, f.width, height, field, changed) end
end

return M
