-- Drive Rex's timer and desktop commands without ever sending notifications.
local now, mac, flush = 100, true
local timers, alerts, messages = {}, {}, {}
local client = { info = { kind = "app" }, connection_state = "connected" }
local layer = { kind = "tiled", blocks = { { block_id = "pane" } } }
local window = { window_id = "tab", layers = { layer } }
local view = { active_window_id = "tab", windows = { window } }
local function load_messages() return messages end
local function question(id, thread, text)
  local m = {
    id = id, thread = thread, text = text or "Private question",
    from_agent = { app = "codex", session = "Private project" },
  }
  messages[#messages + 1] = m
  return m
end
local api = {
  action = function(action) flush = action.run end,
  call = function(name, args)
    if name == "server.status" then
      return { listeners = { { primary = true, endpoint = "unix:///test" } } }
    end
    assert(args.session_id == "session")
    if name == "session.list_clients" then return { clients = { client } } end
    assert(name == "session.view")
    return view
  end,
  exec = { start = function(argv, options)
    assert(options.detach)
    if argv[1] == "sh" then
      assert(options.env.REX_SERVER == "unix:///test" and options.env.REX_BLOCK == false)
      assert(not table.concat(argv):find("Private"))
      timers[#timers + 1] = tonumber(argv[#argv])
    else
      assert(argv[1] == (mac and "/usr/bin/osascript" or "notify-send"))
      alerts[#alerts + 1] = argv[#argv - 1] .. " " .. argv[#argv]
    end
    return {}
  end },
}
local env = setmetatable({
  rex = api, os = { time = function() return now end },
  io = { open = function() return mac and { close = function() end } or nil end },
}, { __index = _G })
local mod = assert(loadfile("lib/agents_notifications.lua", "t", env))()
local function visible() return mod.is_visible("pane", "session") end
assert(visible())
client.info.kind = "cli"
assert(not visible())
client.info.kind, client.connection_state = "app", "lost"
assert(not visible())
client.connection_state, window.tiled_zoomed_block_id = "connected", "other"
assert(not visible())
window.tiled_zoomed_block_id, window.zoomed_block_id = nil, "floating"
assert(not visible())
window.zoomed_block_id, layer.state = nil, "minimized"
assert(not visible())
layer.state, view.active_window_id = nil, "background"
assert(not visible())
view.active_window_id = "tab"

mod.notify({ notify = false }, question("0", "disabled"), load_messages)
assert(#timers == 0)
mod.visible("open", "pane", "session")
mod.notify({}, question("1", "open"), load_messages)
mod.notify({}, question("2", "answered"), load_messages)
messages[#messages].read = true
assert(#timers == 1 and timers[1] == 2)
now = 102
flush()
assert(#alerts == 0)

mod.notify({ notify_text = false }, question("3", "other"), load_messages)
mod.notify({ notify_text = false }, question("4", "other"), load_messages)
flush()
assert(#alerts == 0 and #timers == 2)
now = 104
flush()
assert(#alerts == 1 and alerts[1]:find("2 questions") and not alerts[1]:find("Private"))

mac, now = false, 110
mod.notify({}, question("5", "open", "<hello> & goodbye"), load_messages)
assert(timers[3] == 54)
now = 164
flush()
assert(#alerts == 2 and alerts[2]:find("&lt;hello&gt; &amp; goodbye"))

-- Switching tabs after the last heartbeat must not swallow an alert.
now = 230
mod.visible("open", "pane", "session")
mod.notify({}, question("6", "open", ("a"):rep(199) .. "😀"), load_messages)
view.active_window_id, now = "background", 232
flush()
assert(#alerts == 3 and utf8.len(alerts[3]) and alerts[3]:sub(-3) == "…")
print("notifications passed")
