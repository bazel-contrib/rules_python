"""Tests for .github/workflows/on_pr_closed.py."""

from __future__ import annotations

import dataclasses
import json
import subprocess
from collections.abc import Sequence
from pathlib import Path

import pytest
from on_pr_closed import (
    _main,
    process_pr_closed,
)


@pytest.fixture(name="gha_env", autouse=True)
def fixture_gha_env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> GitHubActionEnv:
    """Fixture that sets GITHUB_OUTPUT and GITHUB_EVENT_PATH environment variables."""
    out_file = tmp_path / "github_output.txt"
    event_file = tmp_path / "github_event.json"
    monkeypatch.setenv("GITHUB_OUTPUT", str(out_file))
    monkeypatch.setenv("GITHUB_EVENT_PATH", str(event_file))
    monkeypatch.delenv("GITHUB_REPOSITORY", raising=False)
    return GitHubActionEnv(output_file=out_file, event_file=event_file)


def _mock_gh_pr_comments(
    mocker, comments: list[dict[str, object]], *, returncode: int = 0
):
    """Mocks `on_pr_closed.subprocess.run` with autospec for `gh pr view`."""
    if returncode != 0:
        return mocker.patch(
            "on_pr_closed.subprocess.run",
            autospec=True,
            side_effect=subprocess.CalledProcessError(
                returncode=returncode,
                cmd=["gh", "pr", "view"],
                stderr="API rate limit exceeded",
            ),
        )
    return mocker.patch(
        "on_pr_closed.subprocess.run",
        autospec=True,
        return_value=subprocess.CompletedProcess(
            args=["gh", "pr", "view"],
            returncode=0,
            stdout=json.dumps({"comments": comments}),
            stderr="",
        ),
    )


def test_pr_not_merged_ignored(mocker, gha_env: GitHubActionEnv) -> None:
    mock_run = mocker.patch("on_pr_closed.subprocess.run", autospec=True)
    gha_env.set_event(pr_number=123, merged=False)
    assert process_pr_closed() == 0
    assert gha_env.read_outputs() == {"command": "none"}
    mock_run.assert_not_called()


def test_truthy_string_merged_ignored(mocker, gha_env: GitHubActionEnv) -> None:
    mock_run = mocker.patch("on_pr_closed.subprocess.run", autospec=True)
    gha_env.set_event(pr_number=123, merged="false")
    assert process_pr_closed() == 0
    assert gha_env.read_outputs() == {"command": "none"}
    mock_run.assert_not_called()


def test_non_main_base_branch_ignored(mocker, gha_env: GitHubActionEnv) -> None:
    mock_run = mocker.patch("on_pr_closed.subprocess.run", autospec=True)
    gha_env.set_event(pr_number=123, merged=True, base_ref="release/2.6")
    assert process_pr_closed() == 0
    assert gha_env.read_outputs() == {"command": "none"}
    mock_run.assert_not_called()


def test_missing_base_ref_fails_closed(mocker, gha_env: GitHubActionEnv) -> None:
    mock_run = mocker.patch("on_pr_closed.subprocess.run", autospec=True)
    gha_env.set_event(pr_number=123, merged=True, base_ref=None)
    assert process_pr_closed() == 0
    assert gha_env.read_outputs() == {"command": "none"}
    mock_run.assert_not_called()


def test_sync_changelog_pr_merged(mocker, gha_env: GitHubActionEnv) -> None:
    mock_run = mocker.patch("on_pr_closed.subprocess.run", autospec=True)
    gha_env.set_event(
        pr_number=123,
        merged=True,
        labels=("type: sync-changelog",),
    )
    assert process_pr_closed() == 0
    assert gha_env.read_outputs() == {
        "command": "complete-sync-changelog",
        "pr_number": "123",
    }
    mock_run.assert_not_called()


def test_release_prepared_pr_merged(mocker, gha_env: GitHubActionEnv) -> None:
    mock_run = mocker.patch("on_pr_closed.subprocess.run", autospec=True)
    gha_env.set_event(
        pr_number=4725,
        merged=True,
        labels=("release-prepared",),
    )
    assert process_pr_closed() == 0
    assert gha_env.read_outputs() == {
        "command": "complete-prepare",
        "pr_number": "4725",
    }
    mock_run.assert_not_called()


def test_backport_comment_authorized_association(
    mocker, gha_env: GitHubActionEnv
) -> None:
    mock_run = _mock_gh_pr_comments(
        mocker,
        [
            {"author": {"login": "bot"}, "authorAssociation": "NONE", "body": None},
            {
                "author": {"login": "aignas"},
                "authorAssociation": "COLLABORATOR",
                "body": "LGTM!\r\n  /BACKPORT\r\nThanks",
            },
        ],
    )

    gha_env.set_event(pr_number=4748, merged=True, labels=("type: bug",))
    assert process_pr_closed() == 0
    assert gha_env.read_outputs() == {
        "command": "process-backports",
        "pr_number": "4748",
    }
    mock_run.assert_called_once_with(
        [
            "gh",
            "pr",
            "view",
            "--json=comments",
            "--repo=bazel-contrib/rules_python",
            "--",
            "4748",
        ],
        capture_output=True,
        text=True,
        check=True,
    )


