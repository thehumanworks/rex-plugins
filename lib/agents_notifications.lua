-- rex-plugins: agents
-- Group questions from one burst and avoid alerting for an open conversation.
local M = {}
local reading = {}
local batch, next_alert = nil, 0

-- A background pane can still refresh. Check its tab, zoom and attached app.
-- Rex can't tell us whether the app itself is behind another app.
function M.is_visible(block_id, session_id)
  if not block_id or not session_id then return false end
  local target = { session_id = session_id }
  local clients = rex.call("session.list_clients", target)
  local attached = false
  for _, c in ipairs(clients and clients.clients or {}) do
    if c.info and c.info.kind == "app" and c.connection_state ~= "lost" then attached = true end
  end
  if not attached then return false end
  local view = rex.call("session.view", target)
  for _, w in ipairs(view and view.windows or {}) do
    if w.window_id == view.active_window_id then
      local zoom = w.zoomed_block_id
      if zoom and zoom ~= w.tiled_zoomed_block_id then return zoom == block_id end
      for _, layer in ipairs(w.layers or {}) do
        local hidden = layer.kind == "tiled" and w.tiled_zoomed_block_id and w.tiled_zoomed_block_id ~= block_id
        if not hidden and layer.state ~= "minimized" then
          for _, b in ipairs(layer.blocks or {}) do
            if b.block_id == block_id and not b.availability then return true end
          end
        end
      end
    end
  end
  return false
end

function M.visible(thread, block_id, session_id, visible)
  if not block_id then return end
  if visible == nil then visible = M.is_visible(block_id, session_id) end
  reading[block_id] = visible and thread and thread ~= ""
    and { thread = thread, session = session_id, at = os.time() } or nil
end

local function preview(text)
  text = text:gsub("%c+", " ")
  if #text <= 200 then return text end
  -- Don't cut through a UTF-8 character.
  local stop = 201
  while text:byte(stop) >= 128 and text:byte(stop) < 192 do stop = stop - 1 end
  return text:sub(1, stop - 1) .. "…"
end

local function display(title, body)
  local opts = { detach = true, stdout = false, stderr = false }
  local mac = io.open("/usr/bin/osascript", "r")
  if mac then
    mac:close()
    rex.exec.start({
      "/usr/bin/osascript", "-e", "on run argv",
      "-e", "display notification (item 2 of argv) with title (item 1 of argv)", "-e", "end run",
      title, body,
    }, opts)
  else
    -- Desktop notification servers can interpret body markup.
    body = body:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
    rex.exec.start({ "notify-send", "--", title, body }, opts)
  end
end

local function flush()
  if not batch or batch.flushing or batch.due > os.time() then return end
  -- Rex calls can yield. Include arrivals during visibility checks in the
  -- same batch, and don't iterate over a table the heartbeat may change.
  batch.flushing = true
  local seen, check = {}, {}
  for pane, item in pairs(reading) do
    if os.time() - item.at > 4 then
      reading[pane] = nil
    else
      check[pane] = item
    end
  end
  for pane, item in pairs(check) do
    if M.is_visible(pane, item.session) and reading[pane] and reading[pane].thread == item.thread then
      seen[item.thread] = true
    end
  end
  local pending = batch
  batch = nil
  local first, count = nil, 0
  for _, m in ipairs(pending.load()) do
    if pending.ids[m.id] and not m.read and not seen[m.thread] then
      first, count = first or m, count + 1
    end
  end
  if not first then return end
  next_alert = os.time() + 60
  local title, body = "Agent Inbox", count == 1 and "One question needs your answer."
    or count .. " questions need your answer."
  if pending.show_text then
    local sender = first.from_agent or {}
    local name = (sender.app or "Agent") .. " · " .. (sender.session or first.from)
    title = count == 1 and preview(name) or title .. " · " .. count .. " questions"
    body = preview((count > 1 and name .. ": " or "") .. first.text)
  end
  display(title, body)
end

rex.action{
  name = "agents_notify_flush", title = "Agents: Show Pending Notification", category = "Agents",
  description = "Send the grouped notification if it is due.",
  args = { cli = "boolean" }, -- keeps it out of the palette, see agents_list
  run = flush,
}

-- Rex config actions have no timers. One short-lived helper per batch wakes
-- the server even with every dashboard closed. No message text goes to it.
function M.notify(settings, message, load)
  if settings.notify == false then return end
  local now = os.time()
  if batch and batch.due + 5 < now then flush() end
  if batch then
    batch.ids[message.id] = true
    return
  end
  local wait = math.max(2, next_alert - now)
  batch = { ids = { [message.id] = true }, load = load, show_text = settings.notify_text ~= false, due = now + wait }
  local status = rex.call("server.status")
  for _, listener in ipairs(status and status.listeners or {}) do
    if listener.primary and listener.endpoint then
      local helper = rex.exec.start({
        "sh", "-c", 'sleep "$1" && PATH="$HOME/.local/bin:$PATH" exec rex --autostart=false do agents_notify_flush cli=true',
        "sh", tostring(wait),
      }, {
        env = { REX_SERVER = listener.endpoint, REX_BLOCK = false, REX_CLIENT = false },
        detach = true, stdout = false, stderr = false,
      })
      if helper then return end
    end
  end
  -- Keep the existing immediate alert on servers without a usable listener.
  batch.due = now
  flush()
end

return M
