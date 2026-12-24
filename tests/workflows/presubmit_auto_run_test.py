"""Tests for .github/workflows/presubmit_auto_run.py and its workflow."""

from __future__ import annotations

import dataclasses
import json
from collections.abc import Sequence
from pathlib import Path

import presubmit_auto_run
import pytest
import yaml
from presubmit_auto_run import (
    _add_presubmit_auto_run_label,
    _main,
    process_pull_request,
)

from python.runfiles import runfiles


@pytest.fixture(name="gha_env", autouse=True)
def fixture_gha_env(tmp_path, monkeypatch) -> GitHubEventEnv:
    """Fixture configuring GITHUB_EVENT_PATH in a temporary directory."""
    event_file = tmp_path / "github_event.json"
    monkeypatch.setenv("GITHUB_EVENT_PATH", str(event_file))
    return GitHubEventEnv(event_file=event_file)


@pytest.fixture(name="mock_subprocess_run", autouse=True)
def fixture_mock_subprocess_run(mocker):
    """Fixture mocking subprocess.run with autospec for all tests."""
    return mocker.patch("presubmit_auto_run.subprocess.run", autospec=True)


def _assert_added_presubmit_auto_run_label(
    mock_run, *, repo: str, pr_number: int
) -> None:
    """Asserts gh api was called with long flags before `--` to add the label."""
    mock_run.assert_called_once_with(
        [
            "gh",
            "api",
            "--method=POST",
            "--header=Accept: application/vnd.github+json",
            "--header=X-GitHub-Api-Version: 2022-11-28",
            "--raw-field=labels[]=presubmit-auto-run",
            "--",
            f"/repos/{repo}/issues/{pr_number}/labels",
        ],
        check=True,
    )


@pytest.mark.parametrize(
    "association", ["OWNER", "MEMBER", "COLLABORATOR", " collaborator "]
)
def test_trusted_author_fork_pr_gets_labeled(gha_env, mock_subprocess_run, association):
    gha_env.set_event(
        pr_number=456,
        author_association=association,
        user_login="rickeylev",
    )

    assert process_pull_request() == 0
    _assert_added_presubmit_auto_run_label(
        mock_subprocess_run,
        repo="bazel-contrib/rules_python",
        pr_number=456,
    )


@pytest.mark.parametrize("user_login", ["Wyverald", "wyverald", "WYVERALD"])
@pytest.mark.parametrize("association", ["CONTRIBUTOR", "NONE", "", None])
def test_trusted_user_fork_pr_gets_labeled(
    gha_env, mock_subprocess_run, user_login, association
):
    gha_env.set_event(
        pr_number=456,
        author_association=association,
        user_login=user_login,
        user_id=453203,
    )

    assert process_pull_request() == 0
    _assert_added_presubmit_auto_run_label(
        mock_subprocess_run,
        repo="bazel-contrib/rules_python",
        pr_number=456,
    )


def test_trusted_user_in_repo_pr_skipped(gha_env, mock_subprocess_run):
    gha_env.set_event(
        pr_number=456,
        base_repo="bazel-contrib/rules_python",
        head_repo="bazel-contrib/rules_python",
        author_association="CONTRIBUTOR",
        user_login="Wyverald",
        user_id=453203,
    )

    assert process_pull_request() == 0
    mock_subprocess_run.assert_not_called()


def test_trusted_user_already_labeled_pr_skipped(gha_env, mock_subprocess_run):
    gha_env.set_event(
        pr_number=456,
        author_association="CONTRIBUTOR",
        user_login="Wyverald",
        user_id=453203,
        labels=("presubmit-auto-run",),
    )

    assert process_pull_request() == 0
    mock_subprocess_run.assert_not_called()


@pytest.mark.parametrize(
    "user_login",
    [" Wyverald", "Wyverald ", "Wyverald\n", "renamed-handle", "", None, 123],
)
def test_mismatched_username_with_trusted_id_skipped(
    gha_env, mock_subprocess_run, user_login
):
    gha_env.set_event(
        pr_number=456,
        author_association="CONTRIBUTOR",
        user_login=user_login,
        user_id=453203,
    )

    assert process_pull_request() == 0
    mock_subprocess_run.assert_not_called()


@pytest.mark.parametrize("user_id", [999999, True, "453203", None])
def test_mismatched_id_with_trusted_username_skipped(
    gha_env, mock_subprocess_run, user_id
):
    gha_env.set_event(
        pr_number=456,
        author_association="CONTRIBUTOR",
        user_login="Wyverald",
        user_id=user_id,
    )

    assert process_pull_request() == 0
    mock_subprocess_run.assert_not_called()


