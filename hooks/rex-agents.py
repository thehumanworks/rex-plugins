# rex-plugins: agents
"""Answer one Claude Code PermissionRequest. No stdout means use Claude's own UI."""

import json
import os
import secrets
import shutil
import signal
import subprocess
import sys
import time

MAX_INPUT = 64 * 1024
TIMEOUT = 285  # Leave time before Claude's 300-second hook deadline.


def display(value):
    # Escape embedded line breaks, direction overrides and other non-printing
    # characters. Show the actual arguments, never just a model's description.
    encoded = json.dumps(value, ensure_ascii=False, indent=2)
    return "".join(
        c if c.isprintable() or c == "\n" else ascii(c)[1:-1] for c in encoded
    )


def prompt(event):
    tool = event.get("tool_name")
    data = event.get("tool_input")
    if (
        event.get("hook_event_name") != "PermissionRequest"
        or not isinstance(tool, str)
        or not tool
        or not isinstance(data, dict)
        or not event.get("session_id")
        or tool in ("ExitPlanMode", "EnterPlanMode", "Monitor")
    ):
        return None
    heading = f"Tool {display(tool)}\nDirectory {display(event.get('cwd'))}"
    if event.get("mcp_server"):
        heading += "\nServer " + display(event["mcp_server"])
    if tool != "AskUserQuestion":
        return heading + "\n" + display(data), ["Allow once", "Deny"], None
    questions = data.get("questions")
    if not isinstance(questions, list) or len(questions) != 1 or "answers" in data:
        return None
    question = questions[0]
    if not isinstance(question, dict) or question.get("multiSelect") is not False:
        return None
    text, options = question.get("question"), question.get("options")
    if (
        not isinstance(text, str)
        or not text
        or not isinstance(options, list)
        or not 2 <= len(options) <= 4
    ):
        return None
    labels = [o.get("label") for o in options if isinstance(o, dict)]
    if (
        len(labels) != len(options)
        or any(not isinstance(s, str) or not s.strip() for s in labels)
        or len(set(labels)) != len(labels)
    ):
        return None
    # Keep the complete original input in this invocation for updatedInput.
    answers = []
    for option in options:
        label = display(option["label"])
        for key in ("description", "preview"):
            if option.get(key):
                label += " · " + display(option[key])
        answers.append(label)
    return heading + "\n" + display(text), answers, text


def decision(event, question, index):
    if question is None:
        answer = {"behavior": "allow" if index == 1 else "deny"}
    else:
        data = event["tool_input"]
        label = data["questions"][0]["options"][index - 1]["label"]
        answer = {
            "behavior": "allow",
            "updatedInput": {**data, "answers": {question: label}},
        }
    return {
        "hookSpecificOutput": {"hookEventName": "PermissionRequest", "decision": answer}
    }


def run(event, block, rex):
    prepared = prompt(event)
    if not prepared:
        return
    text, labels, question = prepared
    text += "\n\n" + "\n".join(f"{i}. {label}" for i, label in enumerate(labels, 1))
    if len(text.encode()) > 16384:
        return

    request = secrets.token_hex(16)
    command = [
        rex,
        "--autostart=false",
        "--timeout",
        "3s",
        "do",
        "-s",
        block,
        "-b",
        block,
        "agents_permission",
        "--json",
        "--args",
        "-",
    ]

    def call(op, **extra):
        args = {"op": op, "request": request, **extra}
        result = subprocess.run(
            command,
            input=json.dumps(args),
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            timeout=4,
            check=True,
        )
        return json.loads(result.stdout)

    # Claude normally sends SIGTERM on Esc. Stop accepting any response
    # immediately. A hard kill or lost connection is covered by the Rex lease.
    cancelled = False

    def cancel(signum, frame):
        nonlocal cancelled
        cancelled = True

    signal.signal(signal.SIGTERM, cancel)
    parent = os.getppid()
    deadline = time.monotonic() + TIMEOUT
    reply = call(
        "open",
        text=text,
        count=len(labels),
        kind="question" if question else "permission",
    )
    while reply == {"waiting": True}:
        if cancelled or time.monotonic() >= deadline or os.getppid() != parent:
            call("cancel")
            return
        time.sleep(0.75)
        if not cancelled:
            reply = call("poll")
    if not isinstance(reply, dict) or reply.get("request") != request:
        return
    n = reply.get("n")
    if (
        not cancelled
        and type(n) is int
        and 1 <= n <= len(labels)
        and time.monotonic() < deadline
        and os.getppid() == parent
    ):
        return decision(event, question, n)


def main():
    block = os.environ.get("REX_BLOCK", "")
    if not block.startswith("block:"):
        return
    rex = shutil.which("rex") or os.path.expanduser("~/.local/bin/rex")
    try:
        raw = sys.stdin.buffer.read(MAX_INPUT + 1)
        if len(raw) > MAX_INPUT:
            return
        event = json.loads(raw)
        if isinstance(event, dict):
            output = run(event, block, rex)
            if output:
                print(json.dumps(output))
    except (OSError, ValueError, RecursionError, subprocess.SubprocessError):
        # A missing server, reload or bad response grants nothing.
        return


if __name__ == "__main__":
    main()
