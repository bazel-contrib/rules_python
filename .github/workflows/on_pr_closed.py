#!/usr/bin/env python3
"""Routes closed/merged PR events to release and backport workflows.

Reads the GitHub Actions pull_request_target JSON event payload from
GITHUB_EVENT_PATH (expecting repository.full_name and pull_request metadata
including merged, number, base.ref, and labels), queries PR comments via
`gh pr view` when needed, and writes `command` (and `pr_number` when
dispatching) to GITHUB_OUTPUT.

Usage:
  GH_TOKEN=<token> GITHUB_EVENT_PATH=<event.json> GITHUB_OUTPUT=<out.txt> \
    ./.github/workflows/on_pr_closed.py
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys

# LINT.IfChange(backport_comment_auth)
_ALLOWED_AUTHOR_ASSOCIATIONS = frozenset(
    {
        # keep-sorted start
        "COLLABORATOR",
        "MEMBER",
        "OWNER",
        # keep-sorted end
    }
)
_BACKPORT_ALLOWED_USERS = frozenset(
    {
        # keep-sorted start
        "gholms",
        # keep-sorted end
    }
)
# LINT.ThenChange(//.github/workflows/on_comment.py:backport_comment_auth)

# LINT.IfChange(backport_command_re)
_BACKPORT_COMMAND_RE = re.compile(
    r"^[ \t]*/backport(?:[ \t]|\r?$)",
    re.MULTILINE | re.IGNORECASE,
)
# LINT.ThenChange(//dev/release/on_pr_merged.py:backport_command_re)

# LINT.IfChange(pr_closed_labels)
_RELEASE_PREPARED_LABEL = "release-prepared"
_SYNC_CHANGELOG_LABEL = "type: sync-changelog"
# LINT.ThenChange(//dev/release/gh.py:pr_closed_labels)

_LABEL_TO_COMMAND = {
    # keep-sorted start
    _RELEASE_PREPARED_LABEL: "complete-prepare",
    _SYNC_CHANGELOG_LABEL: "complete-sync-changelog",
    # keep-sorted end
}

_REPO_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_.][A-Za-z0-9_.-]*\Z")
_CONTROL_CHARS_RE = re.compile(r"(?:\x1b\[[0-9;?]*[ -/]*[@-~]|[\x00-\x1f\x7f-\x9f])")


def _sanitize_log_value(value: object) -> str:
    """Strips ANSI escape sequences and control characters before logging.

    Args:
        value: Untrusted value to format for GitHub Actions logs.

    Returns:
        Sanitized single-line string safe for `::error::` commands.
    """
    return _CONTROL_CHARS_RE.sub("", str(value or ""))


def _load_event_data() -> dict[str, object]:
    """Loads the GitHub Actions JSON event payload from GITHUB_EVENT_PATH.

    Returns:
        Parsed JSON object from `$GITHUB_EVENT_PATH`.
    """
    event_path = os.environ.get("GITHUB_EVENT_PATH")
    if not event_path:
        raise ValueError("GITHUB_EVENT_PATH environment variable is not set.")
    try:
        with open(event_path, encoding="utf-8") as f:
            data = json.load(f)
    except (OSError, ValueError) as exc:
        exc.add_note(f"Failed to load GitHub event payload from {event_path!r}.")
        raise
    if not isinstance(data, dict):
        raise ValueError(
            f"Expected JSON object in {event_path!r}, got {type(data).__name__}."
        )
    return data


def _write_github_output(key: str, value: str) -> None:
    """Appends a key=value entry to $GITHUB_OUTPUT when configured.

    Args:
        key: Output variable name.
        value: Output variable value.
    """
    path = os.environ.get("GITHUB_OUTPUT")
    if path:
        with open(path, "a", encoding="utf-8") as f:
            f.write(f"{key}={value}\n")


def _validate_repo(repo: object) -> str | None:
    """Validates an owner/name repository slug fail-closed.

    Args:
        repo: Candidate repository slug from event data or environment.

    Returns:
        Validated `owner/name` string, or None if invalid.
    """
    if not isinstance(repo, str):
        return None
    if not _REPO_RE.fullmatch(repo):
        return None
    owner, name = repo.split("/", 1)
    if ".." in owner or ".." in name or name == ".":
        return None
    return repo


def _extract_pr_number(
    event: dict[str, object], pr_data: dict[str, object]
) -> int | None:
    """Extracts and validates a positive integer PR number from event data.

    Args:
        event: Top-level GitHub webhook payload.
        pr_data: `pull_request` dictionary from the webhook payload.

    Returns:
        Positive integer PR number, or None if missing or invalid.
    """
    raw = pr_data.get("number")
    if raw is None:
        raw = event.get("number")
    if isinstance(raw, bool) or not isinstance(raw, int) or raw <= 0:
        return None
    return raw


def _is_main_base_branch(pr_data: dict[str, object]) -> bool:
    """Returns whether the PR targets the `main` branch (fail-closed).

    Args:
        pr_data: `pull_request` dictionary from the webhook payload.

    Returns:
        True only when `pull_request.base.ref == "main"`.
    """
    base = pr_data.get("base")
    return isinstance(base, dict) and base.get("ref") == "main"


def _extract_pr_labels(pr_data: dict[str, object]) -> set[str]:
    """Extracts label names from `pull_request.labels`.

    Args:
        pr_data: `pull_request` dictionary from the webhook payload.

    Returns:
        Set of label name strings attached to the PR.
    """
    labels_data = pr_data.get("labels")
    if not isinstance(labels_data, list):
        return set()
    labels: set[str] = set()
    for label in labels_data:
        if isinstance(label, dict) and isinstance(label.get("name"), str):
            labels.add(label["name"])
    return labels


def _is_authorized_backport_comment(comment: dict[str, object]) -> bool:
    """Returns whether a PR comment author is authorized to trigger backports.

    Args:
        comment: Comment dictionary returned by `gh pr view --json=comments`.

    Returns:
        True if the commenter's association or login is allowlisted.
    """
    assoc = comment.get("authorAssociation")
    if isinstance(assoc, str) and assoc.strip().upper() in _ALLOWED_AUTHOR_ASSOCIATIONS:
        return True
    author = comment.get("author")
    login = author.get("login") if isinstance(author, dict) else None
    return isinstance(login, str) and login in _BACKPORT_ALLOWED_USERS


def _check_pr_has_backport_comment(repo: str, pr_number: int) -> bool:
    """Checks whether a PR has an authorized `/backport` comment.

    Args:
        repo: Validated `owner/name` repository slug.
        pr_number: Positive integer pull request number.

    Returns:
        True if an authorized comment contains a line-anchored `/backport`.
    """
    cmd = [
        "gh",
        "pr",
        "view",
        "--json=comments",
        f"--repo={repo}",
        "--",
        str(pr_number),
    ]
    res = subprocess.run(cmd, capture_output=True, text=True, check=True)
    try:
        data = json.loads(res.stdout or "{}")
    except ValueError as exc:
        exc.add_note(f"Invalid JSON from `gh pr view` for PR #{pr_number} in {repo}.")
        raise
    if not isinstance(data, dict):
        raise ValueError(
            f"Unexpected `gh pr view` payload type for PR #{pr_number}:"
            f" {type(data).__name__}."
        )

    comments = data.get("comments")
    if not isinstance(comments, list):
        return False

    for comment in comments:
        if not isinstance(comment, dict):
            continue
        if not _is_authorized_backport_comment(comment):
            continue
        raw_body = comment.get("body")
        body = raw_body if isinstance(raw_body, str) else ""
        if _BACKPORT_COMMAND_RE.search(body):
            return True
    return False


def _select_command(repo: str, pr_number: int, labels: set[str]) -> str:
    """Selects the downstream command to route for a merged PR.

    Args:
        repo: Validated `owner/name` repository slug.
        pr_number: Positive integer pull request number.
        labels: Label names on the merged pull request.

    Returns:
        Command name to emit (`complete-sync-changelog`, `complete-prepare`,
        `process-backports`, or `none`).
    """
    for label, command in _LABEL_TO_COMMAND.items():
        if label in labels:
            return command
    if _check_pr_has_backport_comment(repo, pr_number):
        return "process-backports"
    return "none"


def process_pr_closed() -> int:
    """Processes a closed PR event and writes routing outputs to GITHUB_OUTPUT.

    Returns:
        Process exit status (0 on success or clean skip, 1 on error).
    """
    try:
        event = _load_event_data()
    except (OSError, ValueError) as exc:
        notes = getattr(exc, "__notes__", ())
        detail = "; ".join([str(exc), *notes]) if notes else str(exc)
        print(f"::error::{_sanitize_log_value(detail)}")
        return 1

    pr_data = event.get("pull_request")
    if not isinstance(pr_data, dict):
        print("::error::Event payload is missing 'pull_request' data.")
        return 1

    if pr_data.get("merged") is not True:
        _write_github_output("command", "none")
        return 0

    if not _is_main_base_branch(pr_data):
        _write_github_output("command", "none")
        return 0

    pr_number = _extract_pr_number(event, pr_data)
    if pr_number is None:
        print(
            "::error::Invalid or missing 'pull_request.number':"
            f" '{_sanitize_log_value(pr_data.get('number'))}'."
        )
        return 1

    repo_data = event.get("repository")
    raw_repo = (
        repo_data.get("full_name")
        if isinstance(repo_data, dict)
        else os.environ.get("GITHUB_REPOSITORY")
    )
    if not raw_repo:
        raw_repo = os.environ.get("GITHUB_REPOSITORY")
    repo = _validate_repo(raw_repo)
    if not repo:
        print(
            f"::error::Invalid or missing repository slug for PR #{pr_number}:"
            f" '{_sanitize_log_value(raw_repo)}'."
        )
        return 1

    labels = _extract_pr_labels(pr_data)
    try:
        command = _select_command(repo, pr_number, labels)
    except subprocess.CalledProcessError as exc:
        stderr = _sanitize_log_value(exc.stderr or exc.stdout)
        print(
            f"::error::Failed to query comments for PR #{pr_number} in {repo}"
            f" (exit {exc.returncode}): {stderr}"
        )
        return 1
    except ValueError as exc:
        notes = getattr(exc, "__notes__", ())
        detail = "; ".join([str(exc), *notes]) if notes else str(exc)
        print(f"::error::{_sanitize_log_value(detail)}")
        return 1

    _write_github_output("command", command)
    if command != "none":
        _write_github_output("pr_number", str(pr_number))
    return 0


def _main() -> None:
    sys.exit(process_pr_closed())


if __name__ == "__main__":
    _main()
