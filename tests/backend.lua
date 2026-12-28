-- Inject process and transcript changes at specific Rex calls. The live tests
-- cover store serialization and actual Rex input for the same actions.
local actions, inputs, messages = {}, {}, {}
local agent = { session_id = "s", block_id = "agent" }
local user = { session_id = "s", block_id = "inbox" }
local root = { owner = { pid = 10 }, app = "codex", state = "idle" }
local child = { id = "review", state = "blocked", title = "Choose a branch" }
local question, scans, replace_after, fail_input = "q1", 0
local modules = {
  agents_context = { enrich = function(rows, _, force)
    scans = scans + 1
    rows[1].question_id = force and question or "q1"
  end },
  agents_notifications = { notify = function() end, visible = function() end, is_visible = function() return true end },
  agents_remote = { collect = function() return {} end },
  agents_spawn = dofile("lib/agents_spawn.lua"),
  agents_choices = {},
}
local api = {
  time = { monotonic = function() return 10 end },
  action = function(a) actions[a.name] = a.run end,
  bind = function() end, plugin = function() end,
  json = { encode = function(t) return t end, decode = function(t) return t end },
  call = function(name)
    if name == "session.list" then return { sessions = { { session_id = "s" } } } end
    if name == "server.status" then return { listeners = { { primary = true, endpoint = "fixture" } } } end
    assert(name == "session.list_blocks")
    return { blocks = {
      { block_id = "agent", creator_name = "com.superlogical.terminal" },
      { block_id = "inbox", creator_name = "thehumanworks.agents" },
    } }
  end,
  block = { call = function(_, method, args)
    if method == "program_status" then
      if replace_after then
        replace_after = replace_after - 1
        if replace_after == 0 then root.owner.pid, replace_after = 12, nil end
      end
      return { records = { root, child } }
    end
    assert(method == "input" and args.block_id == "agent")
    inputs[#inputs + 1] = args.parts[1].paste
    if fail_input then return nil, "timeout" end
    return {}
  end },
  exec = { start = function() return {} end },
}
local env = setmetatable({
  rex = api, require = function(name) return assert(modules[name]) end,
  os = { time = function() return 100 end, getenv = function() return "." end, rename = function() return true end },
  io = { open = function()
    return { read = function() return {messages = messages} end, close = function() end,
      write = function(_, t) messages = t.messages; return true end }
  end },
}, { __index = _G })
assert(loadfile("plugins/agents.lua", "t", env))().setup{bridge = "control"}
local function refuse(expected, fn, ...)
  local ok, err = pcall(fn, ...)
  assert(not ok and tostring(err):find(expected, 1, true), tostring(err))
end
local function snapshot(force) return actions.agents_snapshot(user, { force = force }).machines[1].agents[1] end
local function send(args) return actions.agents_user(user, { op = "send", payload = args }) end

-- A cached question is stale by the time a reply is pressed.
assert(snapshot().question_id == "q1")
question = "q2"
refuse("question changed", send, { to = "agent", pid = 10, question_id = "q1", text = "obsolete" })
assert(#messages == 0 and #inputs == 0)
assert(snapshot(true).question_id == "q2")
assert(snapshot().background_blocked)
local before = scans
snapshot()
assert(scans == before)
assert(send{to = "agent", pid = 10, question_id = "q2", text = "latest"}.status == "delivered")
assert(#inputs == 1 and inputs[1]:find("latest"))

-- The same pane starts a new process while delivery is queued.
root.state = "working"
local request = send{to = "agent", pid = 10, text = "old process"}
assert(snapshot(true).waiting == 1)
root.owner.pid, root.state = 11, "idle"
assert(snapshot(true).waiting == 0 and actions.agents_list(agent, {})[1].waiting == 0)
assert(actions.agents_inbox(agent) == "No messages")
refuse("no message", actions.agents_send, agent, { reply_to = request.id, text = "wrong process" })
assert(send{to = "agent", pid = 11, text = "new process"}.status == "delivered")
assert(#inputs == 2 and not inputs[2]:find("old process"))
local pending = actions.agents_send(agent, { to = "user", text = "Old agent?" })
replace_after = 2 -- PID changes after discovery but before the delivery lookup.
refuse("pane changed", send, { reply_to = pending.id, text = "late answer" })
assert(messages[#messages].id == pending.id and not messages[#messages].read)
fail_input = true
local result = send{to = "agent", pid = 12, question_id = "q2", text = "time-sensitive answer"}
assert(result.status:find("uncertain") and actions.agents_inbox(agent) == "No messages")
refuse("only the user", actions.agents_user, agent, { op = "send" })
refuse("dashboard", actions.agents_bridge, {}, { op = "send" })
refuse("dashboard", actions.agents_bridge, {}, { op = "send", payload = {} })
print("backend passed")
