-- Exercise the real registry with a controlled clock. No terminal input
-- method is available to consume a decision on behalf of the hook.
local now = 0
rex = { time = { monotonic = function() return now end } }
local choices = dofile("lib/agents_choices.lua")
local a = { app = "claude", block_id = "pane", session_id = "session", pid = 42 }
local other = { app = "claude", block_id = "second", session_id = "session", pid = 42 }
for _, row in ipairs({ a, other }) do
  row.state, row.kind, row.updated_at = "blocked", "permission", "stamp"
end
local function id(n) return ("%032x"):format(n) end
local function hook(op, request, row, kind)
  return choices.hook(row or a, {
    op = op, request = request, text = "Same command", count = 2, kind = kind or "permission",
  })
end

-- Two clients can see the same decision. Only the first answer applies.
assert(not choices.inspect(a))
assert(hook("open", id(1)).waiting)
assert(choices.inspect(a).request == id(1))
assert(hook("open", id(2)).closed)
assert(hook("poll", id(2)).closed and hook("poll", id(1), other).closed)
assert(not choices.answer(a, id(2), 1))
assert(not choices.answer(other, id(1), 1))
assert(not choices.answer(a, id(1), 3) and not choices.answer(a, id(1), 1.5))
assert(choices.answer(a, id(1), 2))
assert(not choices.answer(a, id(1), 1))
assert(not choices.inspect(a))
local result = hook("poll", id(1))
assert(result.n == 2 and result.request == id(1))
assert(hook("poll", id(1)).closed)
assert(hook("open", id(1)).closed, "duplicate open revived consumed request")

-- Terminal-side cancellation must revoke even an already queued answer.
assert(hook("open", id(3)).waiting)
assert(not choices.answer(a, id(1), 1)) -- identical command, new invocation
assert(hook("cancel", id(1)).closed and choices.inspect(a).request == id(3))
assert(choices.answer(a, id(3), 1))
assert(hook("cancel", id(3)).closed)
assert(hook("poll", id(3)).closed and hook("open", id(3)).closed)
assert(hook("cancel", id(4)).closed and hook("open", id(4)).closed)

-- A process, session, or pane change must not transfer a decision.
assert(hook("open", id(5)).waiting)
assert(choices.answer(a, id(5), 1))
a.session_id = "moved"
assert(hook("poll", id(5)).closed)
a.pid = 43
assert(not choices.inspect(a) and not choices.answer(a, id(5), 1))
assert(hook("open", id(6)).waiting)
a.pid = 42
assert(hook("poll", id(6)).closed)
a.pid = 43
assert(not choices.inspect(a))
assert(hook("open", id(8)).waiting)
assert(hook("open", id(7), other).waiting)
assert(choices.answer(other, id(7), 2))
assert(hook("poll", id(7), other).n == 2)
local invalid = { app = "claude", block_id = "pane", session_id = "session", pid = 0 }
assert(hook("open", id(80), invalid).closed)
assert(choices.inspect(a).request == id(8))

-- Five seconds without a poll ends the lease, even after an approval.
assert(choices.answer(a, id(8), 1))
now = 5
assert(hook("poll", id(8)).closed and not choices.answer(a, id(8), 1))
assert(hook("open", id(8)).closed)
assert(hook("open", id(9)).waiting)
for i = 1, 284 do now = now + 1; assert(hook("poll", id(9)).waiting) end
now = now + 1
assert(not choices.answer(a, id(9), 1) and hook("poll", id(9)).closed)

-- The native dialog can finish while the PermissionRequest hook survives.
-- Even a queued answer dies on the next poll. Cached views are read-only.
for i, change in ipairs({
  { "state", "idle" }, { "state", "done" }, { "state", "working" },
  { "updated_at", "new-prompt" }, { "kind", "question" },
}) do
  local key, value = table.unpack(change)
  local old, request = a[key], id(10 + i)
  assert(hook("open", request).waiting)
  a[key] = value
  assert(not choices.inspect(a) and not choices.answer(a, request, 1))
  a[key] = old
  assert(choices.inspect(a) and choices.answer(a, request, 1))
  a[key] = value
  assert(hook("poll", request).closed)
  a[key] = old
  assert(hook("poll", request).closed)
end

-- An open can precede Rex's blocked status. Only a live poll can bind.
a.state = "working"
assert(hook("open", id(20), a, "question").waiting)
now = now + 1
assert(hook("poll", id(20)).waiting)
a.state, a.kind = "blocked", "question"
assert(not choices.inspect(a) and not choices.answer(a, id(20), 1))
assert(hook("poll", id(20)).waiting)
assert(choices.inspect(a).kind == "question" and choices.answer(a, id(20), 2))
assert(hook("poll", id(20)).n == 2)
assert(hook("open", id(21)).closed) -- permission cannot bind to question
a.state, a.kind = "working", "permission"
assert(hook("open", id(22)).waiting)
now = now + 3
a.state = "blocked"
assert(hook("poll", id(22)).closed)

-- A new dialog can open before the old hook's next poll.
assert(hook("open", id(23)).waiting and choices.answer(a, id(23), 1))
a.updated_at = "next"
assert(hook("open", id(24)).waiting)
assert(hook("poll", id(23)).closed)
assert(choices.inspect(a).request == id(24))
assert(choices.answer(a, id(24), 2) and hook("poll", id(24)).n == 2)
a.updated_at = nil
assert(hook("open", id(25)).closed)
a.updated_at = "last"
assert(choices.hook(a, { op = "open", request = id(26), kind = "permission", count = 3, text = "bad" }).closed)
print("Permission request lifecycle passed")
