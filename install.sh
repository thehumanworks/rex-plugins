#!/bin/sh
# Installs Rex plugins the way Rex documents splitting its configuration:
# plugins/NAME.lua is copied beside init.lua, init.lua gets require("NAME"),
# and the server reloads. Run it again to update.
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
  echo "usage: install.sh [--uninstall] PLUGIN..."
  echo "plugins:"
  for f in "$src"/plugins/*.lua; do echo "  $(basename "$f" .lua)"; done
}

uninstall=false
names=
for arg in "$@"; do
  case $arg in
    -h | --help) usage; exit 0 ;;
    --uninstall) uninstall=true ;;
    *[!a-z0-9_]*) usage >&2; die "unknown argument: $arg" ;;
    *)
      [ -f "$src/plugins/$arg.lua" ] || { usage >&2; die "no plugin named $arg"; }
      names="$names $arg"
      ;;
  esac
done
[ -n "$names" ] || { usage >&2; exit 1; }

config=${REX_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/rex/init.lua}
dir=$(dirname "$config")
mkdir -p "$dir"
[ -e "$config" ] || : >"$config"
[ -w "$config" ] || die "$config is read-only. Copy the plugin beside it and add the require line where that file is managed."

# Every plugin starts with this line, so a file of yours is never replaced.
ours() { [ "$(head -n 1 "$1")" = "-- rex-plugins: $2" ]; }

for name in $names; do
  file=$dir/$name.lua
  line="require(\"$name\") -- rex-plugins"
  if [ -e "$file" ] && ! ours "$file" "$name"; then
    die "$file is not from rex-plugins. Move it away first."
  fi
  if [ "$uninstall" = true ]; then
    # Written through, not replaced: init.lua may be a link into dotfiles.
    rest=$(grep -vxF "$line" "$config" || true)
    printf '%s\n' "$rest" >"$config"
    rm -f "$file"
    echo "removed $name"
  else
    cat "$src/plugins/$name.lua" >"$file"
    if ! grep -qxF "$line" "$config"; then
      # A last line without a newline would swallow ours.
      [ -z "$(tail -c 1 "$config")" ] || echo >>"$config"
      printf '%s\n' "$line" >>"$config"
    fi
    echo "installed $name in $dir"
  fi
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
