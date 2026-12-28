-- rex-plugins: agents
-- Project the same snapshot into both views. A thread is durable. A status
-- or transcript hint is transient and never becomes an unread message.
local M = {}
local history, dismissed = {}, {}
local last_visible, away
local function key(machine, kind, id)
  local host = machine.host or ""
  return #host .. ":" .. host .. kind .. id
end

function M.name(a)
  if not a then return "Agent" end
  local label = a.label and a.label ~= "" and a.label ~= "shell" and a.label
  local name = (a.app or "agent") .. (a.id and " #" .. a.id or "")
  local place = label or a.session
  return place and place ~= "" and name .. " · " .. place or name
end

function M.who(m, side)
  if side == "to" and m.channel then
    return "#" .. m.channel .. (m.to_agent and ", " .. M.name(m.to_agent) .. " only" or "")
  end
  return m[side] == "user" and "You" or M.name(m[side .. "_agent"])
end

local function join(...)
  local out = {}
  for i = 1, select("#", ...) do
    local s = select(i, ...)
    if s and s ~= "" then out[#out + 1] = s end
  end
  return table.concat(out, " · ")
end
M.join = join

function M.project(a)
  return join(a.repo, a.branch, a.worktree ~= a.repo and a.worktree)
end

local function observe(row, visible, now, counts)
  local a = row.agent
  local mark = a.updated_at or a.state
  local h = history[row.key]
  if not h then
    h = { mark = mark, state = a.state }
    history[row.key] = h
  end
  if mark ~= h.mark or h.state ~= a.state then
    h.mark, h.state = mark, a.state
    h.new = a.state == "done" or a.state == "idle" and h.working
    h.change = row.error and "failed" or row.blocked and "blocked" or h.new and "finished" or nil
  end
  h.working = row.working
  row.unseen = h.new
  if visible and h.change then
    counts[h.change] = counts[h.change] + 1
    h.change = nil
  end
  h.at = now
end

function M.seen(row)
  local h = history[row.key]
  if h then h.new, row.unseen = false, false end
end

function M.dismiss(row)
  dismissed[row.agent_key] = row.hint
end

local function add_machine(data, machine, visible, now, counts)
  local agents, threads = {}, {}
  if machine.host then
    data.hosts[#data.hosts + 1] = machine.host .. (machine.problem and " · " .. machine.problem
      or machine.readonly and " · read only" or " · online")
  end
  for _, a in ipairs(machine.agents or {}) do
    -- An older server may still offer a terminal-based choice. Never arm it.
    local p = a.choice
    if p and (type(p.request) ~= "string" or type(p.text) ~= "string"
        or type(p.count) ~= "number" or p.count < 2 or p.count > 4) then a.choice = nil end
    local id = key(machine, "a", a.block_id .. "/" .. tostring(a.pid))
    local r = { key = id, agent_key = id, agent = a, machine = machine }
    r.blocked = a.state == "blocked" or a.background_blocked
    r.error = a.state == "error" or a.state == "failed"
    r.working = a.state == "working" or #(a.background or {}) > 0
    if not machine.stale then observe(r, visible, now, counts) end
    agents[a.block_id] = r
    data.list[#data.list + 1] = r
  end
  local function thread(id, channel)
    local t = threads[id]
    if not t then
      t = { key = key(machine, "t", id), thread = id, machine = machine, messages = {} }
      if channel then t.channel, t.members = channel, {} end
      threads[id] = t
    end
    return t
  end
  -- A channel with members and no posts still has a row, so the user can start.
  for _, a in ipairs(machine.agents or {}) do
    for _, channel in ipairs(a.channels or {}) do
      local t = thread("#" .. channel, channel)
      t.members[#t.members + 1] = M.name(a)
    end
  end
  for i, m in ipairs(machine.messages or {}) do
    local t = thread(m.thread, m.channel)
    t.messages[#t.messages + 1] = m
    t.last, t.order = m, i
    if not m.archived then t.current = true end
    if m.to == "user" then
      t.mine, t.answer = true, m
      if not m.read then t.waiting = true end
    elseif m.from == "user" then t.mine = true end
  end
  for _, t in pairs(threads) do
    local m = t.answer or t.last or {}
    local side = m.from == "user" and "to" or "from"
    local owner = agents[m[side]]
    local brief = m[side .. "_agent"]
    if owner and (not brief or not brief.pid or owner.agent.pid == brief.pid) then
      t.agent, t.agent_key = owner.agent, owner.key
      if t.waiting and (not owner.pending or t.order > owner.pending.order) then owner.pending = t end
    end
    t.archived = t.last ~= nil and not t.current
    t.stored = t.archived and t.last.stored -- history that agents can't answer any more
    t.need, t.time = t.waiting, t.last and t.last.sent or 0
    if t.channel then
      t.title = "#" .. t.channel
      t.preview = t.last and M.who(t.last, "from") .. ": " .. t.last.text or "No posts yet"
    else
      t.title = M.who(t.last, "from") .. " → " .. M.who(t.last, "to")
      t.preview = t.last.text
    end
    t.priority = t.waiting and 1 or 5
    data.inbox[#data.inbox + 1] = t
  end
  for _, r in pairs(agents) do
    local a = r.agent
    if not r.blocked and not r.error and a.question_id and not r.pending and dismissed[r.key] ~= a.question_id then r.hint = a.question_id end
    if r.error or r.blocked or r.hint then
      local notice = {
        key = r.key .. "/status", agent_key = r.key, agent = a, machine = machine,
        blocked = r.blocked, error = r.error, hint = r.hint,
        need = true, priority = r.hint and 3 or 2, title = M.name(a),
        preview = r.hint and a.question or a.doing or a.kind or a.state,
      }
      data.inbox[#data.inbox + 1] = notice
    end
    r.need = r.pending ~= nil or r.blocked or r.error or r.hint ~= nil
    r.priority = r.pending and 1 or (r.blocked or r.error) and 2 or r.hint and 3
      or r.working and 4 or r.unseen and 5 or 6
    r.title = M.name(a)
    r.preview = r.pending and r.pending.preview or r.hint and a.question
      or r.blocked and a.doing or a.task or a.summary or a.doing or a.last
    if r.need and not r.hint then data.need = data.need + 1
    elseif r.working and not r.hint then data.working = data.working + 1 end
  end
end

local function before(a, b)
  if a.priority ~= b.priority then return a.priority < b.priority end
  if a.time and b.time and a.time ~= b.time then return a.time > b.time end
  if a.order and b.order and a.order ~= b.order then return a.order > b.order end
  return a.key < b.key
end

function M.build(snapshot)
  local data = { inbox = {}, list = {}, hosts = {}, need = 0, waiting = 0, hints = 0, working = 0 }
  local counts, now = { finished = 0, failed = 0, blocked = 0 }, os.time()
  for _, machine in ipairs(snapshot.machines) do
    add_machine(data, machine, snapshot.visible, now, counts)
  end
  for _, row in ipairs(data.inbox) do
    if row.hint then data.hints = data.hints + 1
    elseif row.need then data.waiting = data.waiting + 1 end
  end
  table.sort(data.list, before)
  table.sort(data.inbox, before)
  if snapshot.visible then
    if last_visible and now - last_visible >= 300 then
      local parts = {}
      for _, label in ipairs{ "finished", "failed", "blocked" } do
        if counts[label] > 0 then parts[#parts + 1] = counts[label] .. " " .. label end
      end
      if #parts > 0 then away = { text = "While away · " .. table.concat(parts, ", "), until_at = now + 60 } end
    end
    last_visible = now
  end
  for id, h in pairs(history) do
    if now - h.at > 86400 then history[id], dismissed[id] = nil, nil end
  end
  data.here = snapshot.machines[1]
  data.away = away and away.until_at > now and away.text
  return data
end

M.views = { "All", "Needs you", "Conversations", "Agent activity", "Archived" }
M.archive_view = 5
local function matches(row, query)
  if query == "" then return true end
  local a = row.agent or {}
  local fields = { join(row.title, row.preview, row.machine.host, a.label, a.session, a.id, a.block_id,
    table.concat(a.background or {}, " "), not row.thread and a.channels and "#" .. table.concat(a.channels, " #"),
    a.repo, a.worktree, a.branch, a.cwd, a.task, a.summary, a.last, a.doing, a.state, a.question) }
  for _, m in ipairs(row.messages or {}) do
    local from, to = m.from_agent or {}, m.to_agent or {}
    fields[#fields + 1] = join(m.text, from.session, from.label, from.id, to.session, to.label, to.id)
  end
  local haystack = table.concat(fields, " "):lower()
  for word in query:lower():gmatch("%S+") do
    if not haystack:find(word, 1, true) then return false end
  end
  return true
end

function M.filter(rows, view, query)
  local result = {}
  for _, row in ipairs(rows) do
    local shown = view == 1 or view == 2 and row.need or view == 3 and row.mine
      or view == 4 and row.thread and (row.channel or not row.mine)
    if row.archived or view == M.archive_view then shown = row.archived and view == M.archive_view end
    if shown and matches(row, query) then
      result[#result + 1] = row
    end
  end
  return result
end

return M
