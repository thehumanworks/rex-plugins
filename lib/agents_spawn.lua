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

local function runs_codex(command)
  for _, word in ipairs(command) do if tostring(word):match("[^/]*$") == "codex" then return true end end
end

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
function M.command(options, app, prompt)
  local command, out = options.commands[app], {}
  if type(command) ~= "table" or #command == 0 then
    return nil, ("no agent named %s can be started. Use one of: %s"):format(tostring(app), table.concat(options.names, ", "))
  end
  if runs_codex(command) then
    out = { "sh", "-c", FILL_IN, "sh", prompt }
    for _, word in ipairs(command) do out[#out + 1] = tostring(word) end
    return out
  end
  for i, word in ipairs(command) do out[i] = tostring(word) end
  out[#out + 1] = prompt
  return out
end

-- How the new agent should call Rex.
function M.rex_for(options, app)
  local command = options.commands[app]
  return M.rex(type(command) == "table" and runs_codex(command) and "codex" or nil, PANE)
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
