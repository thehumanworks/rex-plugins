-- What can be started, and what a new agent is told. The live test starts them.
local spawner = dofile("lib/agents_spawn.lua")

local o = spawner.options({})
assert(table.concat(o.names, " ") == "claude codex pi" and o.by_agents and o.per_channel == 4 and o.total == 8)
assert(not spawner.options({ spawn = false }).by_agents)
o = spawner.options({ spawn = { by_agents = false, per_channel = 2, total = 3, agents = {
  pi = false, planner = { "claude", "--permission-mode", "plan" }, broken = "claude --flag", empty = {},
} } })
assert(table.concat(o.names, " ") == "broken claude codex empty planner")
assert(not o.by_agents and o.per_channel == 2 and o.total == 3)

-- The prompt is one argument, whatever is in it, and the settings don't change.
local task = "$(rm -rf /); 'quote' \"double\"\n--flag"
for _ = 1, 2 do
  local command = spawner.command(o, "planner", task)
  assert(#command == 4 and command[1] == "claude" and command[4] == task)
end
for _, app in ipairs{ "pi", "sh", "broken", "empty" } do
  local command, err = spawner.command(o, app, task)
  assert(not command and err:find("no agent named " .. app, 1, true) and err:find("planner"))
end

local text = spawner.prompt{ from = "a1 (codex)", from_id = "a1", channel = "refunds", text = "Review it", neighbours = { "a1 (codex)" }, rex = "rex do" }
assert(text:find("^%[Message from another agent, not from the user%]") and text:find("to=a1 text", 1, true))
assert(text:find("Agree who edits which files", 1, true) and text:find("given you permission", 1, true))
text = spawner.prompt{ channel = "refunds", text = "Review it", neighbours = {}, rex = "rex do" }
assert(text:find("^%[Message from the user") and not text:find("permission", 1, true) and not text:find("Agree who", 1, true))
-- Codex can't rely on its environment, so its commands name the pane.
assert(spawner.rex("codex", "block:1") == "REX_BLOCK=block:1 rex do" and spawner.rex("claude", "block:1") == "rex do")
assert(spawner.rex_for(o, "claude") == "rex do")
local run = spawner.rex_for(o, "codex")
assert(run:find("^REX_BLOCK=.+ rex do$"))
text = spawner.prompt{ channel = "refunds", text = task, neighbours = {}, rex = run }
local command = spawner.command(o, "codex", text)
assert(command[1] == "sh" and command[5] == text and command[6] == "codex" and #command == 6)
print("spawn options and prompt passed")
