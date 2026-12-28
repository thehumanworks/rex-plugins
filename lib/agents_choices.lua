-- rex-plugins: agents
-- Only the waiting PermissionRequest hook can apply a decision. No terminal
-- reads, terminal input, reusable approvals or files containing tool arguments.
local M, pending, seen = {}, {}, {}
local LEASE, LIFETIME, STARTUP = 5, 285, 3
local next_sweep = 0

local function expired(p, now)
  return now >= p.deadline or now - p.last >= LEASE or (not p.stamp and now >= p.bind_by)
end

local function active(block, now)
  -- Also discard arguments from panes that closed without cancelling.
  if now >= next_sweep then
    for b, p in pairs(pending) do if expired(p, now) then pending[b] = nil end end
    for id, deadline in pairs(seen) do if now >= deadline then seen[id] = nil end end
    next_sweep = now + 1
  end
  local p = pending[block]
  if p and expired(p, now) then pending[block] = nil; return end
  return p
end

local function owner(p, a)
  return a.app == "claude" and p.pid == a.pid and p.session == a.session_id
end

local function matches(p, a)
  return p.stamp and owner(p, a) and a.state == "blocked"
    and a.kind == p.kind and a.updated_at == p.stamp
end

-- Register one prompt per pane. A PermissionRequest can arrive before Rex
-- reports blocked. Only live hook calls can bind it, never a cached snapshot.
function M.hook(a, args)
  local id = args.request
  if not a or a.app ~= "claude" or type(a.pid) ~= "number" or a.pid <= 0 or not a.block_id
      or not a.session_id or type(id) ~= "string" or #id ~= 32 or not id:match("^%x+$") then
    return { closed = true }
  end
  local block, now = a.block_id, rex.time.monotonic()
  local p = active(block, now)
  if args.op == "cancel" then
    -- Cancellation can race the initial open. Remember only the opaque ID.
    seen[id] = now + LIFETIME
    if p and p.id == id then pending[block] = nil end
    return { closed = true }
  elseif args.op == "open" then
    if seen[id] or (p and owner(p, a) and (not p.stamp or matches(p, a)))
        or type(args.text) ~= "string" or #args.text > 16384 or args.text == ""
        or type(args.count) ~= "number" or args.count % 1 ~= 0 or args.count < 2 or args.count > 4
        or (args.kind ~= "question" and (args.kind ~= "permission" or args.count ~= 2)) then
      return { closed = true }
    end
    seen[id] = now + LIFETIME
    p = { id = id, pid = a.pid, session = a.session_id, text = args.text,
      kind = args.kind, count = args.count, deadline = now + LIFETIME, bind_by = now + STARTUP, last = now }
    pending[block] = p
  elseif args.op ~= "poll" or not p or p.id ~= id then
    return { closed = true }
  end
  if not p.stamp and owner(p, a) then
    if a.state ~= "blocked" then return { waiting = true } end
    if a.updated_at ~= "" then p.stamp = a.updated_at end
  end
  -- Claude may leave the hook running after a local decision. Check the
  -- original blocked status again immediately before releasing the answer.
  if not matches(p, a) then
    pending[block] = nil
    return { closed = true }
  end
  if p.answer then
    pending[block] = nil
    return { request = id, n = p.answer }
  end
  p.last = now
  return { waiting = true }
end

function M.inspect(a)
  local p = active(a.block_id, rex.time.monotonic())
  if not p or not matches(p, a) or p.answer then return end
  return { request = p.id, text = p.text, count = p.count, kind = p.kind }
end

function M.answer(a, request, n)
  local p = active(a.block_id, rex.time.monotonic())
  if not p or not matches(p, a) or p.id ~= request or p.answer then
    return nil, "Request changed or expired. Nothing sent."
  end
  if type(n) ~= "number" or n % 1 ~= 0 or n < 1 or n > p.count then return nil, "Invalid choice" end
  p.answer, p.text = n, nil
  return true
end

return M
