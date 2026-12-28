-- rex-plugins: agents
-- In memory only. An editor belongs to the intended destination, never to a
-- screen position. A newer question must be reviewed before reusing a draft.
local drafts = {}
local M = {}

function M.get(key, question)
  local d = drafts[key]
  if not d then
    d = { field = rex.tui.field{ text = "" } }
    drafts[key] = d
  end
  if d.field.text == "" then d.question = question end
  return d.field, d.question ~= question
end

function M.clear(key)
  drafts[key] = nil
end

function M.has(key)
  return drafts[key] and drafts[key].field.text ~= ""
end

return M
