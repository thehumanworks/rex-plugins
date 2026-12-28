-- The form's own rules, with no pane, server or agent.
rex = { tui = { field = function(o)
  function o:insert(s) self.text = self.text .. s end
  function o:key(ev) if ev.key == "backspace" then self.text = self.text:sub(1, -2) elseif #ev.key == 1 then self:insert(ev.key) end end
  return o
end } }
local forms = dofile("lib/agents_form.lua")
local function keys(form, ...)
  local asked
  for _, k in ipairs{ ... } do asked = forms.key(form, { key = k }) end
  return asked
end
local function type_text(form, s) for c in s:gmatch(".") do keys(form, c) end end
local codex = { models = {
  { id = "one-large", efforts = { "low", "high", "ultra" } }, { id = "one-small", efforts = { "low" } }, { id = "one" },
}, efforts = { "low", "high" } }

-- It opens with what the user saved, on the first thing left to answer.
local machine = { apps = { "claude", "codex", "pi" }, setup = {
  app = "codex", worktree = true, agents = { codex = { model = "one-large", effort = "ultra" } },
} }
local form = forms.new{ machine = machine, channel = "refunds", folder = "/work" }
assert(forms.app(form) == "codex" and form.model == "one-large" and form.effort == "ultra" and form.worktree)
assert(form.at == "task" and table.concat(forms.rows(form), " ") == "channel agent model effort folder worktree name task")
forms.receive(form, "codex", codex)
assert(form.effort == "ultra")
type_text(form, "go")
local request = forms.request(form)
assert(request.model == "one-large" and request.effort == "ultra" and request.worktree and request.worktree_name == "")
assert(request.channel == "refunds" and request.cwd == "/work" and request.text == "go")

-- Another agent has its own saved choice, or the program's default.
forms.go(form, "agent")
keys(form, "right")
assert(forms.app(form) == "pi" and form.model == "default" and form.effort == "default")
keys(form, "left")
assert(form.model == "one-large" and form.effort == "ultra")

-- An effort level that the new model doesn't have goes back to the default.
keys(form, "tab")
assert(form.at == "model")
keys(form, "right")
assert(form.model == "one-small" and form.effort == "default")
assert(table.concat(forms.efforts(form), " ") == "default low")

-- Typing searches. An exact name comes first, and an unlisted one is allowed.
type_text(form, "large")
assert(form.model == "one-large" and #forms.models(form) == 2)
keys(form, "ctrl+u")
assert(form.model == "default" and table.concat(forms.efforts(form), " ") == "default low high")
type_text(form, "one")
assert(form.model == "one" and #forms.models(form) == 3)
keys(form, "right")
assert(form.model == "one-large")
keys(form, "ctrl+u")
type_text(form, "brand/new")
assert(form.model == "brand/new" and #forms.models(form) == 1)
keys(form, "enter")
assert(form.at == "effort" and form.model == "brand/new" and form.query.text == "")
keys(form, "right", "right")
assert(form.effort == "high")

-- The worktree's name is only asked for, and sent, with a worktree.
forms.go(form, "worktree")
keys(form, "space")
assert(not form.worktree and not forms.request(form).worktree_name)
keys(form, "down")
assert(form.at == "task")
keys(form, "up", "right", "down")
assert(form.worktree and form.at == "name")
type_text(form, "api")
assert(forms.request(form).worktree_name == "api")
local default = forms.default(form)
assert(default.app == "codex" and default.model == "brand/new" and default.effort == "high" and default.worktree)
assert(keys(form, "ctrl+s") == "save" and keys(form, "esc") == "close" and keys(form, "down", "enter") == "start")

-- With nothing saved, or damaged settings, it uses each program's defaults.
for _, setup in ipairs{ false, "x", {}, { app = "gone", agents = 1 } } do
  local plain = forms.new{ machine = { apps = { "claude" }, setup = setup or nil } }
  assert(forms.app(plain) == "claude" and plain.model == "default" and not plain.worktree and plain.at == "channel")
  local none, missing = forms.request(plain)
  assert(not none and missing == "channel")
end
print("form passed")
