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
