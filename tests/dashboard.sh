#!/bin/sh
# Exercise the real blocks, input handlers and message store on an isolated Rex.
set -eu
cd "$(dirname "$0")/.."
umask 077
dir=$(mktemp -d /tmp/rex-dashboard.XXXXXXXX)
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

test_rex() {
  rex -S "$REX_SERVER" --autostart=false "$@"
}
action() {
  block=$1
  shift
  test_rex 'do' -s dashboard -b "$block" --json "$@"
}
wait_for_text() {
  limit=$(( $(date +%s) + 8 ))
  while [ "$(date +%s)" -lt "$limit" ]; do
    test_rex capture -s dashboard -b "$1" --trim > "$dir/screen"
    if grep -Fq "$2" "$dir/screen"; then return; fi
    sleep 0.1
  done
  echo "Missing '$2' in $1" >&2
  cat "$dir/screen" >&2
  tail -n 20 "$dir/log" >&2
  exit 1
}
refuse() {
  reason=$1
  shift
  if action "$@" > "$dir/reply" 2>&1 || ! grep -Fq "$reason" "$dir/reply"; then
    echo "Expected refusal: $reason" >&2
    cat "$dir/reply" >&2
    exit 1
  fi
}
check_messages() {
  action "$inbox" -e "local ms = rex.json.decode(rex.fs.read(os.getenv('XDG_STATE_HOME') .. '/rex-agents/messages.json')).messages
$1"
}
limit=$(( $(date +%s) + 8 ))
until test_rex block types --json 2>/dev/null | grep -q 'thehumanworks.agents.inbox'; do
  if [ "$(date +%s)" -ge "$limit" ]; then cat "$dir/log" >&2; exit 1; fi
  sleep 0.1
done

# The terminal reports an idle agent and echoes received messages, without
# starting an actual agent or querying an external model.
agent=$(test_rex new --json -c "$dir" --shell=none dashboard -- sh -c \
  'printf "\033]7501;state=idle:app=codex:msg=VGVzdA==\007"; cat' |
  sed -n 's/.*"\(block:[^"]*\)".*/\1/p')
test -n "$agent"

# The palette leaves out actions with a required argument. Only the three that
# open a pane belong there, and agents still run the others without it.
test_rex actions --json > "$dir/actions"
python3 - "$dir/actions" <<'PY'
import json, sys
found = json.load(open(sys.argv[1]))
found = found if isinstance(found, list) else found["actions"]
shown = {a["name"] for a in found
         if a["name"].startswith("agents_") and not (a.get("args") or {}).get("required")}
