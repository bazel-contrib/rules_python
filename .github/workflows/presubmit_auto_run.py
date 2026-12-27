#!/usr/bin/env python3
"""Applies the presubmit-auto-run label to fork PRs from trusted authors.

Reads the GitHub Actions pull_request_target JSON event payload from
GITHUB_EVENT_PATH (expecting repository.full_name and pull_request metadata)
and adds the `presubmit-auto-run` label via `gh api` when the PR comes from
a fork authored by an OWNER, MEMBER, COLLABORATOR, or explicitly allowed user.

Usage:
  GH_TOKEN=<token> GITHUB_EVENT_PATH=<event.json> \
    ./.github/workflows/presubmit_auto_run.py
"""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys

_PRESUBMIT_AUTO_RUN_LABEL = "presubmit-auto-run"
_TRUSTED_AUTHOR_ASSOCIATIONS = frozenset(
    {
        # keep-sorted start
        "COLLABORATOR",
        "MEMBER",
        "OWNER",
        # keep-sorted end
    }
)
# Additional GitHub accounts allowed to skip manual Buildkite approval, mapped
# from login to immutable numeric GitHub user ID. Both login (case-insensitive)
# and user ID must match so a renamed or re-registered handle fails closed.
_TRUSTED_USERS: dict[str, int] = {
    login.lower(): user_id
    for login, user_id in {
        # keep-sorted start case=no
        "fweikert": 12609729,
        "Wyverald": 453203,
        # keep-sorted end
    }.items()
}

_REPO_RE = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_.][A-Za-z0-9_.-]*\Z")
_CONTROL_CHARS_RE = re.compile(r"(?:\x1b\[[0-9;?]*[ -/]*[@-~]|[\x00-\x1f\x7f-\x9f])")


def _sanitize_log_value(value: object) -> str:
    """Strips ANSI escape sequences and control characters before logging."""
    return _CONTROL_CHARS_RE.sub("", str(value or ""))


def _load_event_data() -> dict[str, object]:
    """Loads the GitHub Actions JSON event payload from GITHUB_EVENT_PATH."""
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


def _validate_repo(repo: object) -> str | None:
    """Returns validated owner/name repo slug, or None if invalid."""
    if not isinstance(repo, str):
        return None
    if not _REPO_RE.fullmatch(repo):
        return None
    owner, name = repo.split("/", 1)
    if ".." in owner or ".." in name or name == ".":
        return None
    return repo


def _validate_pr_number(raw: object) -> int | None:
    """Returns a positive integer PR number, or None if invalid."""
    if isinstance(raw, bool) or not isinstance(raw, int) or raw <= 0:
        return None
    return raw


def _get_repo_full_name(repo_obj: object) -> str | None:
    """Extracts a non-empty repository full_name from a PR head/base object."""
    if not isinstance(repo_obj, dict):
        return None
    full_name = repo_obj.get("full_name")
    if not isinstance(full_name, str) or not full_name.strip():
        return None
    return full_name.strip()


def _is_fork_pr(pr_data: dict[str, object]) -> bool:
    """Returns whether the pull request originates from a fork repository."""
    base = pr_data.get("base")
    head = pr_data.get("head")
    if not isinstance(base, dict) or not isinstance(head, dict):
        return False

    base_full_name = _get_repo_full_name(base.get("repo"))
    if not base_full_name:
        return False

    if "repo" not in head:
        return False
    head_repo = head.get("repo")
    if head_repo is None:
        # A deleted head repository belongs to a fork PR.
        return True
    head_full_name = _get_repo_full_name(head_repo)
    if not head_full_name:
        return False

    return head_full_name.lower() != base_full_name.lower()


def _has_presubmit_auto_run_label(pr_data: dict[str, object]) -> bool:
    """Returns whether the pull request already carries presubmit-auto-run."""
    labels_data = pr_data.get("labels")
    if not isinstance(labels_data, list):
        return False
    return any(
        isinstance(label, dict) and label.get("name") == _PRESUBMIT_AUTO_RUN_LABEL
        for label in labels_data
    )


