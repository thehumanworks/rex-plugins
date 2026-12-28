#!/bin/sh
# Start synthetic agents in channels, as an agent and as the user, on an isolated Rex.
set -eu
cd "$(dirname "$0")/.."
umask 077
dir=$(mktemp -d /tmp/rex-spawn.XXXXXXXX)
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
export REX_CONFIG="$dir/init.lua" REX_SERVER="unix://$dir/sock" SHELL=/bin/sh
mkdir "$dir/my project"
project=$(cd "$dir/my project" && pwd -P)
cp plugins/agents.lua lib/agents_*.lua "$dir/"
# It saves its arguments and folder, then echoes what is typed.
cat > "$dir/agent" <<'SH'
printf '%s' "$2" > "$HOME/prompt.$1"
pwd > "$HOME/cwd.$1"
printf '\033]7501;state=idle:app=%s\007' "$1"
cat
SH
# The real codex runs commands with another pane's REX_BLOCK.
mkdir "$dir/bin"
cat > "$dir/bin/codex" <<'SH'
#!/bin/sh
printf '%s\n' "$@" > "$HOME/args.codex"
for last; do :; done
exec sh "$HOME/agent" codex "$last"
SH
cat > "$dir/bin/pi" <<'SH'
#!/bin/sh
case $1 in
  --help) echo '  --thinking <level>             Set thinking level: off, low, high' ;;
  --list-models) printf 'provider  model  context  max-out  thinking  images\nlab  big  1M  1K  yes  no\nlab  tiny  1M  1K  no  no\n' ;;
  *) printf '%s\n' "$@" > "$HOME/args.pi"; for last; do :; done; exec sh "$HOME/agent" pi "$last" ;;
esac
SH
chmod +x "$dir/bin/codex" "$dir/bin/pi"
mkdir "$dir/.codex"
export CODEX_HOME="$dir/.codex"
cat > "$CODEX_HOME/models_cache.json" <<'JSON'
{"models":[
  {"slug":"test-large","visibility":"list","supported_reasoning_levels":[{"effort":"low"},{"effort":"ultra"}]},
  {"slug":"test-hidden","visibility":"hide","supported_reasoning_levels":[]},
  {"slug":"test-small","visibility":"list","supported_reasoning_levels":[{"effort":"low"}]}]}
JSON
settings() {
  cat > "$REX_CONFIG" <<LUA
require("agents").setup{notify=false,transcripts=false,spawn={$1
  agents={codex={"$dir/bin/codex"},pi={"$dir/bin/pi"},claude=false,silent={"sleep","60"}}}}
LUA
}
settings 'per_channel=3,total=4,'
rex server run --listen "$REX_SERVER" --state-dir "$dir/server" --restore=false \
  --config "$REX_CONFIG" > "$dir/log" 2>&1 &
server=$!

test_rex() { rex -S "$REX_SERVER" --autostart=false "$@"; }
action() {
  block=$1
  shift
  test_rex 'do' -s work -b "$block" --json "$@"
}
fail() {
  echo "$1" >&2
  grep -v ' INFO ' "$dir/log" | tail -n 20 >&2
  exit 1
}
eventually() {
  what=$1
  shift
  limit=$(( $(date +%s) + 8 ))
  until "$@"; do
    [ "$(date +%s)" -lt "$limit" ] || fail "Timed out: $what"
    sleep 0.1
  done
}
shows() { test_rex capture -s work -b "$1" --trim --unwrap > "$dir/screen" && grep -Fq "$2" "$dir/screen"; }
has_agents() { test "$(action "$lead" agents_list | grep -c '"app"')" = "$1"; }
windows() { test_rex window ls -s work --json | grep -c '"window_id"'; }
refuse() {
  reason=$1
  shift
  before=$(windows)
  if action "$@" > "$dir/reply" 2>&1 || ! grep -Fq "$reason" "$dir/reply"; then
    cat "$dir/reply" >&2
    fail "Expected refusal: $reason"
  fi
  test "$(windows)" = "$before" || fail "Opened a pane despite: $reason"
}
full_id() { test_rex block ls -s work --json | sed -n "s/.*\"\(block:[^\"]*$1\)\".*/\1/p" | head -n 1; }
reload() {
  settings "$1"
  test_rex config reload >/dev/null
  eventually reload action "$lead" agents_list >/dev/null
}

limit=$(( $(date +%s) + 8 ))
until test_rex block types --json 2>/dev/null | grep -q 'thehumanworks.agents.dashboard'; do
  if [ "$(date +%s)" -ge "$limit" ]; then cat "$dir/log" >&2; exit 1; fi
  sleep 0.1
done
lead=$(test_rex new --json -c "$project" --shell=none work -- sh "$dir/agent" codex lead |
  sed -n 's/.*"\(block:[^"]*\)".*/\1/p')
eventually 'lead agent' has_agents 1
active=$(test_rex session inspect work --json | grep '"active_window_id"')

