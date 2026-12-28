-- rex-plugins: agents
-- The form that starts an agent: what is in it and what each key does. It
-- draws nothing and calls nothing, so agents_blocks.lua and agents_screen.lua
-- can stay about the panes.
local M = {}
local DEFAULT = "default"
M.labels = {
  channel = "Channel", agent = "Agent", model = "Model", effort = "Effort",
  folder = "Folder", worktree = "Worktree", name = "Name", task = "Task",
}
M.hints = {
  channel = "a new or existing name", name = "optional, for the worktree and its branch",
  task = "what it should do first",
}
local PICK = { agent = true, model = true, effort = true, worktree = true }
M.pick = PICK

local function field(text) return rex.tui.field{ text = text or "" } end

local function index_of(list, value)
  for i, v in ipairs(list) do if v == value then return i end end
end

function M.app(form) return form.apps[form.app] end

-- The user's saved choice for this agent.
local function recall(form)
  local saved = form.saved[M.app(form)] or {}
  form.model, form.effort = saved.model or DEFAULT, saved.effort or DEFAULT
  form.query = field()
end

-- `o` has the machine, and the channel, folder and unsent task if there are any.
function M.new(o)
  local setup = type(o.machine.setup) == "table" and o.machine.setup or {}
  local form = {
    machine = o.machine, apps = o.machine.apps, app = index_of(o.machine.apps, setup.app) or 1,
    channel = field(o.channel), folder = field(o.folder or "~"), name = field(), task = o.task or field(),
    worktree = setup.worktree == true, saved = {}, choices = {}, at = o.channel and "task" or "channel",
  }
  for app, saved in pairs(type(setup.agents) == "table" and setup.agents or {}) do form.saved[app] = saved end
  recall(form)
  return form
end

function M.rows(form)
  local rows = { "channel", "agent", "model", "effort", "folder", "worktree" }
  if form.worktree then rows[#rows + 1] = "name" end
  rows[#rows + 1] = "task"
  return rows
end

local function current_choices(form)
  return form.choices[M.app(form)] or { models = {}, efforts = {} }
end

-- What typing in the model row finds. Any other name can be used as typed,
-- because a program can accept more than it lists.
function M.models(form)
  local query, out = form.query.text:lower(), {}
  if not query:find("%S") then out[1] = DEFAULT end
  for _, m in ipairs(current_choices(form).models) do
    local found = true
    for word in query:gmatch("%S+") do found = found and m.id:lower():find(word, 1, true) end
    if m.id:lower() == query then table.insert(out, 1, m.id) elseif found then out[#out + 1] = m.id end
  end
  if query:find("^%S+$") and not index_of(out, form.query.text) then out[#out + 1] = form.query.text end
  return out
end

function M.efforts(form)
  local found, out = current_choices(form), { DEFAULT }
  local efforts = found.efforts
  for _, m in ipairs(found.models) do if m.id == form.model and m.efforts then efforts = m.efforts end end
  for _, effort in ipairs(efforts) do out[#out + 1] = effort end
  return out
end

local function set_model(form, model)
  form.model = model
  if form.choices[M.app(form)] and not index_of(M.efforts(form), form.effort) then form.effort = DEFAULT end
end

-- The lists arrive after the form opens. Keep a saved choice they don't have:
-- the program may still accept it.
function M.receive(form, app, choices)
  form.choices[app] = choices
end

local function step(form, row, by)
  local function turn(list, value)
    local i = index_of(list, value)
    return list[i and (i - 1 + by) % #list + 1 or 1]
  end
  if row == "agent" then
    form.app = (form.app - 1 + by) % #form.apps + 1
    recall(form)
  elseif row == "model" then set_model(form, turn(M.models(form), form.model) or form.model)
  elseif row == "effort" then form.effort = turn(M.efforts(form), form.effort)
  elseif row == "worktree" then form.worktree = not form.worktree end
end

function M.go(form, row)
  if form.at ~= row then form.query = field() end
  form.at = row
end

local function move(form, by)
  local rows = M.rows(form)
  M.go(form, rows[(index_of(rows, form.at) - 1 + by) % #rows + 1])
end

function M.tap(form, row)
  -- A second tap changes a choice. The model has a list to tap instead.
  if PICK[row] and row ~= "model" then step(form, row, 1) end
  M.go(form, row)
end

function M.choose_model(form, model)
  set_model(form, model)
  form.query = field()
end

-- Returns "close", "start" or "save" if the key asks for that.
function M.key(form, ev)
  local k, row = ev.key, form.at
  if k == "esc" then return "close"
  elseif k == "ctrl+s" then return "save"
  elseif k == "up" or k == "shift+tab" then move(form, -1)
  elseif k == "down" or k == "tab" then move(form, 1)
  elseif k == "enter" then
    if row == "task" then return "start" end
    move(form, 1)
  elseif PICK[row] and (k == "left" or k == "right") then step(form, row, k == "left" and -1 or 1)
  elseif row == "model" then
    if k == "ctrl+u" then M.choose_model(form, DEFAULT) else form.query:key(ev) end
    if form.query.text:find("%S") then set_model(form, M.models(form)[1] or form.model) end
  elseif PICK[row] then
    if k == "space" or k == " " then step(form, row, 1) end
  elseif k == "ctrl+u" then form[row] = field()
  else form[row]:key(ev) end
end

function M.paste(form, text)
  if form.at == "model" then
    form.query:insert((text:gsub("%s", "")))
    if form.query.text ~= "" then set_model(form, M.models(form)[1] or form.model) end
  elseif not PICK[form.at] then form[form.at]:insert(text) end
end

local function trim(s) return s:match("^%s*(.-)%s*$") end

-- Returns nil and the first row that still needs an answer.
function M.request(form)
  for _, row in ipairs{ "channel", "folder", "task" } do
    if not form[row].text:find("%S") then return nil, row end
  end
  return {
    channel = trim(form.channel.text), app = M.app(form), cwd = trim(form.folder.text), text = form.task.text,
    model = form.model, effort = form.effort, worktree = form.worktree,
    worktree_name = form.worktree and trim(form.name.text) or nil,
  }
end

function M.default(form)
  return { app = M.app(form), model = form.model, effort = form.effort, worktree = form.worktree }
end

function M.saved(form, setup)
  form.saved = type(setup) == "table" and setup.agents or form.saved
end

return M
