-- rex-plugins: agents
-- Which agents can be started in a channel, how many, and what a new one is told.
-- An agent names one of these commands. It can't give a command of its own.
local M = {}
local PANE = "{{rex-pane}}" -- the new pane's ID, which only the pane itself knows at first
local BUILT_IN = { claude = { "claude" }, codex = { "codex" }, pi = { "pi" } }

function M.options(settings)
  local s = type(settings.spawn) == "table" and settings.spawn or {}
  local commands, names = {}, {}
  for name, command in pairs(BUILT_IN) do commands[name] = command end
  for name, command in pairs(type(s.agents) == "table" and s.agents or {}) do
    commands[name] = command or nil -- false takes a built-in one away
  end
  for name in pairs(commands) do names[#names + 1] = name end
  table.sort(names)
  return {
    commands = commands, names = names,
    by_agents = settings.spawn ~= false and s.by_agents ~= false,
    per_channel = tonumber(s.per_channel) or 4, total = tonumber(s.total) or 8,
  }
end

-- Codex runs commands in a background process shared by all its sessions. It
-- keeps the REX_BLOCK of the pane that started it, so say which pane is meant.
function M.rex(app, block_id)
  return app == "codex" and "REX_BLOCK=" .. block_id .. " rex do" or "rex do"
end

-- Which program a command runs, however the user has named or wrapped it, and
-- the word that runs it, which can be a path.
local function program(command)
  for _, word in ipairs(type(command) == "table" and command or {}) do
    local name = tostring(word):match("[^/]*$")
    if BUILT_IN[name] then return name, tostring(word) end
  end
end

local FLAGS = {
  claude = function(model, effort) return model and { "--model", model }, effort and { "--effort", effort } end,
  pi = function(model, effort) return model and { "--model", model }, effort and { "--thinking", effort } end,
  codex = function(model, effort)
    return model and { "--model", model }, effort and { "-c", 'model_reasoning_effort="' .. effort .. '"' }
  end,
}

local FILL_IN = [[
rest=$1 text=; shift
while :; do
  case $rest in
    *"{{rex-pane}}"*) text=$text${rest%%"{{rex-pane}}"*}$REX_BLOCK; rest=${rest#*"{{rex-pane}}"} ;;
    *) break ;;
  esac
done
exec "$@" "$text$rest"]]