# Only a member can start one, from the allowed list, in a folder that exists.
refuse "aren't in #refunds" "$lead" agents_spawn channel=refunds text=x
action "$lead" agents_join channel=refunds >/dev/null
refuse 'no agent named sh' "$lead" agents_spawn channel=refunds app=sh text=x
refuse 'no agent named claude' "$lead" agents_spawn channel=refunds app=claude text=x
refuse 'no folder' "$lead" agents_spawn channel=refunds app=pi cwd=/no/such text=x
refuse 'full path' "$lead" agents_spawn channel=refunds app=pi cwd=src text=x
refuse 'text is empty' "$lead" agents_spawn channel=refunds app=pi 'text= '

# It starts in the background, in the same folder, and is a member at once.
cat > "$dir/args" <<'JSON'
{"channel":"refunds","app":"pi","name":"reviewer","text":"Review $(touch pwned) `the` \"API\"\nSecond line"}
JSON
action "$lead" agents_spawn --args - < "$dir/args" > "$dir/made"
grep -Fq '"status": "starting"' "$dir/made"
grep -Fq 'Also working in this folder' "$dir/made"
eventually 'prompt' test -s "$dir/prompt.pi"
grep -Fq 'Review $(touch pwned) `the` "API"' "$dir/prompt.pi"
grep -Fq 'Second line' "$dir/prompt.pi"
grep -Fq 'already a member' "$dir/prompt.pi"
test ! -e "$project/pwned"
test "$(cat "$dir/cwd.pi")" = "$project"
test "$(test_rex session inspect work --json | grep '"active_window_id"')" = "$active"
eventually 'started agent' has_agents 2
reviewer=$(full_id "$(sed -n 's/.*"id": "\(.*\)".*/\1/p' "$dir/made")")
action "$reviewer" agents_read channel=refunds | grep -Fq 'Started pi in'
action "$lead" agents_send to=reviewer 'text=Any news?' >/dev/null
eventually 'direct message' shows "$reviewer" 'Any news?'
action "$reviewer" agents_send channel=refunds 'text=All good' | grep -Fq '"status": "delivered"'
eventually 'post' shows "$lead" 'All good'

# Two requests at once can't pass the limit of 3. One that never reports a
# status still counts.
for i in 1 2 3; do
  action "$lead" agents_spawn channel=refunds app=silent "text=race $i" > "$dir/race.$i" 2>&1 &
  eval "race$i=$!"
done
for i in 1 2 3; do eval "wait \$race$i" || :; done
test "$(cat "$dir"/race.* | grep -c '"status": "starting"')" = 1 || { cat "$dir"/race.* >&2; fail 'Passed the limit'; }
test "$(cat "$dir"/race.* | grep -c 'has 3 agents')" = 2
refuse 'has 3 agents' "$lead" agents_spawn channel=refunds text=x

# The total of 4 covers every channel, and survives a reload.
action "$lead" agents_join channel=docs >/dev/null
action "$lead" agents_spawn channel=docs app=silent text=x >/dev/null
action "$lead" agents_spawn channel=docs app=silent text=x >/dev/null
reload 'per_channel=9,total=4,'
refuse 'started 4 agents' "$lead" agents_spawn channel=docs app=silent text=x
reload 'per_channel=9,total=9,by_agents=false,'
refuse "hasn't allowed" "$lead" agents_spawn channel=docs app=silent text=x

# The user has no limit, and can start the first agent in a new channel.
reload 'per_channel=1,total=1,by_agents=false,'
pane=$(action "$lead" agents_open_dashboard | tr -d '"')
test_rex block call -s work -b "$pane" resize '{"columns":130,"rows":30}' >/dev/null
eventually 'dashboard' shows "$pane" '+ Agent'
keys() { test_rex send-key -s work -b "$pane" "$@"; }
type_text() { test_rex send -s work -b "$pane" "$1"; }
keys ctrl+t
eventually 'form' shows "$pane" 'Start an agent in a channel'
keys up up up up up up ctrl+u
type_text 'Fresh Start'
keys enter enter enter enter ctrl+u
type_text "$dir/my project"
keys enter enter
type_text 'Write the notes'
rm "$dir/prompt.codex"
keys enter
eventually 'refusal' shows "$pane" 'a channel name has up to'
keys up up up up up up ctrl+u
type_text 'fresh'
keys enter enter enter enter enter enter enter
eventually 'start from the form' test -s "$dir/prompt.codex"
grep -Fq 'Write the notes' "$dir/prompt.codex"
grep -Fq 'Message from the user' "$dir/prompt.codex"
if grep -Fq '{{' "$dir/prompt.codex"; then fail 'The pane is missing from the prompt'; fi
command=$(sed -n "s/^- The user: \\(.*\\) agents_send.*/\\1/p" "$dir/prompt.codex")
eventually 'the given command to work' sh -c "REX_BLOCK=block:01a2b360-5617-7acc-8cfa-7b415f93b1fc; export REX_BLOCK
  $command agents_read channel=fresh | grep -Fq 'Write the notes'"
test "$(cat "$dir/cwd.codex")" = "$project"
eventually 'new channel' shows "$pane" '#fresh'
eventually 'third agent' has_agents 3

