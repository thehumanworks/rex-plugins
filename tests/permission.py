"""Verify the exact payload handed back to Claude, including fallbacks."""

import json
import runpy
import subprocess
from types import SimpleNamespace
from unittest.mock import patch

hook = runpy.run_path("hooks/rex-agents.py")
permission = {
    "hook_event_name": "PermissionRequest",
    "session_id": "session",
    "tool_name": "Bash",
    "tool_input": {"command": "printf 'hello'"},
}
question = {
    "question": "Where?",
    "options": [{"label": "Here"}, {"label": "There", "description": "远处"}],
    "multiSelect": False,
}
ask = {
    **permission,
    "tool_name": "AskUserQuestion",
    "tool_input": {"questions": [question], "metadata": {"source": "example"}},
}


def exchange(event, n, stale=False):
    requests = []

    def invoke(command, **kwargs):
        args = json.loads(kwargs["input"])
        assert "hello" not in " ".join(command)
        assert command[command.index("-b") + 1] == "block:one"
        if args["op"] == "open":
            requests.append(args)
            return SimpleNamespace(stdout='{"waiting":true}')
        assert args["op"] == "poll" and args["request"] == requests[0]["request"]
        return SimpleNamespace(
            stdout=json.dumps(
                {"request": "other" if stale else args["request"], "n": n}
            )
        )

    with (
        patch.object(subprocess, "run", invoke),
        patch("time.sleep"),
        patch("signal.signal"),
    ):
        result = hook["run"](event, "block:one", "rex")
        if result:
            output = result["hookSpecificOutput"]
            assert output["hookEventName"] == "PermissionRequest"
            return output["decision"]
        return None


assert exchange(permission, 1) == {"behavior": "allow"}
assert exchange(permission, 2) == {"behavior": "deny"}
assert exchange(ask, 2) == {
    "behavior": "allow",
    "updatedInput": {**ask["tool_input"], "answers": {"Where?": "There"}},
}
assert not exchange(permission, 1, stale=True)
for bad in (0, 3, True, "1", None):
    assert not exchange(permission, bad)
for questions in (
    [],
    [question, question],
    [{**question, "multiSelect": True}],
    [{**question, "options": [{"label": "A"}, {"label": "A"}]}],
):
    assert not exchange({**ask, "tool_input": {"questions": questions}}, 1)
assert not exchange({**permission, "tool_name": "ExitPlanMode"}, 1)
assert not exchange({**permission, "tool_input": {"command": "a" * 17000}}, 1)
assert not exchange({**permission, "hook_event_name": "PreToolUse"}, 1)
assert "\u202e" not in hook["display"]("text\u202e")
print("Claude hook decisions passed")
