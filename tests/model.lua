package.path = "lib/?.lua;" .. package.path
local model = require("agents_model")
local now = 100
os.time = function() return now end
local function agent(id, state)
  return { id = id, app = "codex", session = "test", pid = 42, block_id = id, state = state }
end
local a, b, c = agent("A", "working"), agent("B", "working"), agent("C", "working")
a.repo, a.branch, a.worktree = "payments", "fix/qa", "testing"
b.waiting = 1 -- queued for an agent, never a request for the user
c.task = "Review branch"
local machine = { agents = { a, b, c }, messages = {} }
local s = { visible = true, machines = { machine } }
local data = model.build(s)
assert(data.need == 0 and data.working == 3 and #data.inbox == 0 and not data.away)

s.visible = false
a.state, b.state, c.state = "done", "failed", "blocked"
data = model.build(s)
assert(data.need == 2 and data.waiting == 2 and #data.inbox == 2)
assert(data.list[3].unseen and not data.away)
now, s.visible = now + 310, true
data = model.build(s)
assert(data.away == "While away · 1 finished, 1 failed, 1 blocked", data.away)
model.seen(data.list[3])
now = now + 61
data = model.build(s)
assert(not data.list[3].unseen and not data.away)

a.question_id, a.question = "v1", "Ship it?"
data = model.build(s)
assert(data.hints == 1 and data.need == 2 and data.waiting == 2)
assert(data.inbox[3].hint)
model.dismiss(data.inbox[3])
assert(model.build(s).hints == 0)
a.question_id = "v2"
assert(model.build(s).hints == 1)

local request = { thread = "t", id = "q", from = "A", to = "user", text = "Can we deploy?", sent = 1 }
machine.messages = { request,
  { thread = "other", id = "x", from = "B", to = "A", text = "Run integration", sent = 2 },
  { thread = "other", id = "y", from = "A", to = "B", text = "Passed", sent = 3 } }
data = model.build(s)
assert(data.list[1].pending == data.inbox[1] and data.hints == 0)
assert(#model.filter(data.inbox, 2, "") == 3)
assert(#model.filter(data.inbox, 3, "") == 1)
assert(#model.filter(data.inbox, 4, "integration") == 1)
assert(#model.filter(data.list, 1, "Testing PAYMENTS fix/qa") == 1)
assert(#model.filter(data.inbox, 1, "testing deploy") == 1)
assert(#model.filter(data.list, 1, "testing review") == 0)

-- Channel members share one row, even before the first post. It never asks
-- for the user's attention, and stays in Agent activity after they post.
a.channels, b.channels = { "qa" }, { "qa", "refunds" }
machine.messages[4] = { thread = "#qa", channel = "qa", id = "p", from = "A", from_agent = a, to = "#qa", text = "Tests pass", sent = 4 }
data = model.build(s)
local qa, empty = model.filter(data.inbox, 4, "#qa")[1], model.filter(data.inbox, 4, "#refunds")[1]
assert(qa.title == "#qa" and qa.preview:find("Tests pass") and #qa.members == 2 and not qa.need)
assert(empty.preview == "No posts yet" and #empty.members == 1 and not empty.last)
assert(#model.filter(data.list, 1, "#refunds") == 1)
machine.messages[5] = { thread = "#qa", channel = "qa", id = "r", from = "user", to = "#qa", text = "Ship", sent = 5 }
machine.messages[6] = { thread = "#old", channel = "old", id = "s", from = "gone", to = "#old", to_agent = b, text = "Bye", sent = 6 }
data = model.build(s)
assert(#model.filter(data.inbox, 3, "#qa") == 1 and #model.filter(data.inbox, 4, "#qa") == 1)
local old = model.filter(data.inbox, 4, "#old")[1]
assert(#old.members == 0 and model.who(old.last, "to"):find("only"))
a.channels, b.channels = nil, nil
for i = 6, 4, -1 do machine.messages[i] = nil end

-- Archived conversations are only in their own view until a new message.
machine.messages[2].archived, machine.messages[3].archived = true, true
data = model.build(s)
assert(#model.filter(data.inbox, 1, "integration") == 0 and #model.filter(data.inbox, 4, "integration") == 0)
assert(#model.filter(data.inbox, 5, "") == 1 and model.filter(data.inbox, 5, "integration")[1].thread == "other")
machine.messages[4] = { thread = "other", id = "z", from = "B", to = "A", text = "Again", sent = 9 }
data = model.build(s)
assert(#model.filter(data.inbox, 5, "") == 0 and #model.filter(data.inbox, 4, "integration") == 1)
machine.messages[4], machine.messages[2].archived, machine.messages[3].archived = nil, nil, nil

-- Two servers can have identical block, PID and message IDs.
s.machines[2] = { host = "builder", agents = { a }, messages = { request }, readonly = true }
data = model.build(s)
assert(data.inbox[1].key ~= data.inbox[2].key and data.list[1].key ~= data.list[2].key)
assert(model.filter(data.inbox, 2, "builder")[1].machine.readonly)
s.machines[2].problem, s.machines[2].stale = "offline", true
assert(model.build(s).hosts[1]:find("offline"))
-- Older machines expose scraped terminal prompts without a hook. They must
-- remain navigable but cannot offer a permission action.
c.choice = { text = "Old prompt", options = { "Yes", "No" } }
data = model.build(s)
assert(not model.filter(data.list, 1, "review branch")[1].agent.choice)
print("Dashboard model passed")
