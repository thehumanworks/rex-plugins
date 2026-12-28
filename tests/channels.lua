-- Several synthetic agents share one message store. The live test covers real
-- terminals. This one injects failures and process changes between Rex calls.
local actions, inputs, panes, store, broken, archived = {}, {}, {}, {}, {}, {}
local full = false
local starts, now = 0, 100
local function pane(id, app, session)
  panes[#panes + 1] = { id = id, app = app, session = session, pid = 10 + #panes, state = "idle" }
  return panes[#panes], { session_id = session, block_id = id }
end
local a, A = pane("aaaaaa", "codex", "one")
local b, B = pane("bbbbbb", "claude-code", "two")
local c, C = pane("cccccc", "codex", "three")
local d, D = pane("dddddd", "pi", "one")
local USER = { session_id = "one", block_id = "inbox" }

local function empty() end
local modules = {
  agents_context = { enrich = empty }, agents_choices = { inspect = empty },
  agents_notifications = { notify = empty, visible = empty, is_visible = empty },
  agents_remote = { collect = function() return {} end },
  agents_spawn = dofile("lib/agents_spawn.lua"),
}
local function copy(t)
  if type(t) ~= "table" then return t end
  local out = {}
  for k, v in pairs(t) do out[k] = copy(v) end
  return out
end
local api = {
  time = { monotonic = function() return 10 end },
  action = function(x) actions[x.name] = x.run end,
  bind = empty, plugin = empty,
  json = { encode = copy, decode = copy },
  call = function(name, args)
    if name == "server.status" then return { listeners = { { primary = true, endpoint = "fixture" } } } end
    if name == "session.list" then
      return { sessions = { { session_id = "one" }, { session_id = "two" }, { session_id = "three" } } }
    end
    local blocks = { args.session_id == "one" and { block_id = "inbox", creator_name = "thehumanworks.agents" } or nil }
    for _, p in ipairs(panes) do
      if p.session == args.session_id then
        blocks[#blocks + 1] = { block_id = p.id, creator_name = "com.superlogical.terminal" }
      end
    end
    return { blocks = blocks }
  end,
  block = { call = function(_, method, args)
    for _, p in ipairs(panes) do
      if p.id == args.block_id then
        if method == "program_status" then
          return { records = { { app = p.app, state = p.state, owner = { pid = p.pid } } } }
        end
        if broken[p.id] then return nil, "timeout" end
        inputs[#inputs + 1] = { to = p.id, text = args.parts[1].paste }
        return {}
      end
    end
  end },
  exec = { start = function() starts = starts + 1; return {} end },
}
local env = setmetatable({
  rex = api, require = function(name) return assert(modules[name]) end,
  os = { time = function() return now end, date = os.date, getenv = function() return "." end, rename = function() return true end },
  io = { open = function(path)
    if path:find("archive.jsonl", 1, true) then
      return { close = function() return true end, write = function(_, t)
        if full then return nil, "disk full" end
        archived[#archived + 1] = t
        return true
      end }
    end
    return { read = function() return store end, close = empty, write = function(_, t) store = t; return true end }
  end },
}, { __index = _G })
assert(loadfile("plugins/agents.lua", "t", env))()

local function refuse(expected, name, ctx, args)
  local before = #(store.messages or {})
  local ok, err = pcall(actions[name], ctx, args)
  assert(not ok and tostring(err):find(expected, 1, true), tostring(err))
  assert(#(store.messages or {}) == before, "a refused message was saved")
end
local function send(ctx, args) return actions.agents_send(ctx, args) end
local function post(ctx, text, to) return send(ctx, { channel = "refunds", to = to, text = text }) end
local function user(args) return actions.agents_user(USER, { op = "send", payload = args }) end
local function woken()
  local out = {}
  for i, x in ipairs(inputs) do out[i] = x.to end
  local first = inputs[1] and inputs[1].text
  inputs = {}
  return table.concat(out, " "), first
end

-- Before anyone joins, every agent can reach every other.
assert(send(D, { to = "claude", text = "hello" }).status == "delivered")
local earlier = store.messages[1].id
assert(woken() == "bbbbbb")
refuse("aren't in #refunds", "agents_send", A, { channel = "refunds", text = "x" })
refuse("aren't in #refunds", "agents_read", A, { channel = "refunds" })
refuse("channel name", "agents_join", A, { channel = "two words" })

assert(#actions.agents_join(A, { channel = "#Refunds" }).others == 0)
assert(post(A, "Plan in /tmp/plan.md").status:find("No other agent"))
local joined = actions.agents_join(B, { channel = "refunds" })
assert(#joined.others == 1 and joined.posts == 1)
actions.agents_join(C, { channel = "refunds" })
actions.agents_join(C, { channel = "refunds" })
assert(#store.members == 3, "joining twice must not add a second entry")
assert(actions.agents_read(B, { channel = "refunds" }):find("plan.md"))
assert(woken() == "", "history must not wake a new member")

-- A post wakes every other member. A named one wakes only that member, but
-- everyone in the channel can read it.
assert(post(A, "API changed").status == "delivered")
local who, text = woken()
assert(who == "bbbbbb cccccc" and text:find("every member of channel #refunds"))
local named = post(B, "Please check the tests", "cccccc")
assert(named.status == "delivered" and #named.agents == 1)
who, text = woken()
assert(who == "cccccc" and text:find("you alone in channel #refunds"))
-- Codex can't rely on its environment, so its commands name its pane.
assert(text:find("REX_BLOCK=cccccc rex do agents_send channel=refunds", 1, true))
assert(actions.agents_read(A, { channel = "refunds" }):find("check the tests"))
assert(send(B, { to = "aaaaaa", text = "direct" }).status == "delivered")
assert(woken() == "aaaaaa")
send(A, { to = "bbbbbb", text = "direct" })
assert(not select(2, woken()):find("REX_BLOCK", 1, true))
refuse("several agents match codex", "agents_send", B, { channel = "refunds", to = "codex", text = "x" })
refuse("in #refunds", "agents_send", A, { channel = "refunds", to = "pi", text = "x" })
refuse("without a channel", "agents_send", A, { channel = "refunds", to = "user", text = "x" })
refuse("not both", "agents_send", A, { channel = "refunds", reply_to = earlier, text = "x" })

-- An outsider can't start a conversation, whether or not it has a channel. An
-- existing conversation goes on, and the user always gets through.
refuse("takes new messages only", "agents_send", D, { to = "claude", text = "x" })
actions.agents_join(D, { channel = "docs" })
refuse("takes new messages only", "agents_send", D, { to = "claude", text = "x" })
refuse("aren't in #refunds", "agents_send", D, { channel = "refunds", text = "x" })
assert(send(B, { reply_to = earlier, text = "hello back" }).status == "delivered")
assert(send(D, { reply_to = store.messages[#store.messages].id, text = "thanks" }).status == "delivered")
assert(woken() == "dddddd bbbbbb")
assert(user{ to = "bbbbbb", pid = b.pid, text = "from the user" }.status == "delivered")
assert(woken() == "bbbbbb")
assert(#store.members == 4)

-- An app name means the agent you share a channel with, not a stranger.
actions.agents_leave(C, { channel = "refunds" })
assert(send(B, { to = "codex", text = "you" }).status == "delivered")
assert(woken() == "aaaaaa")
actions.agents_join(C, { channel = "refunds" })

-- Busy members get everything in one prompt later. Reading first clears it.
b.state, c.state = "working", "working"
assert(post(A, "first").status:find("0 of 2"))
post(A, "second")
assert(woken() == "" and starts == 2, "one watcher for each busy member")
actions.agents_read(C, { channel = "refunds" })
b.state, c.state = "idle", "idle"
assert(actions.agents_deliver({}, B) == "delivered" and actions.agents_deliver({}, C) == "delivered")
who, text = woken()
assert(who == "bbbbbb" and text:find("first") and text:find("second"))
assert(select(2, text:gsub("To answer every member", "")) == 1)

-- One failed pane doesn't stop the others, and only that one is tried again.
broken.bbbbbb = true
assert(post(A, "retry me").status:find("1 of 2"))
assert(woken() == "cccccc")
broken.bbbbbb = nil
assert(actions.agents_deliver({}, B) == "delivered" and actions.agents_deliver({}, C) == "delivered")
assert(woken() == "bbbbbb")

-- Leaving drops waiting posts.
c.state = "working"
post(A, "too late")
actions.agents_leave(C, { channel = "refunds" })
c.state = "idle"
assert(actions.agents_inbox(C) == "No messages")
woken()

-- Agents stop after 20 posts in a row until the user posts.
local refused
for _ = 1, 25 do
  local ok, err = pcall(post, A, "again")
  if not ok then refused = err break end
end
assert(refused and refused:find("20 posts in a row"), tostring(refused))
local count = 0
for _, m in ipairs(store.messages) do if m.channel == "refunds" then count = count + 1 end end
assert(count == 20, count)
woken()
assert(user{ channel = "refunds", text = "Carry on" }.status == "delivered")
who, text = woken()
assert(who == "aaaaaa bbbbbb" and text:find("Message from the user, sent to channel #refunds", 1, true))
assert(post(A, "Carrying on").status == "delivered")
assert(woken() == "bbbbbb")
local reply = store.messages[#store.messages].id
send(B, { reply_to = reply, text = "Reply" })
assert(store.messages[#store.messages].channel == "refunds" and woken() == "aaaaaa")

-- A new process in the same pane isn't a member and gets none of its posts.
b.state = "working"
post(A, "for the old process")
b.pid, b.state = 99, "idle"
assert(actions.agents_inbox(B) == "No messages")
refuse("aren't in #refunds", "agents_send", B, { channel = "refunds", text = "x" })
assert(post(A, "Anyone?").status:find("No other agent"))

local rows = actions.agents_snapshot(USER, { force = true }).machines[1].agents
assert(rows[1].channels[1] == "refunds" and rows[2].channels[1] == "docs")
assert(not rows[3].channels and not rows[4].channels)
local limited = actions.agents_read(A, { channel = "refunds", limit = 2 })
assert(limited:find("Newest 2 of", 1, true) and limited:find("Anyone?", 1, true) and not limited:find("Carrying on", 1, true))

-- The user archives conversations. Nothing archived is ever deleted. It moves
-- to its own file when it would have expired.
local day = 24 * 3600
store = {}
local function archive(threads, restore)
  return actions.agents_user(USER, { op = "archive", payload = { threads = threads, restore = restore } }).count
end
local function texts(list)
  local out = {}
  for i, m in ipairs(list or store.messages) do out[i] = m.text .. (m.archived and "*" or "") end
  return table.concat(out, " ")
end
local ask = send(A, { to = "user", text = "ask" }).id
assert(archive{ { thread = ask, last = ask } } == 0, "an unanswered question was archived")
local answer = user{ reply_to = ask, text = "yes" }.id
assert(archive{ { thread = ask, last = ask } } == 0, "archived a conversation the user hasn't seen")
assert(archive{ { thread = ask, last = answer }, { thread = ask, last = answer }, { thread = "none", last = "x" } } == 1)
assert(texts() == "ask* yes*")
refuse("only the user", "agents_user", A, { op = "archive", payload = { threads = {} } })
refuse("Invalid", "agents_user", USER, { op = "archive", payload = {} })
local other = send(D, { to = "user", text = "other" }).id
actions.agents_user(USER, { op = "done", payload = { thread = other, expected = other } })
-- A reply brings the conversation back, and the agent can still give one.
now = now + 28 * day
local late = send(A, { reply_to = answer, text = "late" }).id
actions.agents_user(USER, { op = "done", payload = { thread = ask, expected = late } })
assert(texts() == "ask* yes* other late", texts())
now = now + 3 * day
full = true
refuse("disk full", "agents_send", D, { to = "user", text = "not lost" })
assert(texts() == "ask* yes* other late", "messages left before they were archived")
full, archived = false, {}
send(D, { to = "user", text = "later" })
assert(texts() == "late later" and texts(archived) == "ask* yes*", texts() .. "/" .. texts(archived))
-- The late reply belongs to an archived conversation, so it isn't lost either.
-- Restoring doesn't change that.
assert(archive{ { thread = ask, last = late } } == 1 and texts() == "late* later")
assert(archive({ { thread = ask, last = late } }, true) == 1 and texts() == "late later")
now = now + 31 * day
send(D, { to = "user", text = "end" })
assert(texts() == "later end" and texts(archived) == "ask* yes* late", texts(archived))

-- A busy week can't stop the Inbox. An unanswered question is always in it.
store.messages = { { id = "q", thread = "q", from = "aaaaaa", to = "user", text = "old question", sent = now } }
for i = 1, 3000 do
  store.messages[i + 1] = { id = "m" .. i, thread = "m" .. i, from = "aaaaaa", to = "bbbbbb", text = ("x"):rep(500), sent = now, read = true }
end
local seen = actions.agents_snapshot(USER, { force = true }).machines[1].messages
assert(#seen < 500 and seen[1].id == "q" and seen[2].id ~= "m1" and seen[#seen].id == "m3000")

-- Expired posts don't count toward a channel's limit.
store = {}
actions.agents_join(A, { channel = "refunds" })
local last
for _ = 1, 20 do last = post(A, "old").id end
assert(archive{ { thread = "#refunds", last = last } } == 1)
assert(not pcall(post, A, "too many"))
now = now + 31 * day
assert(post(A, "new week").status and actions.agents_join(D, { channel = "refunds" }).posts == 1)
assert(#store.messages == 1)
print("channels passed")
