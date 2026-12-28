-- Simulate time and CLI completion independently. A slow host never blocks
-- collection from another one, even when both use the same pane IDs.
local old_rex = rex
local remote = dofile("lib/agents_remote.lua")
local settings = { remotes = { "west", "east", "west", "" } }
local now, writes, starts, jobs = 0, 0, 0, {}
local function snapshot(text)
  return { ok = true, stdout = { agents = { { id = "pane" } }, messages = { { text = text } } } }
end
local function identity(x) return x end
local write_result = { ok = true, stdout = { status = "sent" } }
local request = { op = "send", payload = "private message" }
local function check(argv, opts)
  assert(argv[1] == "rex" and argv[2] == "-S" and argv[3])
  assert(not table.concat(argv, " "):find(request.payload, 1, true))
  assert(opts.timeout > 0 and opts.env.REX_BLOCK == false)
  return argv[3]
end
local function start(argv, opts)
  local host = check(argv, opts)
  assert(opts.detach and opts.stdin.op == "snapshot")
  assert(not jobs[host], "a read is already in progress")
  starts = starts + 1
  local job = {}
  function job:running() return self.output == nil end
  function job:wait()
    assert(self.output, "collector attempted to block")
    jobs[host] = nil
    return self.output
  end
  jobs[host] = job
  return job
end
local function exec(_, argv, opts)
  assert(check(argv, opts) == "west" and opts.stdin == request)
  writes = writes + 1
  return write_result
end
rex = {
  time = { monotonic = function() return now end },
  json = { encode = identity, decode = identity },
  exec = setmetatable({ start = start }, { __call = exec }),
}

assert(#remote.collect({}) == 0 and starts == 0)
local first = remote.collect(settings)
assert(#first == 2 and first[1].stale and first[1].problem and starts == 2)
assert(not remote.call(settings, "west", request))
assert(not remote.call(settings, "unknown", request))
jobs.west.output = snapshot("before")
local ready = remote.collect(settings)
assert(ready[1].messages[1].text == "before" and not ready[1].stale and ready[2].stale)
assert(starts == 2 and writes == 0)
now = 11
remote.collect(settings)
assert(starts == 3 and jobs.west)
assert(remote.call(settings, "west", request).status == "sent")
jobs.west.output = snapshot("read started before send")
jobs.east.output = { ok = false, stderr = "offline" }
local refreshing = remote.collect(settings)
assert(refreshing[1].stale and refreshing[1].messages[1].text == "before")
assert(refreshing[2].stale and refreshing[2].problem == "offline")
assert(not remote.call(settings, "west", request) and writes == 1)
jobs.west.output = snapshot("after")
local after = remote.collect(settings)
assert(not after[1].stale and after[1].messages[1].text == "after")
write_result = { timed_out = true }
local result, err = remote.call(settings, "west", request)
assert(not result and err:find("before retrying"))
remote.collect(settings)
jobs.west.output = { ok = true, stdout = {} }
local stale = remote.collect(settings)
assert(stale[1].stale and stale[1].messages[1].text == "after")
assert(not remote.call(settings, "west", request) and writes == 2)
remote.collect(settings, true)
assert(jobs.west and jobs.east)
jobs.west.output, jobs.east.output = snapshot("recovered"), snapshot("east")
jobs.east.output.stdout.readonly = true
local recovered = remote.collect(settings)
assert(not recovered[1].stale and recovered[2].messages[1].text == "east")
assert(recovered[2].readonly and not remote.call(settings, "east", request))
now = now + 600
assert(remote.collect(settings)[1].stale and not remote.call(settings, "west", request))
assert(writes == 2)
rex = old_rex
print("remote snapshots and delivery passed")
