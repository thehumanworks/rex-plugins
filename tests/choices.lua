-- Synthetic Claude Code screens and Rex methods. No terminal receives these keys.
local choices = dofile("lib/agents_choices.lua")
local row = {
  block_id = "pane", session_id = "session", app = "claude", pid = 44,
  state = "blocked", kind = "permission", updated_at = "2026-12-28T00:00:01Z",
}
local rule = ("─"):rep(40)
local command = table.concat({
  "previous output", rule, " Bash command", "  make test", "",
  " Do you want to proceed?", " ❯ 1. Yes", "   2. Yes, and remember",
  "      for this repository", "   3. No", "", " tab to amend · esc to cancel", "",
}, "\n")
local question = table.concat({
  rule, " Ask · Branch", "", " Which branch?", "", "   1. Main", "      Stable",
  " ❯ 2. Release", "   3. Type something else", " ↑/↓ to navigate · enter to select · esc to cancel",
}, "\n")
local screen, root, pressed, failure = command, {
  app = "claude-code", owner = { pid = row.pid }, state = row.state,
  kind = row.kind, updated_at = row.updated_at,
}, {}
local old_rex = rex
rex = { block = {} }
function rex.block.call(creator, method, args)
  assert(creator == "com.superlogical.terminal")
  assert(args.block_id == "pane" and args.session_id == "session")
  if method == "format" then
    assert(args.area.from.tag == "active")
    return { content = screen }
  elseif method == "program_status" then
    return { records = { { id = "background" }, root } }
  end
  assert(method == "input" and #args.parts == 1)
  pressed[#pressed + 1] = args.parts[1].key
  if failure then return nil, failure end
  return {}
end

local original = assert(choices.inspect(row))
assert(original.text:find("make test", 1, true))
assert(not original.text:find("previous output", 1, true))
assert(#original.options == 3 and original.options[2]:find("for this repository", 1, true))
for _, text in ipairs({
  "", command:sub((command:find(" Bash command"))), command .. "other text",
  command:gsub("previous output\n" .. rule, "─"),
  command:gsub("esc to cancel", "esc to cancel > text"),
  command:gsub("make test", "make …"), command:gsub("make test", "5 more lines"),
  command:gsub("❯", " "), command:gsub("3%. No", "4. No"),
  command:gsub("   3%. No", " ❯ 3. No"), command:gsub("3%. No", "3. [ ] No"),
  command:gsub("tab to amend", "type your comment"), command:gsub("make test", "make\027test"),
  command:gsub("2%. Yes", "1. Yes"), command:gsub("   2%.", "  2."),
  command:gsub("make test", "make test … +10"), command:gsub("make test", "make \226\128\174test"),
  (command:gsub("3%. No", "3. No\n $ ")),
}) do
  screen = text
  assert(not choices.inspect(row), "Unexpected choice in " .. text)
end
local function refused(choice, n)
  local count = #pressed
  local sent, err = choices.answer(row, choice, n)
  assert(not sent and err and #pressed == count, tostring(err))
end
screen = command:gsub("make test", "make lint")
refused(original, 1)
screen = command:gsub("Yes", "OK")
refused(original, 1)
screen = command:gsub(" ❯ 1%.", "   1."):gsub("   3%.", " ❯ 3.")
refused(original, 1)
screen = command
original.block_id = "other"
refused(original, 1)
original.block_id = row.block_id
for _, pair in ipairs({
  { "app", "codex" }, { "kind", "auth" }, { "state", "idle" },
  { "updated_at", "2026-12-28T00:00:02Z" }, { "owner", { pid = 77 } },
}) do
  local name, value = pair[1], pair[2]
  local before = root[name]
  root[name] = value
  refused(original, 1)
  root[name] = before
end
row.app = "codex"
assert(not choices.inspect(row))
refused(original, 1)
row.app = "claude"
for _, n in ipairs({ 0, 4, 1.5, "2", true }) do refused(original, n) end
original.options[2] = "No"
refused(original, 2)
original = choices.inspect(row)
assert(choices.answer(row, original, 3))
assert(#pressed == 1 and pressed[1] == "3")
refused(original, 3)

screen = question
row.kind, root.kind = "question", "question"
row.updated_at, root.updated_at = "2026-12-28T00:01:00Z", "2026-12-28T00:01:00Z"
local ask = assert(choices.inspect(row))
assert(ask.options[1] == "Main Stable")
refused(ask, 3)
for _, text in ipairs({
  question:gsub("to navigate", "to switch"), question:gsub("to select", "to toggle"),
  question:gsub("Ask · Branch", "Ask · Branch · Submit"),
  (question:gsub("1%. Main", "1. [ ] Main")),
}) do
  screen = text
  assert(not choices.inspect(row))
end
screen, failure = question, "timeout"
local ok, err = choices.answer(row, ask, 2)
assert(not ok and err and #pressed == 2 and pressed[2] == "2")
refused(ask, 2)
rex = old_rex
print("choices ok")