def _get_user_login(pr_data: dict[str, object]) -> str | None:
    """Extracts the PR author's GitHub login, or None if missing/non-string."""
    user_data = pr_data.get("user")
    if not isinstance(user_data, dict):
        return None
    raw_login = user_data.get("login")
    return raw_login if isinstance(raw_login, str) else None


def _get_user_id(pr_data: dict[str, object]) -> int | None:
    """Extracts the PR author's GitHub user ID, or None if missing/non-int."""
    user_data = pr_data.get("user")
    if not isinstance(user_data, dict):
        return None
    raw_id = user_data.get("id")
    # bool subclasses int in Python (True == 1), so reject it explicitly.
    if isinstance(raw_id, bool) or not isinstance(raw_id, int):
        return None
    return raw_id


def _is_trusted_author(pr_data: dict[str, object]) -> bool:
    """Returns whether the PR author is trusted by association or allowlist."""
    raw_assoc = pr_data.get("author_association")
    if (
        isinstance(raw_assoc, str)
        and raw_assoc.strip().upper() in _TRUSTED_AUTHOR_ASSOCIATIONS
    ):
        return True
    user_login = _get_user_login(pr_data)
    user_id = _get_user_id(pr_data)
    if user_login is None or user_id is None:
        return False
    return _TRUSTED_USERS.get(user_login.lower()) == user_id


def _add_presubmit_auto_run_label(repo: str, pr_number: int) -> None:
    """Adds the presubmit-auto-run label to a PR via the GitHub REST API."""
    validated_repo = _validate_repo(repo)
    validated_pr = _validate_pr_number(pr_number)
    if not validated_repo or not validated_pr:
        raise ValueError("Invalid repository or pull request number.")
    subprocess.run(
        [
            "gh",
            "api",
            "--method=POST",
            "--header=Accept: application/vnd.github+json",
            "--header=X-GitHub-Api-Version: 2022-11-28",
            f"--raw-field=labels[]={_PRESUBMIT_AUTO_RUN_LABEL}",
            "--",
            f"/repos/{validated_repo}/issues/{validated_pr}/labels",
        ],
        check=True,
    )


def process_pull_request() -> int:
    """Applies presubmit-auto-run to trusted-author fork PRs."""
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

    repo_data = event.get("repository")
    raw_repo = repo_data.get("full_name") if isinstance(repo_data, dict) else None
    repo = _validate_repo(raw_repo)
    pr_number = _validate_pr_number(pr_data.get("number"))

    if not repo:
        pr_context = f" for PR #{pr_number}" if pr_number else ""
        print(
            "::error::Invalid or missing 'repository.full_name'"
            f"{pr_context}: '{_sanitize_log_value(raw_repo)}'."
        )
        return 1

    if not pr_number:
        print(
            "::error::Invalid or missing 'pull_request.number'"
            f" in repository '{repo}':"
            f" '{_sanitize_log_value(pr_data.get('number'))}'."
        )
        return 1

    if not _is_fork_pr(pr_data):
        print(f"Skipping PR #{pr_number}: not a fork pull request.")
        return 0

    if _has_presubmit_auto_run_label(pr_data):
        print(
            f"Skipping PR #{pr_number}: already has label"
            f" '{_PRESUBMIT_AUTO_RUN_LABEL}'."
        )
        return 0

    safe_login = _sanitize_log_value(_get_user_login(pr_data))
    user_id = _get_user_id(pr_data)
    safe_assoc = _sanitize_log_value(pr_data.get("author_association"))

    if not _is_trusted_author(pr_data):
        print(
            f"Skipping PR #{pr_number}: author '{safe_login}'"
            f" (id: {user_id}, association: '{safe_assoc}') is not trusted."
        )
        return 0

    _add_presubmit_auto_run_label(repo=repo, pr_number=pr_number)
    print(
        f"Added '{_PRESUBMIT_AUTO_RUN_LABEL}' label to PR #{pr_number}"
        f" for trusted author '{safe_login}'"
        f" (id: {user_id}, association: '{safe_assoc}')."
    )
    return 0


def _main() -> None:
    sys.exit(process_pull_request())


if __name__ == "__main__":
    _main()
