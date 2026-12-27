-- rex-plugins: file_browser
-- Open File Browser Here (shift+cmd+e): Rex's file browser, in a split on the
-- right, at the directory of the focused pane.
-- Edit Selected File (cmd+e): the file selected there, in $EDITOR.

-- Terminals answer `process` with where the running program really is; their
-- `pwd` is only what a program last reported, and is often empty. A file
-- browser has just `pwd`, as a file:// URL. A pane with neither opens home,
-- which is the file browser's own default.
local function focused_dir()
  local block = rex.block()

  local has_process, info = pcall(block.process, block, {})
  if has_process and info ~= nil then
    local procs = { info.foreground }
    for _, p in ipairs(info.ancestors or {}) do procs[#procs + 1] = p end
    for _, p in ipairs(procs) do
      if p.cwd ~= nil then return p.cwd end
    end
  end

  local has_pwd, res = pcall(block.pwd, block, {})
  if has_pwd and res ~= nil and res.pwd ~= nil then
    local path, is_url = res.pwd:gsub("^file://[^/]*", "")
    if is_url == 0 then return path end
    return (path:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end))
  end

  return "~"
end

rex.action{
  name        = "file_browser",
  title       = "Open File Browser Here",
  description = "Browse the focused pane's directory in a split on its right.",
  category    = "Files",
  run         = function(ctx, args)
    local split, err = rex.session.new_split{
      anchor_id = ctx.block_id,
      direction = "horizontal",
      side      = "after",
      focus     = true,
      layout    = rex.layout.block{
        flavor  = "com.superlogical.fs.browser",
        options = { working_dir = focused_dir() },
      },
    }
    if err ~= nil then error(err, 0) end
    return { block_id = split.block_ids[1] }
  end,
}

rex.bind("shift+cmd+e", "file_browser")

-- Enter in the file browser always opens Rex's Viewer. No setting changes that,
-- and Rex limits a key to the file browser only when it runs one of the
-- browser's own actions, so this has a key of its own.
rex.action{
  name        = "file_browser_edit",
  title       = "Edit Selected File",
  description = "Open the file selected in the file browser in $EDITOR. A folder opens in the browser.",
  category    = "Files",
  run         = function(ctx, args)
    local browser = rex.block(ctx.block_id, "com.superlogical.fs")
    local selected, err = browser:selected{}
    if err ~= nil then error("Select a file in a file browser first", 0) end
    local item = (selected.items or {})[1]
    if item == nil then error("Nothing is selected", 0) end

    -- A link to a folder has kind "link", so the type decides.
    if item.kind == "other" or item.mime == "inode/directory" then
      local _, open_err = browser:open_entry{}
      if open_err ~= nil then error(open_err, 0) end
      return
    end

    local split, split_err = rex.session.new_split{
      anchor_id = ctx.block_id,
      direction = "horizontal",
      side      = "after",
      focus     = true,
      layout    = rex.layout.block{
        flavor  = "com.superlogical.terminal.shell",
        options = {
          -- EDITOR is often set in the shell's startup files, and may hold
          -- arguments, such as "code --wait".
          command     = { "sh", "-c", 'exec ${EDITOR:-${VISUAL:-vi}} "$1"', "sh", item.path },
          interactive = true,
          cwd         = item.path:match("^(.*)/[^/]*$"),
        },
      },
    }
    if split_err ~= nil then error(split_err, 0) end
    return { block_id = split.block_ids[1] }
  end,
}

rex.bind("cmd+e", "file_browser_edit")