assert shown == {"agents_open_dashboard", "agents_open_inbox", "agents_open_list"}, shown
PY
action "$agent" agents_list | grep -Fq codex
action "$agent" agents_inbox | grep -Fq 'No messages'
list=$(action "$agent" agents_open_list | tr -d '"')
test_rex block call -s dashboard -b "$list" resize '{"columns":120,"rows":30}' >/dev/null
wait_for_text "$list" codex
action "$agent" agents_send to=user 'text=Ship beta?' >/dev/null
inbox=$(action "$agent" agents_open_inbox | tr -d '"')
test_rex block call -s dashboard -b "$inbox" resize '{"columns":120,"rows":30}' >/dev/null
wait_for_text "$inbox" 'Ship beta?'
refuse 'only the user' "$agent" agents_user op=send "payload={\"to\":\"$agent\",\"text\":\"forged\"}"
test_rex send -s dashboard -b "$inbox" 'Wait for QA'
wait_for_text "$inbox" 'Wait for QA'
test_rex send-key -s dashboard -b "$inbox" enter
wait_for_text "$agent" 'Wait for QA'
reply=$(check_messages '
  assert(#ms == 2 and ms[1].read and ms[2].read)
  assert(ms[2].from == "user" and ms[2].to == ms[1].from and ms[2].thread == ms[1].id)
  assert(ms[2].text == "Wait for QA")
  return ms[2].id' | tr -d '"')

# A new question arrives in the same thread while the user is composing.
action "$agent" agents_send reply_to="$reply" 'text=Publish notes?' >/dev/null
wait_for_text "$inbox" 'Publish notes?'
test_rex send -s dashboard -b "$inbox" 'Notes only'
wait_for_text "$inbox" 'Notes only'
action "$agent" agents_send reply_to="$reply" 'text=Ship stable?' >/dev/null
wait_for_text "$inbox" 'Ship stable?'
test_rex send-key -s dashboard -b "$inbox" enter
wait_for_text "$inbox" 'changed'
old=$(check_messages 'return ms[3].id' | tr -d '"')
refuse 'question changed' "$inbox" agents_user op=send "payload={\"reply_to\":\"$old\",\"text\":\"stale\"}"
check_messages 'assert(#ms == 4 and not ms[3].read and not ms[4].read)' >/dev/null

# On a phone-sized screen, skip to another request from the same agent,
# then mark it done. The original thread's draft must come back intact.
test_rex send-key -s dashboard -b "$inbox" ctrl+u esc
test_rex block call -s dashboard -b "$inbox" resize '{"columns":40,"rows":24}' >/dev/null
test_rex send-key -s dashboard -b "$inbox" tab
wait_for_text "$inbox" 'Needs you'
test_rex send-key -s dashboard -b "$inbox" enter
wait_for_text "$inbox" 'Ship stable?'
test_rex send -s dashboard -b "$inbox" 'Hold stable'
wait_for_text "$inbox" 'Hold stable'
action "$agent" agents_send to=user 'text=Update docs?' >/dev/null
test_rex send-key -s dashboard -b "$inbox" ctrl+r
wait_for_text "$inbox" '2 need'
test_rex send-key -s dashboard -b "$inbox" ctrl+n
wait_for_text "$inbox" 'Update docs?'
if grep -Fq 'Hold stable' "$dir/screen"; then echo 'Draft moved to another request' >&2; exit 1; fi
test_rex send-key -s dashboard -b "$inbox" ctrl+d
wait_for_text "$inbox" 'Hold stable'
check_messages 'assert(#ms == 5 and not ms[4].read and ms[5].read)' >/dev/null

# Clear archives the answered conversation, not the one that needs a reply.
# It stays on disk, in the Archived view, and can be restored.
test_rex send-key -s dashboard -b "$inbox" esc esc tab tab tab tab
test_rex block call -s dashboard -b "$inbox" resize '{"columns":120,"rows":30}' >/dev/null
wait_for_text "$inbox" 'Update docs?'
wait_for_text "$inbox" 'Ctrl+L clear'
test_rex send-key -s dashboard -b "$inbox" ctrl+l
wait_for_text "$inbox" 'Archived 1 conversation'
if grep -Fq 'Update docs?' "$dir/screen"; then echo 'Archived conversation is still listed' >&2; exit 1; fi
grep -Fq 'Ship stable?' "$dir/screen"
check_messages 'assert(#ms == 5 and ms[5].archived and not ms[1].archived and not ms[4].archived)' >/dev/null
test_rex send-key -s dashboard -b "$inbox" tab tab tab tab
wait_for_text "$inbox" 'Update docs?'
wait_for_text "$inbox" ' Restore '
test_rex send-key -s dashboard -b "$inbox" ctrl+d
wait_for_text "$inbox" 'Nothing archived'
check_messages 'assert(#ms == 5 and not ms[5].archived)' >/dev/null

# After 30 days an archived conversation moves to the archive file. It can be
# read in the Archived view, but no longer restored. A damaged line is skipped.
python3 - "$dir/state/rex-agents" <<'PY'
import json, sys, time
path = sys.argv[1] + "/messages.json"
data = json.load(open(path))
old = {"id": "old1", "thread": "old1", "turn": 1, "from": "gone", "to": "user", "read": True,
       "sent": int(time.time()) - 31 * 86400, "archived": True, "text": "Rename the \"repo\"?\nSecond line"}
data["messages"].insert(0, old)
json.dump(data, open(path, "w"))
open(sys.argv[1] + "/archive.jsonl", "w").write("{damaged\n")
PY
action "$agent" agents_send to=user 'text=Newest question' >/dev/null
check_messages 'assert(#ms == 6 and ms[1].id ~= "old1")' >/dev/null
test_rex send-key -s dashboard -b "$inbox" ctrl+r
wait_for_text "$inbox" 'Second line'
if grep -Fq ' Restore ' "$dir/screen"; then echo 'Offered to restore stored history' >&2; exit 1; fi
test_rex send-key -s dashboard -b "$inbox" tab
wait_for_text "$inbox" 'Newest question'
if grep -Fq 'Rename the' "$dir/screen"; then echo 'Stored history is in the main view' >&2; exit 1; fi
test_rex send-key -s dashboard -b "$inbox" tab
newest=$(check_messages 'assert(ms[6].text == "Newest question"); return ms[6].id' | tr -d '"')
action "$inbox" agents_user op=done "payload={\"thread\":\"$newest\",\"expected\":\"$newest\"}" >/dev/null

# A terminal with a matching Claude screen alone must never receive a key.
chooser=$(test_rex new --json --shell=none -c "$dir" chooser -- sh -c '
  stty -icanon -echo min 1
  printf "\033]7501;state=blocked:kind=permission:app=claude-code\007"
  printf "%s\n" "───────────────────────────────" " Bash command" "  make test" "" \
    " Do you want to proceed?" " ❯ 1. Yes" "   2. No" "" " tab to amend · esc to cancel"
  dd bs=1 count=1 of="$1" 2>/dev/null
  sleep 60' sh "$dir/choice" | sed -n 's/.*"\(block:[^"]*\)".*/\1/p')
wait_for_text "$list" claude
# The list shares the pending question's editor. Wheel navigation must
# change its recipient and draft together, then restore the original pair.
wheel() {
  test_rex api call -s dashboard block.event \
    "{\"block_id\":\"$list\",\"event\":{\"type\":\"wheel\",\"payload\":{\"delta_y\":$1,\"x\":1,\"y\":4}}}" >/dev/null
}
wait_for_text "$list" 'Hold stable'
wheel 1
wait_for_text "$list" 'Open the agent pane'
if grep -Fq 'Hold stable' "$dir/screen"; then echo 'Draft moved to another agent' >&2; exit 1; fi
wheel -1
wait_for_text "$list" 'Hold stable'

test_rex send-key -s dashboard -b "$list" ctrl+f
test_rex send -s dashboard -b "$list" claude
test_rex send-key -s dashboard -b "$list" enter ctrl+p
wait_for_text "$list" 'Open the agent pane'

start_hook() {
  REX_BLOCK="$chooser" python3 -I hooks/rex-agents.py < "$dir/event" > "$dir/decision" &
  hook=$!
  wait_for_text "$list" 'Choose to review'
  test_rex send-key -s dashboard -b "$list" ctrl+p
  wait_for_text "$list" 'Read before choosing'
}
cat > "$dir/event" <<'JSON'
{"hook_event_name":"PermissionRequest","session_id":"abc","tool_name":"Bash","tool_input":{"command":"make test"}}
JSON
start_hook
wait_for_text "$list" 'make test'
test_rex send-key -s dashboard -b "$list" 2
wait "$hook"
python3 -c 'import json,sys; assert json.load(sys.stdin) == {"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny"}}}' < "$dir/decision"
wait_for_text "$list" 'Open the agent pane'
start_hook
test_rex send-key -s dashboard -b "$list" 1
wait "$hook"
python3 -c 'import json,sys; assert json.load(sys.stdin)["hookSpecificOutput"]["decision"] == {"behavior":"allow"}' < "$dir/decision"
wait_for_text "$list" 'Open the agent pane'
# Cancel while armed. The same command in a later invocation gets a new ID.
start_hook
kill -TERM "$hook"
wait "$hook"
test ! -s "$dir/decision"
wait_for_text "$list" 'Open the agent pane'
test ! -s "$dir/choice"
echo "Isolated dashboard passed"
