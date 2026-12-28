#!/bin/sh
# Keep the user's Rex server and Claude settings out of this test.
set -eu
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -r "$dir"' EXIT
export HOME="$dir/home" REX_CONFIG="$dir/rex/init.lua" PATH="$dir/bin:$PATH"
export CLAUDE_CONFIG_DIR="$HOME/Claude's settings"
mkdir -p "$dir/bin" "$CLAUDE_CONFIG_DIR" "$dir/src/plugins" "$dir/src/hooks"
printf '%s\n' '#!/bin/sh' 'exit 0' > "$dir/bin/rex"
chmod +x "$dir/bin/rex"
cp install.sh "$dir/src/"
cp plugins/agents.lua "$dir/src/plugins/"
cp hooks/configure.py hooks/rex-agents.py "$dir/src/hooks/"
cd "$dir/src"
hook="$CLAUDE_CONFIG_DIR/hooks/rex-agents.py"
settings="$CLAUDE_CONFIG_DIR/settings.json"
unset REX_BLOCK
chmod u+w hooks/rex-agents.py
printf '\nimport sys\nprint(sys.flags.isolated)\n' >> hooks/rex-agents.py
cat > "$dir/original" <<'JSON'
{
  "theme": "dark",
  "hooks": {
    "PermissionRequest": [{"matcher":"Read","hooks":[{"type":"command","command":"example"}]}],
    "Stop": [{"hooks":[{"type":"command","command":"another"}]}]
  }
}
JSON
cp "$dir/original" "$dir/dotfiles.json"
ln -s "$dir/dotfiles.json" "$settings"
chmod 640 "$settings"
./install.sh agents
cmp "$dir/original" "$settings"
test ! -e "$hook"
./install.sh --claude-hook agents
cmp hooks/rex-agents.py "$hook"
cp "$settings" "$dir/installed"
./install.sh --claude-hook agents
cmp "$dir/installed" "$settings"
python3 -I - "$settings" "$dir/original" <<'PY'
import json, os, stat, subprocess, sys
from pathlib import Path
path, original = map(Path, sys.argv[1:])
assert stat.S_IMODE(path.stat().st_mode) == 0o640
data = json.loads(path.read_text())
handler, = data['hooks']['PermissionRequest'].pop()['hooks']
assert data == json.loads(original.read_text())
assert handler['type'] == 'command' and handler['timeout'] == 300
assert not handler.get('async')
assert subprocess.check_output(handler['command'], shell=True, cwd=os.environ['HOME']) == b'1\n'
PY

# Refresh managed code without editing settings, even after manual opt-out.
echo '# v2' >> hooks/rex-agents.py
cp "$dir/original" "$settings"
./install.sh agents
cmp hooks/rex-agents.py "$hook"
cmp "$dir/original" "$settings"
./install.sh --claude-hook agents
./install.sh --uninstall agents
test ! -e "$hook"
test -L "$settings"
python3 -I - "$settings" "$dir/original" <<'PY'
import json, sys
from pathlib import Path
actual, expected = [json.loads(Path(p).read_text()) for p in sys.argv[1:]]
assert actual == expected
PY

# A user-edited registration still needs its script.
./install.sh --claude-hook agents
sed 's/"timeout": 300/"timeout": 60/' "$settings" > "$dir/custom"
cp "$dir/custom" "$settings"
./install.sh --uninstall agents
cmp "$dir/custom" "$settings"
cmp hooks/rex-agents.py "$hook"
rm "$hook"

# Never overwrite malformed settings or take over a custom script.
echo '{oops' > "$settings"
if ./install.sh --claude-hook agents; then exit 1; fi
test "$(cat "$settings")" = '{oops'
test ! -e "$hook"
cp "$dir/original" "$settings"
echo 'custom' > "$hook"
if ./install.sh --claude-hook agents; then exit 1; fi
./install.sh agents
./install.sh --uninstall agents
test "$(cat "$hook")" = custom
cmp "$dir/original" "$settings"
cp "$dir/installed" "$settings"
./install.sh --uninstall agents
test "$(cat "$hook")" = custom
if grep -q 'rex-agents.py' "$settings"; then exit 1; fi

# The default location works in a fresh Claude Code profile.
unset CLAUDE_CONFIG_DIR
mkdir -p "$HOME/.claude"
./install.sh --claude-hook agents
rm "$HOME/.claude/hooks/rex-agents.py"
./install.sh --uninstall agents
test "$(cat "$HOME/.claude/settings.json")" = '{}'

# Missing Python and Claude should explain the missing prerequisite.
mkdir "$dir/limited"
for tool in dirname mkdir basename; do ln -s "$(command -v "$tool")" "$dir/limited/$tool"; done
if PATH="$dir/limited" ./install.sh --claude-hook agents 2>"$dir/error"; then exit 1; fi
grep -q python3 "$dir/error"
if PATH="$dir/limited" CLAUDE_CONFIG_DIR="$dir/missing" ./install.sh --claude-hook agents 2>"$dir/error"; then exit 1; fi
grep -q 'Claude Code not found' "$dir/error"
echo "Claude Code hook installer tests passed"
