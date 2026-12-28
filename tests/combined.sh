#!/bin/sh
# Exercise the combined dashboard with real input on an isolated Rex.
set -eu
cd "$(dirname "$0")/.."
umask 077
dir=$(mktemp -d /tmp/rex-combined.XXXXXXXX)
cleanup() {
  if [ -n "${server:-}" ]; then
    kill "$server" 2>/dev/null || :
    wait "$server" || :
  fi
  rm -r "$dir"
}
trap cleanup EXIT
trap 'exit 1' INT TERM
unset REX_BLOCK REX_CLIENT REX_SESSION
export HOME="$dir" XDG_CONFIG_HOME="$dir/config" XDG_STATE_HOME="$dir/state"
export REX_CONFIG="$dir/init.lua" REX_SERVER="unix://$dir/sock"
cp plugins/agents.lua lib/agents_*.lua "$dir/"
echo 'require("agents").setup{notify=false,transcripts=false}' > "$REX_CONFIG"
rex server run --listen "$REX_SERVER" --state-dir "$dir/server" --restore=false \
  --config "$REX_CONFIG" > "$dir/log" 2>&1 &
server=$!

test_rex() { rex -S "$REX_SERVER" --autostart=false "$@"; }
action() {
  block=$1
  shift
  test_rex 'do' -s work -b "$block" --json "$@"
}
capture() { test_rex capture -s work -b "$1" --trim > "$dir/screen"; }
wait_for_text() {
  limit=$(( $(date +%s) + 8 ))
  while [ "$(date +%s)" -lt "$limit" ]; do
    capture "$1"
    if grep -Eq "$2" "$dir/screen"; then return; fi
    sleep 0.1
  done
  echo "Missing '$2' in $1" >&2
  cat "$dir/screen" >&2
  grep -v ' INFO ' "$dir/log" | tail -n 20 >&2
  exit 1
}
keys() { test_rex send-key -s work -b "$pane" "$@"; }
resize() { test_rex block call -s work -b "$pane" resize "{\"columns\":$1,\"rows\":$2}" >/dev/null; }
click() {
  test_rex api call -s work block.event \
    "{\"block_id\":\"$pane\",\"event\":{\"type\":\"mouse\",\"payload\":{\"action\":\"press\",\"button\":\"left\",\"x\":$1,\"y\":$2}}}" >/dev/null
}
limit=$(( $(date +%s) + 8 ))
until test_rex block types --json 2>/dev/null | grep -q 'thehumanworks.agents.dashboard'; do
  if [ "$(date +%s)" -ge "$limit" ]; then cat "$dir/log" >&2; exit 1; fi
  sleep 0.1
done
agent=$(test_rex new --json -c "$dir" --shell=none work -- sh -c \
  'printf "\033]7501;state=idle:app=codex:msg=VGVzdA==\007"; cat' |
  sed -n 's/.*"\(block:[^"]*\)".*/\1/p')
limit=$(( $(date +%s) + 8 ))
until action "$agent" agents_list | grep -Fq codex; do
  [ "$(date +%s)" -lt "$limit" ] || exit 1
  sleep 0.1
done
action "$agent" agents_send to=user 'text=Ship beta?' >/dev/null

# It opens in its own tab, and only once.
pane=$(action "$agent" agents_open_dashboard | tr -d '"')
test "$(action "$agent" agents_open_dashboard | tr -d '"')" = "$pane"
test "$(test_rex window ls -s work --json | grep -c '"window_id"')" = 2

# Both sides are on the same rows. Keys go to the inbox first.
resize 130 30
wait_for_text "$pane" 'Inbox .*1 needs you.*│ +Agents .*1 needs you'
wait_for_text "$pane" 'codex.* → You.*│.*codex'
wait_for_text "$pane" 'Tab Agents.*│ *Tab or click to use this side'
keys enter
wait_for_text "$pane" 'Type your reply'
test_rex send -s work -b "$pane" 'After QA'
wait_for_text "$pane" 'After QA'
keys enter
wait_for_text "$agent" 'After QA'
wait_for_text "$pane" 'Inbox .*0 need you.*│'

# Tab moves to the agents, where typing starts a message to the agent.
keys tab
wait_for_text "$pane" 'Tab or click to use this side *│ *Tab Inbox'
test_rex send -s work -b "$pane" 'Start the docs'
wait_for_text "$pane" '│.*Start the docs'
keys enter
wait_for_text "$agent" 'Start the docs'

# A click uses the side it lands on. Row 30 has each side's buttons.
wait_for_text "$pane" 'Tab or click to use this side *│ *Tab Inbox'
click 5 1
wait_for_text "$pane" 'Tab Agents.*│ *Tab or click to use this side'
click 90 1
wait_for_text "$pane" 'Tab or click to use this side *│ *Tab Inbox'

# The side in use and the inbox view survive a reload of the plugin.
keys shift+tab
wait_for_text "$pane" 'Nothing needs you'
test_rex config reload >/dev/null
sleep 1
wait_for_text "$pane" 'Tab or click to use this side *│ *Tab Inbox'
wait_for_text "$pane" 'Nothing needs you'

# Narrow and tall is one above the other. Small shows one side and two tabs.
resize 50 40
wait_for_text "$pane" '^─────'
grep -q 'Inbox ' "$dir/screen" && grep -q 'Agents ' "$dir/screen"
resize 40 20
wait_for_text "$pane" '^ Inbox +Agents'
if grep -q 'Nothing needs you' "$dir/screen"; then echo 'Both sides in a small pane' >&2; exit 1; fi
keys tab
wait_for_text "$pane" 'Nothing needs you'
echo "Isolated combined dashboard passed"