def test_bool_user_id_rejected_even_against_id_one(
    gha_env, monkeypatch, mock_subprocess_run, capsys
):
    monkeypatch.setitem(presubmit_auto_run._TRUSTED_USERS, "id-one-user", 1)
    gha_env.set_event(
        pr_number=456,
        author_association="CONTRIBUTOR",
        user_login="id-one-user",
        user_id=True,
    )

    assert process_pull_request() == 0
    mock_subprocess_run.assert_not_called()
    assert "id: None" in capsys.readouterr().out


@pytest.mark.parametrize(
    "association",
    [
        "CONTRIBUTOR",
        "FIRST_TIME_CONTRIBUTOR",
        "FIRST_TIMER",
        "MANNEQUIN",
        "NONE",
        "",
        None,
    ],
)
def test_untrusted_author_fork_pr_skipped(gha_env, mock_subprocess_run, association):
    gha_env.set_event(
        pr_number=456,
        author_association=association,
        user_login="external-user",
    )

    assert process_pull_request() == 0
    mock_subprocess_run.assert_not_called()


@pytest.mark.parametrize(
    "head_repo",
    ["bazel-contrib/rules_python", "BAZEL-CONTRIB/Rules_Python"],
)
def test_in_repo_pr_skipped_even_for_owner(gha_env, mock_subprocess_run, head_repo):
    gha_env.set_event(
        pr_number=456,
        base_repo="bazel-contrib/rules_python",
        head_repo=head_repo,
        author_association="OWNER",
    )

    assert process_pull_request() == 0
    mock_subprocess_run.assert_not_called()


def test_deleted_fork_repo_treated_as_fork(gha_env, mock_subprocess_run):
    gha_env.set_event(
        pr_number=456,
        head_repo=None,
        author_association="COLLABORATOR",
    )

    assert process_pull_request() == 0
    _assert_added_presubmit_auto_run_label(
        mock_subprocess_run,
        repo="bazel-contrib/rules_python",
        pr_number=456,
    )


def test_already_labeled_pr_skipped(gha_env, mock_subprocess_run):
    gha_env.set_event(
        pr_number=456,
        author_association="OWNER",
        labels=("gazelle", "presubmit-auto-run"),
    )

    assert process_pull_request() == 0
    mock_subprocess_run.assert_not_called()


def test_unset_event_path_fails_closed(monkeypatch, mock_subprocess_run, capsys):
    monkeypatch.delenv("GITHUB_EVENT_PATH", raising=False)

    assert process_pull_request() == 1
    mock_subprocess_run.assert_not_called()
    assert "GITHUB_EVENT_PATH" in capsys.readouterr().out


def test_missing_event_file_fails_closed(gha_env, mock_subprocess_run, capsys):
    assert not gha_env.event_file.exists()

    assert process_pull_request() == 1
    mock_subprocess_run.assert_not_called()
    assert str(gha_env.event_file) in capsys.readouterr().out


def test_malformed_event_json_fails_closed(gha_env, mock_subprocess_run, capsys):
    gha_env.event_file.write_text("{not-json", encoding="utf-8")

    assert process_pull_request() == 1
    mock_subprocess_run.assert_not_called()
    assert str(gha_env.event_file) in capsys.readouterr().out


def test_missing_pull_request_payload_fails_closed(gha_env, mock_subprocess_run):
    gha_env.event_file.write_text(json.dumps({"repository": {}}), encoding="utf-8")

    assert process_pull_request() == 1
    mock_subprocess_run.assert_not_called()


@pytest.mark.parametrize(
    "repo",
    [
        "",
        "invalid",
        "../evil",
        "owner/..",
        "owner/.",
        "./repo",
        "-owner/repo",
        "owner/-repo",
        "a..b/repo",
        "owner/a..b",
        "owner/repo\n",
        " owner/repo",
        "owner/repo ",
        "owner/repo/extra",
        "owner/repo?x=1",
    ],
)
def test_invalid_repo_fails_closed(gha_env, mock_subprocess_run, capsys, repo):
    gha_env.set_event(pr_number=42, repo=repo, author_association="OWNER")

    assert process_pull_request() == 1
    mock_subprocess_run.assert_not_called()
    out = capsys.readouterr().out
    assert "repository.full_name" in out
    assert "PR #42" in out


@pytest.mark.parametrize("pr_number", [0, -5, True, "123", "abc", None])
def test_invalid_pr_number_fails_closed(
    gha_env, mock_subprocess_run, capsys, pr_number
):
    gha_env.set_event(pr_number=pr_number, author_association="OWNER")

    assert process_pull_request() == 1
    mock_subprocess_run.assert_not_called()
    out = capsys.readouterr().out
    assert "pull_request.number" in out
    assert "bazel-contrib/rules_python" in out