# The form lists what the programs say they have. A choice is saved as the
# default, with a worktree, and used the next time.
git_() { git -C "$1" -c user.name=t -c user.email=t@example.com "$2" "$3" "$4" "$5"; }
repo="$dir/repo here"
mkdir -p "$repo/src"
git init -q "$repo"
echo one > "$repo/src/file"
git -C "$repo" add .
git_ "$repo" commit -q -m first
repo=$(cd "$repo" && pwd -P)
trees="$repo.worktrees"
keys ctrl+t
eventually 'form again' shows "$pane" 'Start an agent in a channel'
eventually 'default agent' shows "$pane" '‹ codex ›'
keys up up up up
eventually 'the model list' shows "$pane" 'test-large'
if grep -Fq test-hidden "$dir/screen"; then fail 'Offered a hidden model'; fi
type_text large
eventually 'the search' shows "$pane" '‹ test-large ›'
keys tab right right
eventually 'its own effort level' shows "$pane" '‹ ultra ›'
keys tab ctrl+u
type_text "$repo/src"
keys tab right
eventually 'a name row' shows "$pane" 'optional, for the worktree'
keys ctrl+s
eventually 'saved' shows "$pane" 'Saved as the default'
keys tab
type_text 'api'
keys tab
type_text 'Fix the API'
rm "$dir/prompt.codex"
keys enter
eventually 'start in a worktree' test -s "$dir/prompt.codex"
test "$(cat "$dir/cwd.codex")" = "$trees/api/src"
test "$(git -C "$trees/api" branch --show-current)" = agents/api
printf '%s\n' --model test-large -c 'model_reasoning_effort="ultra"' > "$dir/expected"
head -n 4 "$dir/args.codex" | cmp - "$dir/expected"
grep -Fq "your own Git worktree of $repo, on the new branch agents/api" "$dir/prompt.codex"

# An agent gets the same defaults, survives a reload, and can change them.
reload ''
action "$lead" agents_join channel=trees >/dev/null
echo two > "$repo/src/file"
rm "$dir/args.codex" "$dir/args.pi"
action "$lead" agents_spawn channel=trees "cwd=$repo" text=x > "$dir/made"
grep -Fq '"app": "codex"' "$dir/made" && grep -Fq '"model": "test-large"' "$dir/made"
grep -Fq '"branch": "agents/trees-codex"' "$dir/made"
grep -Fq 'Uncommitted changes' "$dir/made"
test "$(cat "$trees/trees-codex/src/file")" = one
action "$lead" agents_spawn channel=trees "cwd=$repo" app=pi model=lab/big effort=high worktree=false text=x > "$dir/made"
if grep -Fq branch "$dir/made"; then fail 'Made a worktree that was turned off'; fi
eventually 'pi arguments' test -s "$dir/args.pi"
printf '%s\n' --model lab/big --thinking high > "$dir/expected"
head -n 4 "$dir/args.pi" | cmp - "$dir/expected"
action "$lead" agents_models app=pi | tr -d ' \n' | grep -Fq '{"efforts":[],"id":"lab/tiny"}' ||
  action "$lead" agents_models app=pi | tr -d ' \n' | grep -Fq '{"efforts":{},"id":"lab/tiny"}'

# Outside a repository it still starts, with a warning. A name that is taken
# starts nothing. Two unnamed ones at once get a worktree each.
reload 'per_channel=20,total=20,'
action "$lead" agents_spawn channel=trees "cwd=$project" app=silent worktree=true text=x > "$dir/made"
grep -Fq "isn't in a Git repository" "$dir/made" && grep -Fq '"status": "starting"' "$dir/made"
refuse 'named api already exists' "$lead" agents_spawn channel=trees "cwd=$repo" app=silent worktree_name=api text=x
refuse 'a worktree name has up to' "$lead" agents_spawn channel=trees "cwd=$repo" app=silent worktree_name=../x text=x
refuse "isn't a model name" "$lead" agents_spawn channel=trees "cwd=$repo" app=codex model=--yolo text=x
for i in 1 2 3; do
  action "$lead" agents_spawn channel=trees "cwd=$repo" app=silent text=x > "$dir/race.$i" 2>&1 &
  eval "race$i=$!"
done
for i in 1 2 3; do eval "wait \$race$i" || { cat "$dir/race.$i" >&2; fail 'A start at the same time failed'; }; done
test "$(cat "$dir"/race.? | grep '"branch"' | sort -u | grep -c 'agents/trees-silent')" = 3 || { cat "$dir"/race.? >&2; fail 'Shared a worktree'; }
empty="$dir/empty repo"
git init -q "$empty"
refuse "worktree couldn't be created" "$lead" agents_spawn channel=trees "cwd=$empty" app=silent worktree=true text=x
test ! -e "$empty.worktrees"

# Closing a pane makes room.
before=$(action "$lead" agents_list | grep -c '"app"')
test_rex block close -s work "$reviewer" >/dev/null
eventually 'closed' has_agents $((before - 1))
echo "Isolated agent starts passed"
