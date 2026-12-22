#!/usr/bin/env python3
"""Notifies the agent conversation that runs a skill script.

Antigravity delivers messages with `agentapi send-message`. Claude Code has no
such CLI: it watches the stdout of a running command with its Monitor tool,
which turns every stdout line into one notification. Without `agentapi` or a
conversation ID, `send_message` prints each message as one stdout line:

  === <title> === <line 1> | <line 2> | ...

Usage:
  import agent_notify

  agent_notify.send_message("CI Job Failed", "Job 'lint' failed.", conv_id)
"""

from __future__ import annotations

import re
import shutil
import subprocess

# Local loopback RPC to `agentapi` should complete quickly; cap at 15s so a
# stalled daemon cannot hang background CI monitors indefinitely.
_AGENTAPI_TIMEOUT_SECONDS = 15

_ANSI_ESCAPE_RE = re.compile(
    r"\x1b(?:[_\]][^\x07\x1b]*(?:\x07|\x1b\\)|[@-Z\\-_]|\[[0-?]*[ -/]*[@-~])"
)
_CONTROL_CHAR_RE = re.compile(r"[\x00-\x1f\x7f-\x9f]")


def _sanitize_single_line(text: str) -> str:
    """Strips ANSI escape sequences and C0/C1 control characters from `text`."""
    cleaned = _ANSI_ESCAPE_RE.sub("", text)
    cleaned = cleaned.replace("\r", " ").replace("\n", " ").replace("\t", " ")
    return _CONTROL_CHAR_RE.sub("", cleaned).strip()


def format_line(title: str, message: str) -> str:
    """Formats a notification as one line with its message lines joined.

    Strips ANSI escape sequences and C0/C1 control characters from `title` and
    `message` so the output stays a single plain-text line.

    Args:
        title: Notification title.
        message: Notification body; may span lines.

    Returns:
        `=== <title> === ` followed by the non-blank message lines, stripped and
        joined with ` | `.
    """
    safe_title = _sanitize_single_line(title)
    lines = []
    for line in message.splitlines():
        stripped = _sanitize_single_line(line)
        if stripped:
            lines.append(stripped)
    return f"=== {safe_title} === " + " | ".join(lines)


def send_message(
    title: str,
    message: str,
    conv_id: str | None = None,
    *,
    check: bool = False,
) -> bool:
    """Sends `message` to a conversation, or prints it as one stdout line.

    Args:
        title: Notification title.
        message: Notification body.
        conv_id: Antigravity conversation ID to notify. Without it (or without
            `agentapi` on `PATH` when `check` is False), the message goes to
            stdout.
        check: Raise when `conv_id` is set and `agentapi` is missing, times out,
            or fails instead of printing the message and returning False.

    Returns:
        True if `agentapi` delivered the message, False otherwise.

    Raises:
        FileNotFoundError: If `conv_id` and `check` are set and `agentapi` is
            not on `PATH`.
        subprocess.CalledProcessError: If `check` is set and `agentapi` fails.
        subprocess.TimeoutExpired: If `check` is set and `agentapi` times out.
    """
    if not conv_id:
        print(format_line(title, message), flush=True)
        return False
    if shutil.which("agentapi") is None:
        if check:
            raise FileNotFoundError(
                f"'agentapi' is not on PATH; cannot notify conversation {conv_id}."
            )
        print(format_line(title, message), flush=True)
        return False
    cmd = ["agentapi", "send-message", f"--title={title}", "--", conv_id, message]
    if not check:
        try:
            res = subprocess.run(cmd, timeout=_AGENTAPI_TIMEOUT_SECONDS)
            if res.returncode == 0:
                return True
        except subprocess.TimeoutExpired:
            pass
        # Keep the notification when `agentapi` cannot deliver it.
        print(format_line(title, message), flush=True)
        return False
    try:
        subprocess.run(
            cmd,
            capture_output=True,
            text=True,
            check=True,
            timeout=_AGENTAPI_TIMEOUT_SECONDS,
        )
    except subprocess.CalledProcessError as e:
        e.add_note(
            "==================== STDOUT BEGIN ====================\n"
            f"{e.stdout or ''}\n"
            "==================== STDOUT END ====================\n"
            "==================== STDERR BEGIN ====================\n"
            f"{e.stderr or ''}\n"
            "==================== STDERR END ===================="
        )
        raise
    return True
