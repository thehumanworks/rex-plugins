-- rex-plugins: agents
-- Read each configured Rex server independently. Keep the last good snapshot
-- visible (but read-only) if the connection fails.
local M, cache = {}, {}
local REFRESH, RETRY = 10, 30

local function hosts(settings)
  local names, seen = {}, {}
  if type(settings.remotes) ~= "table" then return names end
  for _, host in ipairs(settings.remotes or {}) do
    if type(host) == "string" and host:find("%S") and not host:find("%c") and not seen[host] then
      names[#names + 1], seen[host] = host, true
    end
  end
  return names
end

-- -S deliberately targets a single server. Do not inherit the pane or client
-- of the local terminal. Messages and prompts travel on stdin, never in argv.
local function command(host, request)
  return {
    "rex", "-S", host, "--autostart=false", "--timeout", "5s", "do", "agents_bridge", "--args", "-", "--json",
  }, {
    stdin = rex.json.encode(request), timeout = 7,
    env = {
      PATH = (os.getenv("HOME") or "") .. "/.local/bin:" .. (os.getenv("PATH") or ""),
      REX_BLOCK = false, REX_CLIENT = false, REX_SERVER = false,
    },
  }
end

local function decode(result, err)
  if not result then return nil, err or "Could not run Rex" end
  if result.timed_out then return nil, "Connection timed out" end
  if not result.ok then return nil, result.stderr:match("[^%c]+") or "Rex command failed" end
  local data = rex.json.decode(result.stdout)
  if type(data) ~= "table" then return nil, "Unexpected reply from agents_bridge" end
  return data
end

local function update(entry, data, problem, now)
  if data and type(data.agents) == "table" and type(data.messages) == "table" then
    entry.agents, entry.messages = data.agents, data.messages
    entry.readonly, entry.apps, entry.setup = data.readonly == true, data.apps, data.setup
    entry.problem, entry.next = nil, now + REFRESH
  else
    entry.problem, entry.next = problem or "Invalid agent snapshot", now + RETRY
  end
end

local function poll(host, entry, now, force)
  if entry.busy then return end
  entry.busy = true
  if entry.read and not entry.read:running() then
    local data, problem = decode(entry.read:wait())
    entry.read = nil
    if not entry.invalid then update(entry, data, problem, entry.started) end
  end
  -- The dashboard may have been closed for hours while a read completed.
  if not entry.problem and now > entry.next + REFRESH then entry.problem = "Refreshing…" end
  if not entry.read and (force or now >= entry.next) then
    local argv, opts = command(host, { op = "snapshot", payload = "{}" })
    -- A handle must outlive this action. Its process has a hard timeout.
    opts.detach = true
    entry.invalid, entry.started = false, now
    local handle, err = rex.exec.start(argv, opts)
    if handle then entry.read = handle else update(entry, nil, err, now) end
  end
  entry.busy = nil
end

function M.collect(settings, force)
  local out, now = {}, rex.time.monotonic()
  for _, host in ipairs(hosts(settings)) do
    local entry = cache[host] or { agents = {}, messages = {}, next = 0, problem = "Connecting…" }
    cache[host] = entry
    poll(host, entry, now, force)
    out[#out + 1] = {
      host = host, agents = entry.agents, messages = entry.messages, apps = entry.apps, setup = entry.setup,
      stale = entry.problem ~= nil, problem = entry.problem, readonly = entry.readonly,
    }
  end
  return out
end

function M.call(settings, host, request)
  for _, name in ipairs(hosts(settings)) do
    if name == host then
      local entry = cache[host]
      if not entry or entry.busy or entry.problem or rex.time.monotonic() > entry.next + REFRESH then
        return nil, "Wait for a fresh snapshot from " .. host
      end
      if entry.readonly then return nil, host .. " is read-only" end
      -- A lost response does not tell us whether a write happened. Never
      -- replay it, or let an older in-flight read overwrite its result.
      entry.busy, entry.problem = true, "Waiting for reply…"
      local data, err = decode(rex.exec(command(host, request)))
      entry.busy = nil
      entry.invalid, entry.next, entry.problem = true, 0, "Refreshing…"
      if not data then return nil, err .. ". Check " .. host .. " before retrying." end
      return data
    end
  end
  return nil, "Unknown remote Rex server"
end

return M
