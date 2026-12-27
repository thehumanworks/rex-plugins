# Rex plugins

Actions and shortcuts for [Rex](https://www.superlogical.com/rex/docs).

| Plugin | What it does | Shortcut |
| --- | --- | --- |
| `file_browser` | **Open File Browser Here**: browse the focused pane's directory in a split on its right | <kbd>⇧⌘E</kbd> |
| | **Edit Selected File**: open the file selected in the file browser in `$EDITOR` | <kbd>⌘E</kbd> |

## Install

Run one of these on the machine whose Rex server reads the configuration (for
Rex for Mac, that Mac). Run it again to update.

With curl:

```sh
curl -fsSL https://raw.githubusercontent.com/thehumanworks/rex-plugins/main/install.sh | sh -s -- file_browser
```

With Nix:

```sh
nix run github:thehumanworks/rex-plugins -- file_browser
```

From a checkout:

```sh
./install.sh file_browser
```

Add `--uninstall` before the name to remove a plugin.

## What it changes

Rex has no plugin installer, so this follows its documented way to
[split a configuration](https://www.superlogical.com/rex/docs/customize/config#splitting-configuration).
The installer copies `plugins/NAME.lua` beside `init.lua`, adds
`require("NAME") -- rex-plugins` to `init.lua`, checks the configuration and
runs `rex config reload`. It uses `REX_CONFIG` or `XDG_CONFIG_HOME` when set.

If `init.lua` is read-only, such as one made by Home Manager, the installer
stops. Add the file and the `require` line where you manage it.

## Enter still opens the Viewer

In the file browser, <kbd>Enter</kbd> opens Rex's read-only Viewer and
<kbd>⌘E</kbd> opens your editor. Rex has no setting for what Enter opens.

## Change a shortcut

In `init.lua`, after the plugin's `require` line:

```lua
rex.unbind("shift+cmd+e", "file_browser")
rex.bind("alt+cmd+e", "file_browser")
```

## Add a plugin

Create `plugins/NAME.lua`, using only lowercase letters, digits and
underscores in the name. Its first line must be `-- rex-plugins: NAME`: the
installer won't overwrite a file without it.
