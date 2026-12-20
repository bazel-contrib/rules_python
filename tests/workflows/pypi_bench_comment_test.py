"""Tests for .github/workflows/pypi_bench_comment.py and its workflows."""

import json

import pytest
import yaml
from pypi_bench_comment import MARKER, MAX_REPORT_BYTES, post_report

from python.runfiles import runfiles

_REPO = "bazel-contrib/rules_python"
_HEAD = "a" * 40


@pytest.fixture(name="report_dir", autouse=True)
def fixture_report_dir(tmp_path, monkeypatch):
    event = tmp_path / "event.json"
    event.write_text(
        json.dumps(
            {"workflow_run": {"head_sha": _HEAD, "pull_requests": []}},
        )
    )
    monkeypatch.setenv("GITHUB_EVENT_PATH", str(event))
    monkeypatch.setenv("GITHUB_REPOSITORY", _REPO)
    report_dir = tmp_path / "report"
    report_dir.mkdir()
    (report_dir / "pr_number.txt").write_text("42\n")
    (report_dir / "report.md").write_text("| metric | value |\n")
    return report_dir


class _FakeGh:
    """A fake `gh api` with a pull request and its comments."""

    def __init__(self, head_sha=_HEAD, comment_ids=""):
        self.head_sha = head_sha
        self.comment_ids = comment_ids
        # The `(method, path, body)` of each write.
        self.writes = []

    def __call__(self, *args):
        if args[0] == "--paginate":
            assert args[-1] == "repos/{}/issues/42/comments".format(_REPO)
            return self.comment_ids
        if args[0] == "--method":
            with open(args[3]) as f:
                self.writes.append((args[1], args[4], json.load(f)["body"]))
            return "{}"
        assert args == ("repos/{}/pulls/42".format(_REPO),)
        return json.dumps({"head": {"sha": self.head_sha}})


def test_creates_the_comment(report_dir, mocker):
    gh = _FakeGh()
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    assert gh.writes == [
        (
            "POST",
            "repos/{}/issues/42/comments".format(_REPO),
            MARKER + "\n## uv.lock hub benchmarks\n\n| metric | value |\n",
        )
    ]


def test_updates_the_comment_of_a_previous_run(report_dir, mocker):
    gh = _FakeGh(comment_ids="7\n9\n")
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    assert len(gh.writes) == 1
    assert gh.writes[0][:2] == (
        "PATCH",
        "repos/{}/issues/comments/7".format(_REPO),
    )


def test_neutralizes_mentions_and_the_marker(report_dir, mocker):
    (report_dir / "report.md").write_text("hi @someone " + MARKER)
    gh = _FakeGh()
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    body = gh.writes[0][2]
    assert body.count(MARKER) == 1
    assert body.endswith("hi &#64;someone ")


@pytest.mark.parametrize("pr_number", ["", "abc", "42; rm", "-1", "0", "1" * 11])
def test_rejects_a_bad_pr_number(report_dir, mocker, pr_number):
    (report_dir / "pr_number.txt").write_text(pr_number)
    gh = mocker.patch("pypi_bench_comment._gh_api")

    with pytest.raises(SystemExit):
        post_report(report_dir)

    gh.assert_not_called()


def test_rejects_a_large_report(report_dir, mocker):
    (report_dir / "report.md").write_text("x" * (MAX_REPORT_BYTES + 1))
    gh = mocker.patch("pypi_bench_comment._gh_api")

    with pytest.raises(SystemExit):
        post_report(report_dir)

    gh.assert_not_called()


def test_rejects_a_pr_with_another_head(report_dir, mocker):
    gh = _FakeGh(head_sha="b" * 40)
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    with pytest.raises(SystemExit):
        post_report(report_dir)

    assert gh.writes == []


def test_rejects_a_pr_that_is_not_of_the_run(report_dir, mocker, tmp_path):
    (tmp_path / "event.json").write_text(
        json.dumps(
            {
                "workflow_run": {
                    "head_sha": _HEAD,
                    "pull_requests": [{"number": 43}],
                }
            }
        )
    )
    gh = mocker.patch("pypi_bench_comment._gh_api")

    with pytest.raises(SystemExit):
        post_report(report_dir)

    gh.assert_not_called()


def _workflow(name):
    rf = runfiles.CreateOrRaise()
    path = rf.root() / "rules_python/.github/workflows" / name
    return yaml.safe_load(path.read_text(encoding="utf-8"))


def test_comment_workflow_does_not_run_pr_code():
    workflow = _workflow("pypi_bench_comment.yaml")
    triggers = workflow.get("on") or workflow[True]
    assert list(triggers) == ["workflow_run"]
    assert triggers["workflow_run"]["workflows"] == [
        _workflow("pypi_bench.yaml")["name"]
    ]

    job = workflow["jobs"]["comment"]
    assert job["permissions"] == {
        "actions": "read",
        "contents": "read",
        "pull-requests": "write",
    }
    for step in job["steps"]:
        if step.get("uses", "").startswith("actions/checkout@"):
            # The default branch, never the pull request.
            assert "ref" not in step.get("with", {})
            assert "repository" not in step.get("with", {})


def test_bench_workflow_cannot_write():
    workflow = _workflow("pypi_bench.yaml")
    assert workflow["permissions"] == {"actions": "read", "contents": "read"}
    for job in workflow["jobs"].values():
        assert "permissions" not in job