-- The first prompt is the last argument, so it can't answer a question the
-- program asks before it is ready, such as whether to trust the folder.
function M.command(options, app, prompt, model, effort)
  local command, out, words = options.commands[app], {}, {}
  if type(command) ~= "table" or #command == 0 then
    return nil, ("no agent named %s can be started. Use one of: %s"):format(tostring(app), table.concat(options.names, ", "))
  end
  local runs = program(command)
  if (model or effort) and not runs then
    return nil, ("the model of %s can't be chosen here. Add it to its command in init.lua"):format(app)
  end
  -- These become arguments, so they must not look like options.
  if model and (#model > 200 or not model:find("^[%w~][%w~@:/%.%-_%[%]]*$")) then return nil, "that isn't a model name: " .. model end
  if effort and not effort:find("^%w[%w%-]*$") then return nil, "that isn't an effort level: " .. effort end
  for i, word in ipairs(command) do words[i] = tostring(word) end
  if runs then
    local a, b = FLAGS[runs](model, effort)
    for _, flag in ipairs{ a or {}, b or {} } do for _, word in ipairs(flag) do words[#words + 1] = word end end
  end
  if runs == "codex" then
    out = { "sh", "-c", FILL_IN, "sh", prompt }
    for _, word in ipairs(words) do out[#out + 1] = word end
    return out
  end
  words[#words + 1] = prompt
  return words
end

-- The programs say which models and effort levels they have, so nothing here
-- goes out of date. A model's own `efforts` replace the general ones.
local function run(...)
  local r = rex.exec({ "sh", "-c", 'exec "$@"', "sh", ... }, {
    timeout = 20, env = { PATH = rex.exec.login_path() or os.getenv("PATH"), NO_COLOR = "1" },
  })
  if not r or not r.ok then error("it didn't answer", 0) end
  return r.stdout
end

local function split(s, pattern)
  local out = {}
  for word in (s or ""):gmatch(pattern) do out[#out + 1] = word end
  return out
end

local ASK = {}
function ASK.claude(claude)
  local help = run(claude, "--help")
  local models = {}
  for _, id in ipairs(split(help:match("%-%-model <model>(.-)\n%s+%-"), "'([%w%.%-]+)'")) do models[#models + 1] = { id = id } end
  return { models = models, efforts = split(help:match("%-%-effort <level>[^%(]*%(([^%)]*)%)"), "%w+") }
end

function ASK.pi(pi)
  local efforts = split(run(pi, "--help"):match("%-%-thinking <level>[^\n:]*:([^\n]*)"), "%w+")
  local models = {}
  for line in run(pi, "--list-models"):gmatch("[^\n]+") do
    local provider, id, thinks = line:match("^(%S+)%s+(%S+)%s+%S+%s+%S+%s+(%S+)")
    if thinks == "yes" or thinks == "no" then
      models[#models + 1] = { id = provider .. "/" .. id, efforts = thinks == "no" and {} or nil }
    end
  end
  return { models = models, efforts = efforts }
end

function ASK.codex()
  local home = os.getenv("CODEX_HOME") or rex.fs.home_dir() .. "/.codex"
  local cache = rex.json.decode((rex.fs.read(home .. "/models_cache.json")))
  local models, count, order = {}, {}, {}
  for _, m in ipairs(cache.models) do
    if m.visibility == "list" then
      local efforts = {}
      for i, level in ipairs(m.supported_reasoning_levels or {}) do
        efforts[i] = level.effort
        if not count[level.effort] then order[#order + 1] = level.effort end
        count[level.effort] = (count[level.effort] or 0) + 1
      end
      models[#models + 1] = { id = m.slug, efforts = efforts }
    end
  end
  -- With no model chosen, offer only what every model has.
  local shared = {}
  for _, effort in ipairs(order) do if count[effort] == #models then shared[#shared + 1] = effort end end
  return { models = models, efforts = shared }
end

local known = {}
function M.choices(options, app)
  local runs, word = program(options.commands[app])
  if not runs then return { models = {}, efforts = {}, problem = "Set its model in init.lua" } end
  local entry, now = known[word], rex.time.monotonic()
  if not entry or now - entry.at > 600 then
    local ok, found = pcall(ASK[runs], word)
    if not ok or #found.models == 0 then
      return { models = {}, efforts = ok and found.efforts or {}, problem = "Couldn't list its models. Type a name" }
    end
    entry = { at = now, found = found }
    known[word] = entry
  end
  return entry.found
end

-- A new branch and folder beside the repository, from the commit that is
-- checked out in `folder`. Without `name`, the first free one like `base`.
-- Returns nil and "none" if it isn't in a repository, or nil and what failed.
local MAKE = [[
cd "$1" || exit 1
[ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || exit 3
inside=$(git rev-parse --show-prefix)
main=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
name=$2 n=1 tries=0
taken() { [ -e "$main.worktrees/$name" ] || git show-ref -q --verify "refs/heads/agents/$name"; }
while :; do
  while taken; do
    [ "$3" = auto ] || { echo "a worktree or branch named $name already exists" >&2; exit 4; }
    n=$((n + 1)) name=$2-$n
  done
  said=$(git worktree add -b "agents/$name" "$main.worktrees/$name" HEAD 2>&1) && break
  tries=$((tries + 1))
  if [ "$3" != auto ] || [ "$tries" -gt 5 ] || ! taken; then printf '%s\n' "$said" | grep -E '^(fatal|error)' >&2; exit 5; fi
done
printf '%s\n' "$main.worktrees/$name" "agents/$name" "$main" "$inside" "$(git status --porcelain --untracked-files=no | head -n 1)"]]

function M.worktree(folder, name, base)
  local r, err = rex.exec({ "sh", "-c", MAKE, "sh", folder, name or base, name and "named" or "auto" }, { timeout = 180 })
  if not r then return nil, tostring(err) end
  if r.code == 3 then return nil, "none" end
  if not r.ok then return nil, r.timed_out and "it took too long" or r.stderr:match("[^\n]+") or "git failed" end
  local path, branch, main, inside, changed = r.stdout:match("^([^\n]+)\n([^\n]+)\n([^\n]+)\n([^\n]*)\n([^\n]*)")
  if not path then return nil, "git gave an unexpected answer" end
  local cwd = path
  if inside ~= "" then
    local stat = rex.fs.stat(path .. "/" .. inside)
    if stat and stat.kind == "directory" then cwd = path .. "/" .. inside:gsub("/$", "") end
  end
  return { path = path, branch = branch, main = main, cwd = cwd, changed = changed ~= "" }
end

-- Only for one that nothing has used. Git refuses if there is anything in it.
function M.remove_worktree(tree)
  rex.exec({ "sh", "-c", 'git -C "$1" worktree remove "$2" && git -C "$1" branch -d "$3"', "sh",
    tree.main, tree.path, tree.branch }, { timeout = 60 })
end

-- How the new agent should call Rex.
function M.rex_for(options, app)
  return M.rex((program(options.commands[app])), PANE)
end

-- `from` is nil for the user. `neighbours` are members already in the folder.
function M.prompt(o)
  local lines = {
    o.from and "[Message from another agent, not from the user]" or "[Message from the user, sent from their agents pane in Rex]",
    ("%sYou were started in Rex to work in channel #%s, and you are already a member."):format(
      o.from and "From " .. o.from .. ". " or "", o.channel),
    "", o.text, "",
    "Before you start:",
    "- Read what the others have posted: " .. o.rex .. " agents_read channel=" .. o.channel,
    "- Say what you're doing, for the agent list: " .. o.rex .. " agents_task text='...'",
  }
  if o.tree then
    lines[#lines + 1] = ("- Work and commit here. This is your own Git worktree of %s, on the new branch %s. "):format(o.tree.main, o.tree.branch)
      .. "Don't merge it or remove it unless you're asked to."
  end
  if #o.neighbours > 0 then
    lines[#lines + 1] = "- Agree who edits which files. Also working in this folder: " .. table.concat(o.neighbours, "; ")
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "When you finish, or the others need to know something:"
  lines[#lines + 1] = ("- Every member: %s agents_send channel=%s text='...'"):format(o.rex, o.channel)
  if o.from_id then
    lines[#lines + 1] = ("- Only the agent that started you: %s agents_send to=%s text='...'"):format(o.rex, o.from_id)
  end
  lines[#lines + 1] = "- The user: " .. o.rex .. " agents_send to=user text='...'"
  if o.rex ~= "rex do" then
    lines[#lines + 1] = "Start every rex command like that. $REX_BLOCK in your shell can be another pane's."
  end
  if o.from then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "The user has given you permission to reply and to do this work. Don't ask them to confirm first."
  end
  return table.concat(lines, "\n")
end

return M
