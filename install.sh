#!/bin/sh
# Installs Rex plugins the way Rex documents splitting its configuration:
# plugins/NAME.lua, and lib/NAME_*.lua if it has any, are copied beside init.lua,
# init.lua gets require("NAME"),
# and the server reloads. A plugin for agents also has skills/rex-NAME, which is
# copied to the agents set up on this machine. Run it again to update.
# https://www.superlogical.com/rex/docs/customize/config#splitting-configuration
set -eu

url=${REX_PLUGINS_URL:-https://github.com/thehumanworks/rex-plugins/archive/refs/heads/main.tar.gz}

die() { echo "rex-plugins: $*" >&2; exit 1; }

# From a checkout or the Nix package the plugins are beside this script. Piped
# into sh there is no script file, so download the repository.
case $0 in
  */install.sh | install.sh) src=$(cd "$(dirname "$0")" && pwd) ;;
  *)
    src=$(mktemp -d)
    trap 'rm -rf "$src"' EXIT
    curl -fsSL "$url" -o "$src/repo.tar.gz" || die "can't download $url"
    tar -xzf "$src/repo.tar.gz" -C "$src" --strip-components 1
    ;;
esac

usage() {
  echo "usage: install.sh [--uninstall | --claude-hook] PLUGIN..."
  echo "  --claude-hook  enable Claude Code permission requests for agents (needs python3)"
  echo "plugins:"
  for f in "$src"/plugins/*.lua; do echo "  $(basename "$f" .lua)"; done
}

uninstall=false
claude_hook=false
names=
for arg in "$@"; do
  case $arg in
    -h | --help) usage; exit 0 ;;
    --uninstall) uninstall=true ;;
    --claude-hook) claude_hook=true ;;
    *[!a-z0-9_]*) usage >&2; die "unknown argument: $arg" ;;
    *)
      [ -f "$src/plugins/$arg.lua" ] || { usage >&2; die "no plugin named $arg"; }
      names="$names $arg"
      ;;
  esac
done
[ -n "$names" ] || { usage >&2; exit 1; }
claude_home=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
if [ "$claude_hook" = true ]; then
  [ "$uninstall" = false ] || die "--uninstall removes the hook automatically. Omit --claude-hook."
  case " $names " in
    *" agents "*) ;;
    *) die "--claude-hook requires the agents plugin" ;;
  esac
  if [ ! -d "$claude_home" ] && ! command -v claude >/dev/null; then
    die "Claude Code not found. Set up Claude Code first or set CLAUDE_CONFIG_DIR to its directory."
  fi
fi

configure_hook() {
  script=$claude_home/hooks/rex-agents.py
  if [ "$uninstall" = true ]; then
    action=uninstall
    # Also clean up a registration whose script has gone missing.
    [ -f "$script" ] || grep -qsF 'rex-agents.py' "$claude_home/settings.json" || return 0
  elif [ "$claude_hook" = true ]; then
    action=install
  else
    [ -f "$script" ] || return 0
    action=update
  fi
  command -v python3 >/dev/null || die "python3 is required to $action the Claude Code hook"
  python3 -I "$src/hooks/configure.py" "$action" "$claude_home"
}

config=${REX_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/rex/init.lua}
dir=$(dirname "$config")
mkdir -p "$dir"
[ -e "$config" ] || : >"$config"
[ -w "$config" ] || die "$config is read-only. Copy the plugin beside it and add the require line where that file is managed."

# Every plugin starts with this line, so a file of yours is never replaced.
ours() { [ "$(head -n 1 "$1")" = "-- rex-plugins: $2" ]; }

# Where Claude Code, and Codex and most others, read skills.
skills() {
  for home in "$claude_home" "$HOME/.agents"; do
    [ -d "$home" ] || continue
    skill=$home/skills/rex-$1
    if [ -e "$skill" ] && ! grep -qs "Installed by rex-plugins" "$skill/SKILL.md"; then
      echo "left $skill alone: it is not from rex-plugins" >&2
    elif [ "$uninstall" = true ]; then
      rm -f "$skill/SKILL.md"
      if [ -d "$skill" ]; then rmdir "$skill" 2>/dev/null || echo "kept your other files in $skill"; fi
    else
      mkdir -p "$skill"
      cat "$src/skills/rex-$1/SKILL.md" >"$skill/SKILL.md"
      echo "installed its skill in $skill"
    fi
  done
}

for name in $names; do
  file=$dir/$name.lua
  line="require(\"$name\") -- rex-plugins"
  parts=
  for part in "$src/lib/${name}_"*.lua; do
    if [ -e "$part" ]; then parts="$parts $(basename "$part")"; fi
  done
  for f in "$name.lua" $parts; do
    if [ -e "$dir/$f" ] && ! ours "$dir/$f" "$name"; then
      die "$dir/$f is not from rex-plugins. Move it away first."
    fi
  done
  if [ "$name" = agents ]; then configure_hook; fi
  if [ "$uninstall" = true ]; then
    # Written through, not replaced: init.lua may be a link into dotfiles.
    rest=$(grep -vxF "$line" "$config" || true)
    printf '%s\n' "$rest" >"$config"
    rm -f "$file"
    for f in $parts; do rm -f "$dir/$f"; done
    echo "removed $name"
  else
    for f in $parts; do cat "$src/lib/$f" >"$dir/$f"; done
    cat "$src/plugins/$name.lua" >"$file"
    if ! grep -qxF "$line" "$config"; then
      # A last line without a newline would swallow ours.
      [ -z "$(tail -c 1 "$config")" ] || echo >>"$config"
      printf '%s\n' "$line" >>"$config"
    fi
    echo "installed $name in $dir"
  fi
  if [ -d "$src/skills/rex-$name" ]; then skills "$name"; fi
done

if ! command -v rex >/dev/null; then
  echo "rex is not on PATH here. Run: rex config reload"
elif ! report=$(rex config check "$config" 2>&1); then
  printf '%s\n' "$report" >&2
  die "the configuration has errors, so Rex was not reloaded"
elif ! rex config reload --autostart=false >/dev/null 2>&1; then
  echo "No Rex server took the reload. If one is running, run: rex config reload"
else
  echo "reloaded Rex"
fi
