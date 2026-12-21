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

import shutil
import subprocess


def format_line(title: str, message: str) -> str:
    """Formats a notification as one line with its message lines joined.

    Args:
        title: Notification title.
        message: Notification body; may span lines.

    Returns:
        `=== <title> === ` followed by the non-blank message lines, stripped and
        joined with ` | `.
    """
    lines = []
    for line in message.splitlines():
        stripped = line.strip()
        if stripped:
            lines.append(stripped)
    return f"=== {title} === " + " | ".join(lines)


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
        conv_id: Antigravity conversation ID to notify. Without it, or without
            `agentapi` on `PATH`, the message goes to stdout.
        check: Raise when `agentapi` fails instead of printing the message
            and returning False.

    Returns:
        True if `agentapi` delivered the message, False otherwise.

    Raises:
        subprocess.CalledProcessError: If `check` is set and `agentapi` fails.
    """
    if not conv_id or shutil.which("agentapi") is None:
        print(format_line(title, message), flush=True)
        return False
    cmd = ["agentapi", "send-message", f"--title={title}", conv_id, message]
    if not check:
        if subprocess.run(cmd).returncode == 0:
            return True
        # Keep the notification when `agentapi` cannot deliver it.
        print(format_line(title, message), flush=True)
        return False
    try:
        subprocess.run(cmd, capture_output=True, text=True, check=True)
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
