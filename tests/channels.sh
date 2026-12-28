#!/bin/sh
# Exercise channels between synthetic agents in real terminals on an isolated Rex.
set -eu
cd "$(dirname "$0")/.."
umask 077
dir=$(mktemp -d /tmp/rex-channels.XXXXXXXX)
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
# A session name also names its agent's pane variable: api, web, docs.
action() {
  session=$1
  shift
  eval "block=\$$session"
  test_rex 'do' -s "$session" -b "$block" --json "$@"
}
screen() { eval "test_rex capture -s $1 -b \"\$$1\" --trim --unwrap" > "$dir/screen"; }
wait_for_text() {
  limit=$(( $(date +%s) + 20 ))
  while [ "$(date +%s)" -lt "$limit" ]; do
    screen "$1"
    if grep -Fq "$2" "$dir/screen"; then return; fi
    sleep 0.1
  done
  echo "Missing '$2' in $1" >&2
  cat "$dir/screen" >&2
  tail -n 20 "$dir/log" >&2
  exit 1
}
never_text() {
  screen "$1"
  if grep -Fq "$2" "$dir/screen"; then echo "'$2' reached $1" >&2; exit 1; fi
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
limit=$(( $(date +%s) + 8 ))
until test_rex block types --json 2>/dev/null | grep -q 'thehumanworks.agents.inbox'; do
  if [ "$(date +%s)" -ge "$limit" ]; then cat "$dir/log" >&2; exit 1; fi
  sleep 0.1
done

# Each line typed into an agent's pane that starts with "state=" is its new
# status, so the test can make it busy or idle. Everything else is echoed.
cat > "$dir/agent" <<'SH'
printf '\033]7501;state=idle:app=%s\007' "$1"
while IFS= read -r line; do
  case $line in
    state=*) printf '\033]7501;%s:app=%s\007' "$line" "$1" ;;
    *) printf '%s\n' "$line" ;;
  esac
done
SH
start_agent() {
  test_rex new --json -c "$dir" --shell=none "$1" -- sh "$dir/agent" "$2" | sed -n 's/.*"\(block:[^"]*\)".*/\1/p'
}
api=$(start_agent api codex)
web=$(start_agent web claude-code)
docs=$(start_agent docs opencode)
for session in api web docs; do
  limit=$(( $(date +%s) + 8 ))
  until action "$session" agents_list | grep -Fq '"you": true'; do
    if [ "$(date +%s)" -ge "$limit" ]; then echo "$session has no agent" >&2; exit 1; fi
    sleep 0.1
  done
done

action api agents_join channel=refunds >/dev/null
action api agents_send channel=refunds 'text=Early plan' | grep -Fq 'No other agent'
action web agents_join channel=refunds | grep -Fq '"posts": 1'
action web agents_read channel=refunds | grep -Fq 'Early plan'
never_text web 'Early plan'

# A post wakes the members only.
action api agents_send channel=refunds 'text=Schema changed' | grep -Fq '"status": "delivered"'
wait_for_text web 'Schema changed'
wait_for_text web 'every member of channel #refunds'
never_text docs 'Schema changed'
never_text api 'Schema changed'

# An outsider is refused. After joining, a named post wakes only that agent.
refuse 'takes new messages only' docs agents_send to=claude 'text=Interrupting'
refuse "aren't in #refunds" docs agents_read channel=refunds
never_text web 'Interrupting'
action docs agents_join channel=refunds >/dev/null
action docs agents_send channel=refunds to=codex 'text=Only for codex' >/dev/null
wait_for_text api 'Only for codex'
never_text web 'Only for codex'
action web agents_read channel=refunds | grep -Fq 'Only for codex'
action docs agents_send to=claude 'text=Direct to claude' >/dev/null
wait_for_text web 'Direct to claude'
never_text api 'Direct to claude'

# Membership survives a reload, which clears the plugin's memory.
test_rex config reload >/dev/null
limit=$(( $(date +%s) + 8 ))
until action web agents_list 2>/dev/null | grep -Fq refunds; do
  if [ "$(date +%s)" -ge "$limit" ]; then echo 'Membership was lost' >&2; exit 1; fi
  sleep 0.1
done

# A busy member gets the posts once it is idle.
test_rex send -s web -b "$web" --submit 'state=working'
sleep 0.5
action api agents_send channel=refunds 'text=While busy one' | grep -Fq 'delivered to 1 of 2'
action api agents_send channel=refunds 'text=While busy two' >/dev/null
wait_for_text docs 'While busy two'
never_text web 'While busy'
test_rex send -s web -b "$web" --submit 'state=idle'
wait_for_text web 'While busy two'
wait_for_text web 'While busy one'

# The user posts to the channel from the Inbox.
inbox=$(action api agents_open_inbox | tr -d '"')
test_rex block call -s api -b "$inbox" resize '{"columns":120,"rows":30}' >/dev/null
test_rex send-key -s api -b "$inbox" ctrl+f
test_rex send -s api -b "$inbox" '#refunds'
test_rex send-key -s api -b "$inbox" enter
limit=$(( $(date +%s) + 8 ))
until test_rex capture -s api -b "$inbox" --trim > "$dir/screen" && grep -Fq 'Post to every member' "$dir/screen"; do
  if [ "$(date +%s)" -ge "$limit" ]; then cat "$dir/screen" >&2; exit 1; fi
  sleep 0.1
done
grep -Fq 'In #refunds' "$dir/screen"
test_rex send -s api -b "$inbox" 'User says go'
test_rex send-key -s api -b "$inbox" enter
for session in api web docs; do wait_for_text "$session" 'User says go'; done

# Leaving, and an agent that exits, end membership.
action docs agents_leave channel=refunds >/dev/null
action api agents_send channel=refunds 'text=After docs left' >/dev/null
wait_for_text web 'After docs left'
never_text docs 'After docs left'
test_rex block close -s web "$web" >/dev/null
action api agents_send channel=refunds 'text=Alone' | grep -Fq 'No other agent'
echo "Isolated channels passed"
