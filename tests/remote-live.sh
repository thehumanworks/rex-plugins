#!/bin/sh
# Two isolated, short-lived Rex servers. No live panes, saved sessions or home.
set -eu
cd "$(dirname "$0")/.."
umask 077
dir=$(mktemp -d /tmp/rex-agents.XXXXXXXX)
pids=""
cleanup() {
  for pid in $pids; do kill "$pid" 2>/dev/null || :; done
  wait || :
  rm -rf "$dir"
}
trap cleanup EXIT
trap 'exit 1' INT TERM
unset REX_BLOCK REX_CLIENT REX_SERVER REX_CONFIG
export HOME="$dir" XDG_CONFIG_HOME="$dir/config" XDG_STATE_HOME="$dir/state"
mkdir -p "$dir/source" "$dir/target" "$dir/state/rex-agents"
cp plugins/agents.lua lib/agents_*.lua "$dir/target/"
cp plugins/agents.lua lib/agents_*.lua "$dir/source/"
printf '{"messages":[{"from":"pane","to":"user","sent":%s,"thread":"test","id":"q1","text":"Approve?"}]}' \
  "$(date +%s)" > "$dir/state/rex-agents/messages.json"

set_bridge() {
  printf 'require("agents").setup{bridge="%s", transcripts=false, notify=false}\n' "$1" > "$dir/target/init.lua"
}
set_bridge read
cat > "$dir/source/init.lua" <<'LUA'
local remote = require("agents_remote")
local host = "unix://" .. os.getenv("HOME") .. "/target/sock"
local settings = { remotes = { host }, notify = false, transcripts = false }
require("agents").setup(settings)
rex.action{ name = "inspect_fixture", title = "Inspect", run = function()
  local row = remote.collect(settings)[1]
  if row.stale then return { stale = row.problem } end
  local mode = row.readonly and "read" or "control"
  return { state = mode .. (row.messages[1].read and "-resolved" or "-waiting") }
end }
rex.action{ name = "reply_fixture", title = "Done", run = function()
  local result, err = remote.call(settings, host, {
    op = "done", payload = rex.json.encode({ thread = "test", expected = "q1" }),
  })
  return result or { error = err }
end }
LUA
for side in target source; do
  if [ "$side" = source ]; then export XDG_STATE_HOME="$dir/controller-state"; fi
  rex server run --config "$dir/$side/init.lua" --state-dir "$dir/$side/state" \
    --listen "unix://$dir/$side/sock" --restore=false > "$dir/$side/log" 2>&1 &
  pids="$pids $!"
  limit=$(( $(date +%s) + 8 ))
  until rex -S "unix://$dir/$side/sock" --autostart=false server status >/dev/null 2>&1; do
    [ "$(date +%s)" -lt "$limit" ] || { cat "$dir/$side/log" >&2; exit 1; }
  done
done
source_action() {
  rex -S "unix://$dir/source/sock" --autostart=false 'do' "$1" --json
}
await_snapshot() {
  limit=$(( $(date +%s) + 8 ))
  while [ "$(date +%s)" -lt "$limit" ]; do
    output=$(source_action inspect_fixture 2>&1) || continue
    case "$output" in
      *"\"$1\""*) return 0 ;;
    esac
  done
  printf 'Unexpected snapshot: %s\n' "$output" >&2
  cat "$dir/source/log" "$dir/target/log" >&2
  exit 1
}
await_snapshot read-waiting
source_action reply_fixture | grep -q 'is read-only'
set_bridge control
for side in target source; do
  rex -S "unix://$dir/$side/sock" --autostart=false config reload >/dev/null
done
await_snapshot control-waiting
source_action reply_fixture | grep -q '"ok": true'
await_snapshot control-resolved
# Drive a reply through the actual controller Inbox and both action gates.
target_rex() { rex -S "unix://$dir/target/sock" --autostart=false "$@"; }
controller_rex() { rex -S "unix://$dir/source/sock" --autostart=false "$@"; }
pane_id() { sed -n 's/.*"\(block:[^"]*\)".*/\1/p'; }
agent=$(target_rex new --json --shell=none -c "$dir" build -- sh -c \
  'printf "\033]7501;state=idle:app=codex:msg=VGVzdA==\007"; cat' | pane_id)
target_rex 'do' -s build -b "$agent" agents_send to=user "text=Remote question?" >/dev/null
anchor=$(controller_rex new --json --shell=none -c "$dir" review -- sleep 90 | pane_id)
inbox=$(controller_rex 'do' -s review -b "$anchor" agents_open_inbox --json | tr -d '"')
controller_rex block call -s review -b "$inbox" resize '{"columns":120,"rows":28}' >/dev/null
controller_rex send-key -s review -b "$inbox" ctrl+r
wait_for_text() {
  limit=$(( $(date +%s) + 14 ))
  until "$1" capture -s "$2" -b "$3" --trim > "$dir/screen" && grep -Fq "$4" "$dir/screen"; do
    if [ "$(date +%s)" -ge "$limit" ]; then cat "$dir/screen" >&2; exit 1; fi
    sleep 0.2
  done
}
wait_for_text controller_rex review "$inbox" 'Remote question?'
controller_rex send-key -s review -b "$inbox" up
controller_rex send -s review -b "$inbox" 'Remote answer'
controller_rex send-key -s review -b "$inbox" enter
wait_for_text target_rex build "$agent" 'Remote answer'
test ! -e "$dir/controller-state/rex-agents/messages.json"
echo "Isolated remote dashboard passed"
