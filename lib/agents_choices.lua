-- rex-plugins: agents
-- Only a known single-choice Claude Code prompt can be answered from another pane.
-- The layout checks are based on https://github.com/asilachev/rex-wip/blob/f631a83/wip/prompt.lua
--[[
MIT License

Copyright (c) 2026 Alex Silachev

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
]]

local choices, submitted = {}, {}
local TERMINAL = "com.superlogical.terminal"

local function footer(s, kind)
  local hints = s:lower():gsub("^ +", ""):gsub(" *· *", "\n")
  local cancel, choose = false, false
  for hint in hints:gmatch("[^\n]+") do
    if hint == "esc to cancel" then
      cancel = true
    elseif kind == "question" and hint == "enter to select" then
      choose = true
    elseif kind == "permission" and (hint == "tab to amend" or hint == "enter to confirm") then
      choose = true
    elseif hint ~= "↑/↓ to navigate" then
      return false
    end
  end
  return cancel and choose
end

local function incomplete(line)
  -- Directional overrides can display the command differently in a second UI.
  return line:find("%c") or line:find("\226\128[\170-\174]") or line:find("\226\129[\166-\169]")
    or line:find("%d+ more line") or line:find("…", 1, true)
    or line:find("%.%.%.$") or line:lower():find("to expand", 1, true)
end

-- Accept a heading, the complete action (for permissions), a question, one
-- column of consecutive numbered answers, exactly one pointer, then key hints.
local function parse(screen, kind)
  if type(screen) ~= "string" then return end
  local content = screen:gsub("[ \n]+$", "")
  local lines
  for line in (content .. "\n"):gmatch("([^\n]*)\n") do
    if #line >= 20 * #"─" and line:gsub("─", "") == "" then lines = {} end
    if lines then lines[#lines + 1] = line end
  end
  if not lines or #lines < 6 or not footer(lines[#lines], kind) then return end
  local options, column, pointers, context, above = {}, nil, 0, 0, ""
  for i = 2, #lines do
    local line = lines[i]:gsub(" +$", "")
    if incomplete(line) then return end
    if i < #lines and line ~= "" then
      local plain, pointed = line:gsub("^( *)❯ ", "%1  ")
      local indent, number, label = plain:match("^( *)(%d+)%. +(.+)$")
      if number then
        if not column then
          if context < (kind == "permission" and 3 or 2) or not above:find("%?$") then return end
          column = #indent
        end
        if #indent ~= column or #number ~= 1 or tonumber(number) ~= #options + 1 then return end
        if label:find("^%[") or label:find("^☐") or label:find("^☑") then return end
        pointers = pointers + pointed
        options[#options + 1] = label
      elseif pointed ~= 0 then
        return
      elseif column then
        local pad, more = line:match("^( *)(.+)$")
        if #pad < column + 3 then return end
        options[#options] = options[#options] .. " " .. more
      elseif line:gsub("╌", "") ~= "" then
        if kind == "question" and (line:find("Submit") or line:find("←")) then return end
        context, above = context + 1, line
      end
    end
  end
  if pointers ~= 1 or #options < 2 then return end
  return { text = table.concat(lines, "\n"), options = options }
end

local function call(a, method, args)
  args = args or {}
  args.block_id, args.session_id = a.block_id, a.session_id
  return rex.block.call(TERMINAL, method, args)
end

local function eligible(a)
  return a and a.app == "claude" and a.state == "blocked" and a.session_id and a.block_id
    and type(a.pid) == "number" and a.pid > 0 and a.updated_at and a.updated_at ~= ""
    and (a.kind == "permission" or a.kind == "question")
end

function choices.inspect(a)
  if not eligible(a) or submitted[a.block_id] == a.updated_at then return end
  local screen, err = call(a, "format", { trim = true, area = { from = { tag = "active", x = 0, y = 0 } } })
  if err or not screen or screen.id then return end
  local result = parse(screen.content, a.kind)
  if result then
    result.block_id, result.session_id = a.block_id, a.session_id
    result.pid, result.updated_at, result.kind = a.pid, a.updated_at, a.kind
    return result
  end
end

local function same_agent(a, choice)
  if not eligible(a) or type(choice) ~= "table" or type(choice.options) ~= "table" then return false end
  for _, k in ipairs{ "pid", "session_id", "block_id", "updated_at", "kind" } do
    if a[k] ~= choice[k] then return false end
  end
  local now, err = call(a, "program_status")
  if err then return false end
  local root
  for _, record in ipairs(now and now.records or {}) do
    if record.id == nil then
      if root then return false end
      root = record
    end
  end
  return root and root.app == "claude-code" and root.state == "blocked" and root.kind == a.kind
    and root.updated_at == a.updated_at and root.owner and root.owner.pid == a.pid
end

function choices.answer(a, choice, n)
  if type(n) ~= "number" or n % 1 ~= 0 or n < 1 or n > 9 then return nil, "Invalid choice" end
  local changed = "Prompt changed or unavailable. Nothing sent"
  if not same_agent(a, choice) then return nil, changed end
  local current = choices.inspect(a)
  if not current or current.text ~= choice.text or not current.options[n]
    or current.options[n] ~= choice.options[n] then return nil, changed end
  local label = current.options[n]:lower()
  if label:find("^type ") or label:find("^other") or label:find("^chat about") then
    return nil, "Answer this option in the agent pane"
  end

  -- Reserve this prompt before yielding to input. Even a timeout might mean
  -- the key reached the program, so never submit it a second time.
  if submitted[a.block_id] == a.updated_at then return nil, changed end
  submitted[a.block_id] = a.updated_at
  local _, err = call(a, "input", { parts = { { key = string.format("%d", n) } } })
  if err then return nil, "Check the agent pane. Could not confirm the choice: " .. tostring(err) end
  return true
end

return choices
