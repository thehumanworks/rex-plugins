#!/bin/sh
# Run a real action against a private Rex server and synthetic transcripts.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
d=$(mktemp -d /tmp/rex-context.XXXXXXXX)
cleanup() {
  if [ -n "${server:-}" ]; then kill "$server" 2>/dev/null || true; wait "$server" || true; fi
  rm -rf "$d"
}
trap cleanup EXIT
unset REX_BLOCK REX_CLIENT REX_SESSION
export HOME="$d" REX_SERVER="unix://$d/sock" REX_CONFIG="$d/init.lua"
export XDG_CONFIG_HOME="$d/config" XDG_STATE_HOME="$d/state"
export CLAUDE_CONFIG_DIR="$d/.claude" CODEX_HOME="$d/.codex"
repo="$d/sample repo"
worktree="$d/review changes"
git init -q "$repo"
git -C "$repo" -c user.name=Test -c user.email=test@example.com commit -q --allow-empty -m Initial
git -C "$repo" worktree add -qb review/topic "$worktree"
mkdir -p "$CLAUDE_CONFIG_DIR/projects/agent" "$CLAUDE_CONFIG_DIR/sessions" "$CODEX_HOME/sessions/2026/01/01"
cp "$root/lib/agents_context.lua" "$d/"
cat > "$REX_CONFIG" <<'LUA'
local context = require("agents_context")
local function write(path, data, mode)
  local f = assert(io.open(path, mode or "w"))
  assert(f:write(data))
  f:close()
end
rex.action{ name = "context_test", title = "Context fixture", args = { app = "string" }, run = function(ctx, args)
  local target = { session_id = ctx.session_id, block_id = ctx.block_id }
  local p = rex.block.call("com.superlogical.terminal", "process", target).foreground
  local function check(transcripts, state, task)
    local a = { app = args.app, block_id = ctx.block_id, session_id = ctx.session_id,
      pid = p.pid, state = state or "done", task = task }
    context.enrich({a}, { transcripts = transcripts })
    assert(a.repo == "sample repo" and a.worktree == "review changes" and a.branch == "review/topic", rex.json.encode(a))
    return a
  end

  local root = os.getenv("HOME")
  if args.app == "claude" then
    local file = root .. "/.claude/projects/agent/fixture.jsonl"
    write(root .. "/.claude/sessions/" .. p.pid .. ".json", '{"sessionId":"fixture"}')
    write(file, [=[
{"type":"user","message":{"content":"Original task"}}
{"type":"assistant","message":{"content":[{"type":"thinking","text":"secret"},{"type":"text","text":"Is it ready?"}]}}
{"type":"last-prompt","lastPrompt":"Original task"}
{"type":"system","subtype":"away_summary","content":"A short recap."}
]=])
    local a = check()
    assert(a.task == "Original task" and a.summary == "A short recap." and a.last == "Is it ready?", rex.json.encode(a))
    assert(a.question_id and a.question == a.last and check().question_id == a.question_id)
    local rows = {}
    for i = 1, 2 do
      rows[i] = { app = args.app, session_id = ctx.session_id, block_id = ctx.block_id, pid = p.pid, state = "done" }
    end
    context.enrich(rows, {})
    assert(not rows[1].task and not rows[2].question)
    assert(not check(true, "working").question)
    assert(check(true, "done", "My description").task == "My description")
    local private = check(false)
    assert(not private.task and not private.last and not private.question)
    write(file, '{"type":"user","message":{"content":"Original task"}}\n', "a")
    assert(not check().question)
    write(file, string.rep("x", 3*1024*1024) .. '\n{"type":"assistant","message":{"content":"Please choose a branch."}}\n{"truncated"', "a")
    local b = check()
    assert(b.task == a.task and b.question == "Please choose a branch." and b.question_id ~= a.question_id)
    write(root .. "/.claude/sessions/" .. p.pid .. ".json", '{"sessionId":"new-chat"}')
    assert(not check().last)
  else
    local path = root .. "/.codex/sessions/2026/01/01/rollout-2026-01-01-fixture.jsonl"
    write(path, rex.json.encode({ type = "session_meta", payload = { id = "fixture", cwd = p.cwd } }) .. "\n" .. [=[
{"type":"event_msg","payload":{"type":"user_message","message":"Fix this"}}
{"type":"event_msg","payload":{"type":"agent_message","message":"First attempt."}}
{"type":"event_msg","payload":{"item":{"type":"AgentMessage","content":[{"type":"Text","text":"Choose one?"}]}}}
]=])
    local a = check()
    assert(a.task == "Fix this" and a.last == "Choose one?" and a.question_id, rex.json.encode(a))
    write(path, '{"type":"event_msg","payload":{"item":{"type":"UserMessage","content":[{"type":"text","text":"Option A"}]}}}\n', "a")
    assert(not check().question)
    write(path, '{"type":"event_msg","payload":{"type":"task_complete","last_agent_message":"Completed."}}\n', "a")
    assert(check().last == "Completed.")
    local index = root .. "/.codex/session_index.jsonl"
    if rex.fs.exists(index) then
      write(index, '{"id":"duplicate","thread_name":"Fix this"}\n', "a")
      local ambiguous = check(true, "idle")
      assert(not ambiguous.task and not ambiguous.last and not ambiguous.question_id)
    end
  end
  return "Passed " .. args.app
end }
LUA

rex server run --listen "$REX_SERVER" --state-dir "$d/server" --restore=false --config "$REX_CONFIG" >"$d/log" 2>&1 &
server=$!
i=0
while [ ! -S "$d/sock" ]; do
  i=$((i+1)); if [ "$i" -gt 100 ]; then cat "$d/log"; exit 1; fi
  sleep 0.05
done
check_session() {
  name=$1
  app=$2
  shift 2
  block=$(rex new --json --shell=none -c "$worktree" "$name" -- "$@" | sed -n 's/.*"\(block:[^"]*\)".*/\1/p')
  test -n "$block"
  rex 'do' -s "$name" -b "$block" context_test app="$app"
}
check_session claude-test claude sleep 120
file="$CODEX_HOME/sessions/2026/01/01/rollout-2026-01-01-fixture.jsonl"
touch "$file"
check_session codex-test codex sh -c 'exec 4<"$1"; exec sleep 120' sh "$file"
echo '{"id":"fixture","thread_name":"Fix this"}' >"$CODEX_HOME/session_index.jsonl"
check_session codex-index codex sh -c 'printf "\033]2;sample repo | Fix this | Codex\007"; exec sleep 120'