def test_missing_head_repo_key_fails_closed(gha_env, mock_subprocess_run):
    payload = {
        "pull_request": {
            "number": 42,
            "author_association": "OWNER",
            "base": {"repo": {"full_name": "bazel-contrib/rules_python"}},
            "head": {},
        },
        "repository": {"full_name": "bazel-contrib/rules_python"},
    }
    gha_env.event_file.write_text(json.dumps(payload), encoding="utf-8")

    assert process_pull_request() == 0
    mock_subprocess_run.assert_not_called()


def test_log_sanitizes_control_characters(gha_env, mock_subprocess_run, capsys):
    gha_env.set_event(
        pr_number=77,
        author_association="NONE\r\n::error::forged",
        user_login="bad\x1b[31m\nuser",
    )

    assert process_pull_request() == 0
    mock_subprocess_run.assert_not_called()
    out = capsys.readouterr().out
    assert "\r" not in out
    assert "\x1b" not in out
    assert len(out.splitlines()) == 1
    assert "baduser" in out


def test_add_label_rejects_invalid_inputs(mock_subprocess_run):
    with pytest.raises(ValueError, match="Invalid repository or pull request number"):
        _add_presubmit_auto_run_label("../evil", 123)

    mock_subprocess_run.assert_not_called()


def test_main_exits_with_status_code(gha_env, mock_subprocess_run):
    gha_env.set_event(pr_number=99, author_association="OWNER")

    with pytest.raises(SystemExit) as exc_info:
        _main()

    assert exc_info.value.code == 0
    _assert_added_presubmit_auto_run_label(
        mock_subprocess_run,
        repo="bazel-contrib/rules_python",
        pr_number=99,
    )


def test_workflow_pull_request_target_safety():
    rf = runfiles.CreateOrRaise()
    workflow_path = rf.root() / "rules_python/.github/workflows/pr-labeler.yaml"
    wf = yaml.safe_load(workflow_path.read_text(encoding="utf-8"))

    triggers = wf.get("on") or wf.get(True)
    assert list(triggers.keys()) == ["pull_request_target"]
    assert set(triggers["pull_request_target"]["types"]) >= {"opened", "reopened"}
    assert wf["permissions"] == {}
    assert wf["concurrency"] == {
        "group": (
            "${{ github.workflow }}-"
            "${{ github.event.pull_request.number || github.run_id }}"
        ),
        "cancel-in-progress": False,
    }

    label_job = wf["jobs"]["label"]
    assert label_job["permissions"] == {
        "contents": "read",
        "pull-requests": "write",
    }

    steps = label_job["steps"]
    checkout_idx = next(
        i
        for i, step in enumerate(steps)
        if str(step.get("uses", "")).startswith("actions/checkout@")
    )
    script_idx = next(
        i
        for i, step in enumerate(steps)
        if "presubmit_auto_run.py" in str(step.get("run", ""))
    )
    labeler_idx = next(
        i
        for i, step in enumerate(steps)
        if str(step.get("uses", "")).startswith("actions/labeler@")
    )
    assert checkout_idx < script_idx < labeler_idx

    checkout_step = steps[checkout_idx]
    checkout_with = checkout_step["with"]
    assert "ref" not in checkout_with
    assert "repository" not in checkout_with
    assert not checkout_with.get("allow-unsafe-pr-checkout")
    assert checkout_with["persist-credentials"] is False
    assert checkout_with["sparse-checkout-cone-mode"] is False
    assert "presubmit_auto_run.py" in checkout_with["sparse-checkout"]

    for step in (checkout_step, steps[script_idx]):
        cond = str(step.get("if", ""))
        assert "github.event.action == 'opened'" in cond
        assert "github.event.action == 'reopened'" in cond
        assert "head.repo.full_name" in cond
        assert "base.repo.full_name" in cond


@dataclasses.dataclass
class GitHubEventEnv:
    # Path to the temporary JSON payload referenced by GITHUB_EVENT_PATH.
    event_file: Path

    def set_event(
        self,
        *,
        pr_number: object = 123,
        repo: str = "bazel-contrib/rules_python",
        base_repo: str = "bazel-contrib/rules_python",
        head_repo: str | None = "contributor/rules_python",
        author_association: object = "COLLABORATOR",
        user_login: object = "trusted-dev",
        user_id: object = 999999,
        labels: Sequence[str] = (),
    ) -> None:
        payload = {
            "pull_request": {
                "number": pr_number,
                "author_association": author_association,
                "user": {"login": user_login, "id": user_id},
                "labels": [{"name": label} for label in labels],
                "base": {"repo": {"full_name": base_repo}},
                "head": {
                    "repo": (
                        {"full_name": head_repo} if head_repo is not None else None
                    )
                },
            },
            "repository": {"full_name": repo},
        }
        self.event_file.write_text(json.dumps(payload), encoding="utf-8")