def test_backport_comment_allowlisted_user(mocker, gha_env: GitHubActionEnv) -> None:
    _mock_gh_pr_comments(
        mocker,
        [
            {
                "author": {"login": "gholms"},
                "authorAssociation": "CONTRIBUTOR",
                "body": "/backport",
            },
        ],
    )

    gha_env.set_event(pr_number=123, merged=True)
    assert process_pr_closed() == 0
    assert gha_env.read_outputs() == {
        "command": "process-backports",
        "pr_number": "123",
    }


def test_backport_comment_unauthorized_user_ignored(
    mocker, gha_env: GitHubActionEnv
) -> None:
    _mock_gh_pr_comments(
        mocker,
        [
            {
                "author": {"login": "random-external-user"},
                "authorAssociation": "NONE",
                "body": "/backport",
            },
        ],
    )

    gha_env.set_event(pr_number=123, merged=True)
    assert process_pr_closed() == 0
    assert gha_env.read_outputs() == {"command": "none"}


def test_regular_pr_merged_no_backport(mocker, gha_env: GitHubActionEnv) -> None:
    _mock_gh_pr_comments(
        mocker,
        [
            {
                "author": {"login": "aignas"},
                "authorAssociation": "COLLABORATOR",
                "body": "Great fix! Not /backport_wrong.",
            },
        ],
    )

    gha_env.set_event(pr_number=123, merged=True, labels=("type: feature",))
    assert process_pr_closed() == 0
    assert gha_env.read_outputs() == {"command": "none"}


@pytest.mark.parametrize("bad_number", [True, False, 0, -5, "123"])
def test_invalid_pr_number_returns_error(
    bad_number: object, gha_env: GitHubActionEnv, capsys: pytest.CaptureFixture[str]
) -> None:
    gha_env.set_event(pr_number=bad_number, merged=True)
    assert process_pr_closed() == 1
    assert "::error::" in capsys.readouterr().out


@pytest.mark.parametrize(
    "bad_repo",
    ["", "-bad/repo", "owner/..", "owner/.", "owner/repo:extra", "no-slash"],
)
def test_invalid_repo_returns_error(
    bad_repo: str, gha_env: GitHubActionEnv, capsys: pytest.CaptureFixture[str]
) -> None:
    gha_env.set_event(pr_number=123, merged=True, repo=bad_repo)
    assert process_pr_closed() == 1
    assert "::error::" in capsys.readouterr().out


def test_gh_pr_view_error_returns_error(
    mocker, gha_env: GitHubActionEnv, capsys: pytest.CaptureFixture[str]
) -> None:
    _mock_gh_pr_comments(mocker, [], returncode=1)
    gha_env.set_event(pr_number=123, merged=True)
    assert process_pr_closed() == 1
    assert "::error::" in capsys.readouterr().out


def test_cli_execution(gha_env: GitHubActionEnv) -> None:
    gha_env.set_event(
        pr_number=42,
        merged=True,
        labels=("type: sync-changelog",),
    )

    with pytest.raises(SystemExit) as exc_info:
        _main()

    assert exc_info.value.code == 0
    assert gha_env.read_outputs() == {
        "command": "complete-sync-changelog",
        "pr_number": "42",
    }


@dataclasses.dataclass
class GitHubActionEnv:
    # Path to the temporary file standing in for $GITHUB_OUTPUT.
    output_file: Path
    # Path to the temporary JSON payload standing in for $GITHUB_EVENT_PATH.
    event_file: Path

    def read_outputs(self) -> dict[str, str]:
        if not self.output_file.exists():
            return {}
        res: dict[str, str] = {}
        for line in self.output_file.read_text(encoding="utf-8").splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                res[k] = v
        return res

    def set_event(
        self,
        *,
        pr_number: object = 123,
        merged: object = True,
        base_ref: str | None = "main",
        labels: Sequence[str] = (),
        repo: str = "bazel-contrib/rules_python",
    ) -> None:
        pr_payload: dict[str, object] = {
            "number": pr_number,
            "merged": merged,
            "labels": [{"name": label} for label in labels],
        }
        if base_ref is not None:
            pr_payload["base"] = {"ref": base_ref}
        payload: dict[str, object] = {
            "pull_request": pr_payload,
            "repository": {"full_name": repo},
        }
        self.event_file.write_text(json.dumps(payload), encoding="utf-8")
