-- rex-plugins: agents
-- Optional, local context for the two human-facing panes. A transcript is only
-- a hint about the work. It never establishes an address or a permission.
local M = {}
local terminal = "com.superlogical.terminal"
local home = os.getenv("HOME") or rex.fs.home_dir()
local claude = os.getenv("CLAUDE_CONFIG_DIR") or home .. "/.claude"
local codex = os.getenv("CODEX_HOME") or home .. "/.codex"
local MB = 1024 * 1024

local function decode(s)
  local ok, t = pcall(rex.json.decode, s)
  if ok and type(t) == "table" then return t end
end

local function clean(s)
  if type(s) ~= "string" then return end
  s = s:gsub("[^\t\n\032-\126\128-\255]", ""):gsub("^%s+", "")
  if s:match("%s$") then s = s:sub(1, #s - #s:reverse():match("^%s*")) end
  if s ~= "" then return s end
end

local function limit(s, n)
  if s and #s > n then return s:sub(1, n):gsub("[\192-\255][\128-\191]*$", "") .. "…" end
  return s
end

-- Only display actual text, never thinking, tool arguments or tool output.
local visible = { text = true, input_text = true, output_text = true }
local function words(content)
  if type(content) == "string" then return clean(content) end
  local parts = {}
  for _, p in ipairs(type(content) == "table" and content or {}) do
    if type(p) == "table" and type(p.type) == "string" and visible[p.type:lower()] then
      parts[#parts + 1] = clean(p.text)
    end
  end
  return clean(table.concat(parts, "\n"))
end

local function ask(text)
  local last = text:match("^.*\n(.*)$") or text
  last = last:gsub("[*~_]", ""):gsub("^%s*[-#>]*%s*", "")
  local s = last:lower():gsub("^please ", "")
  if s:find("%?[\"')]*$") or s:match("^tell me ") or (s:match("^let me know ") and not s:match("^let me know if "))
      or s:match("^choose ") or s:match("^confirm ") or s:match("^reply with ")
      or s:match("^waiting for your ") or s:match("^i need your ") then
    return last
  end
end

local function record(t, e, offset, historical)
  if historical and t.task then return end
  local prompt, answer, recap
  if e.type == "event_msg" and type(e.payload) == "table" then
    local p = e.payload
    local item = type(p.item) == "table" and p.item or p
    if item.type == "user_message" or item.type == "UserMessage" then
      prompt = words(item.message or item.content)
    elseif item.type == "agent_message" or item.type == "AgentMessage" then
      answer = words(item.message or item.content)
    elseif p.type == "task_complete" then
      answer = clean(p.last_agent_message)
    elseif p.type == "turn_aborted" then
      t.question, t.question_id = nil, nil
    end
  elseif e.type == "response_item" and type(e.payload) == "table" and e.payload.role == "assistant" then
    answer = words(e.payload.content)
  elseif e.type == "assistant" and type(e.message) == "table" then
    answer = words(e.message.content)
  elseif e.type == "user" and type(e.message) == "table" and not e.isMeta then
    prompt = words(e.message.content)
  elseif e.type == "last-prompt" then
    prompt = clean(e.lastPrompt)
  elseif e.subtype == "away_summary" then
    recap = clean(e.content)
  end
  -- The skipped middle may contain a reply. Only take the task from the head.
  if historical then t.task = limit(prompt, 800) return end
  local cwd = clean(e.cwd)
  if cwd and cwd:sub(1, 1) == "/" then t.cwd = cwd end
  if prompt and (e.type ~= "last-prompt" or limit(prompt, 800) ~= t.prompt) then
    t.task, t.prompt = t.task or limit(prompt, 800), limit(prompt, 800)
    t.question, t.question_id = nil, nil
  end
  if answer or recap then
    if recap then t.summary = limit(recap, 1200) else t.last = limit(answer, 4000) end
    local question = ask(answer or recap)
    if not recap or question then
      t.question = limit(question, 800)
      t.question_id = question and (t.id .. "/" .. offset .. "/" .. (clean(e.timestamp) or ""))
    end
  end
end

local function file_info(path)
  local stat = rex.fs.stat(path)
  if stat and stat.kind == "file" then return stat end
end

-- Use the beginning for the original task and the tail for recent activity.
-- Skip partial records on both edges and avoid loading large session histories.
local function scan(path, size, visit)
  local f = io.open(path, "rb")
  if not f then return end
  local function chunk(start, count)
    if not f:seek("set", start) then return end
    local data = f:read(count) or ""
    -- A partial line may fill this whole chunk. Only walk the bytes once.
    local i = 1
    while true do
      local j = data:find("\n", i, true)
      if not j then break end
      if (start == 0 or i > 1) and j - i < 256 * 1024 then
        local e = decode(data:sub(i, j - 1))
        if e then visit(e, start + i, start == 0 and size > 2 * MB) end
      end
      i = j + 1
    end
  end
  if size <= 2 * MB then
    chunk(0, size)
  else
    chunk(0, MB)
    chunk(size - MB, MB)
  end
  f:close()
end

local function run(script, ...)
  local r = rex.exec({ "sh", "-c", script, "sh", ... }, { timeout = 2 })
  return r and r.ok and r.stdout or ""
end

local function base(path) return path and path:match("([^/]+)/?$") end

local function project(dir)
  local data = run([[
    cd "$1" || exit 1
    git rev-parse --path-format=absolute --show-toplevel --git-common-dir || exit 1
    git symbolic-ref --short -q HEAD || git rev-parse --short HEAD
  ]], dir)
  local top, common, branch = data:match("^([^\n]+)\n([^\n]+)\n([^\n]+)\n$")
  if not top then return { repo = base(dir) } end
  local main = common:match("^(.*)/%.git$") or common:gsub("%.git$", "")
  return { repo = base(main), worktree = main ~= top and base(top) or nil, branch = branch }
end

local function unique(output)
  return output:match("^(/[^\n]+)\n$")
end

local function claude_id(a)
  local path = claude .. "/sessions/" .. a.pid .. ".json"
  local stat = file_info(path)
  if not stat or stat.size > 64 * 1024 then return end
  local meta = decode(rex.fs.read(path))
  local id = meta and meta.sessionId
  if type(id) ~= "string" or not id:match("^[%w%-]+$") then return end
  a.cwd = a.cwd or clean(meta.cwd)
  return id
end

local function claude_file(id)
  return unique(run([[
    for f in "$1"/projects/*/"$2.jsonl"; do
      if [ -f "$f" ]; then printf '%s\n' "$f"; fi
    done
  ]], claude, id))
end

-- Some Codex versions keep every terminal's files in a shared process.
-- If this PID owns no rollout, require an exact current title item and cwd.
local index
local function titled(title)
  local path = codex .. "/session_index.jsonl"
  local stat = file_info(path)
  if not stat or stat.size > 2 * MB then return end
  if not index or index.size ~= stat.size or index.mtime ~= stat.mtime then
    local names = {}
    scan(path, stat.size, function(e)
      if type(e.id) == "string" and e.id:match("^[%w%-]+$") then names[e.id] = clean(e.thread_name) end
    end)
    index = { names = names, size = stat.size, mtime = stat.mtime }
  end
  local match, fields = nil, " | " .. title .. " | "
  for id, name in pairs(index.names) do
    if fields:find(" | " .. name .. " | ", 1, true) then
      if match then return end
      match = id
    end
  end
  if match then
    return unique(run([[
      for f in "$1"/sessions/*/*/*/rollout-*-"$2".jsonl; do
        if [ -f "$f" ]; then printf '%s\n' "$f"; fi
      done
    ]], codex, match)), match
  end
end

local function codex_file(a, target)
  local output = run([[
    if [ -d "/proc/$1/fd" ]; then
      readlink "/proc/$1/fd/"*
    else
      PATH="$PATH:/usr/sbin" lsof -nP -w -p "$1" -Fn | sed -n 's/^n//p'
    fi | grep -E '/rollout-[^/]*\.jsonl$' | sort -u
  ]], tostring(a.pid))
  local path, id = unique(output)
  if output == "" and a.cwd then
    local r = rex.block.call(terminal, "title", target)
    if r and clean(r.title) then path, id = titled(r.title) end
  end
  if not path or not file_info(path) then return end
  local f = io.open(path, "rb")
  if not f then return end
  local line = (f:read(256 * 1024) or ""):match("^([^\n]+)\n")
  f:close()
  local e = line and decode(line)
  local meta = e and e.type == "session_meta" and e.payload
  if type(meta) ~= "table" or type(meta.id) ~= "string" or not meta.id:match("^[%w%-]+$")
      or (type(meta.source) == "table" and meta.source.subagent) then return end
  if id then
    local cwd = clean(meta.cwd) and rex.fs.realpath(meta.cwd)
    if meta.id ~= id or not cwd or cwd ~= rex.fs.realpath(a.cwd) then return end
  end
  a.cwd = a.cwd or clean(meta.cwd)
  return path, meta.id
end

local function describe(a, transcripts, cache, now)
  local target = { session_id = a.session_id, block_id = a.block_id }
  local p = rex.block.call(terminal, "process", target)
  if p then
    for _, proc in ipairs{ p.foreground or {}, p.child or {} } do
      if proc.pid == a.pid and proc.cwd then a.cwd = proc.cwd end
    end
  end
  if not transcripts or not tonumber(a.pid) or tonumber(a.pid) <= 0 then return end
  if a.app == "claude" then
    -- /clear and /resume keep the PID but change the session.
    local id = claude_id(a)
    if not id then return end
    if id ~= cache.id or not cache.path then cache.path, cache.id = claude_file(id), id end
  elseif a.app == "codex" then
    if not cache.at or now - cache.at >= 5 or cache.state ~= a.state or cache.dir ~= a.cwd then
      cache.state, cache.dir, cache.at = a.state, a.cwd, now
      cache.path, cache.id = codex_file(a, target)
      cache.cwd = a.cwd
    end
  else return end
  a.cwd = a.cwd or cache.cwd
  local stat = cache.path and file_info(cache.path)
  if not stat then return end
  local t = cache.transcript
  if not t or t.id ~= cache.id or t.size ~= stat.size or t.mtime ~= stat.mtime then
    t = { id = cache.id, size = stat.size, mtime = stat.mtime }
    scan(cache.path, stat.size, function(e, offset, historical) record(t, e, offset, historical) end)
    cache.transcript = t
  end
  return t
end

local sessions, projects = {}, {}
function M.enrich(list, settings, force)
  if force then index = nil end
  local live, dirs, now = {}, {}, rex.time.monotonic()
  local matched, counts = {}, {}
  for _, a in ipairs(list) do
    local key = a.block_id .. "/" .. a.app .. "/" .. tostring(a.pid)
    local cache = not force and sessions[key] or {}
    live[key] = cache
    -- A disappearing process or a changed transcript format only affects its row.
    local ok, t = pcall(describe, a, settings.transcripts ~= false, cache, now)
    if ok and t then
      matched[a] = t
      counts[t.id] = (counts[t.id] or 0) + 1
    end
  end
  for _, a in ipairs(list) do
    local t = matched[a]
    -- Even a unique title in the index can be ambiguous across live panes.
    if t and counts[t.id] == 1 then
      a.task, a.summary, a.last = a.task or t.task, t.summary, t.last
      a.cwd = t.cwd or a.cwd
      if a.state == "idle" or a.state == "done" then a.question, a.question_id = t.question, t.question_id end
    end
    local dir = a.cwd
    if type(dir) == "string" and dir:match("^/") and not dir:find("%c") then
      local entry = dirs[dir] or projects[dir]
      if not entry or now - entry.at >= 5 then
        entry = project(dir)
        entry.at = now
      end
      dirs[dir] = entry
      a.repo, a.worktree, a.branch = entry.repo, entry.worktree, entry.branch
    else a.cwd = nil end
  end
  sessions, projects = live, dirs
end

return M
