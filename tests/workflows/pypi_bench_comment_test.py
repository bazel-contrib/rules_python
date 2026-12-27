"""Tests for .github/workflows/pypi_bench_comment.py and its workflows."""

import json

import pytest
import yaml
from pypi_bench_comment import MARKER_PREFIX, MAX_REPORT_BYTES, post_report

from python.runfiles import runfiles

_REPO = "bazel-contrib/rules_python"
_HEAD = "a" * 40
_FORK = "someone/rules_python"
_BRANCH = "feature"
_MARKER = "<!-- pypi-bench-report run_id=100 run_attempt=2 -->"
_BASELINE = "0123456789abcdef0123456789abcdef01234567"
_RUN_URL = "https://github.com/bazel-contrib/rules_python/actions/runs/100"
_MEASURED = "Measured commit: {}\n".format(_HEAD)


@pytest.fixture(name="report_dir", autouse=True)
def fixture_report_dir(tmp_path, monkeypatch):
    _write_event(tmp_path)
    monkeypatch.setenv("GITHUB_EVENT_PATH", str(tmp_path / "event.json"))
    monkeypatch.setenv("GITHUB_REPOSITORY", _REPO)
    report_dir = tmp_path / "report"
    report_dir.mkdir()
    (report_dir / "pr_number.txt").write_text("42\n")
    (report_dir / "report.md").write_text("| metric | value |\n")
    (report_dir / "status.txt").write_text("changed\n")
    (report_dir / "baseline.txt").write_text(_BASELINE + "\n")
    return report_dir


def _write_event(tmp_path, **workflow_run):
    run = {
        "id": 100,
        "run_attempt": 2,
        "head_sha": _HEAD,
        "html_url": _RUN_URL,
        "head_branch": _BRANCH,
        "head_repository": {"full_name": _FORK},
        "pull_requests": [],
    }
    run.update(workflow_run)
    (tmp_path / "event.json").write_text(json.dumps({"workflow_run": run}))


def _pr(number, sha=_HEAD, ref=_BRANCH, repo=_FORK):
    """Returns an open pull request of the base repository."""
    return {"number": number, "sha": sha, "ref": ref, "repo": repo}


class _FakeGh:
    """A fake `gh api` with the open pull requests and the comments of 42."""

    def __init__(self, open_prs=None, comments=""):
        if open_prs is None:
            open_prs = [_pr(42)]
        self.open_prs = open_prs
        # The `<id>\t<first line>` of each comment of the workflow.
        self.comments = comments
        # The `(method, path, body)` of each write.
        self.writes = []

    def __call__(self, *args):
        if args[0] == "--paginate":
            if args[-1] == "repos/{}/pulls?state=open&per_page=100".format(_REPO):
                lines = []
                for pr in self.open_prs:
                    lines.append(json.dumps(pr))
                return "\n".join(lines)
            assert args[-1] == "repos/{}/issues/42/comments".format(_REPO)
            return self.comments
        assert args[0] == "--method"
        with open(args[3]) as f:
            self.writes.append((args[1], args[4], json.load(f)["body"]))
        return "{}"


def test_creates_the_comment(report_dir, mocker):
    gh = _FakeGh()
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    assert gh.writes == [
        (
            "POST",
            "repos/{}/issues/42/comments".format(_REPO),
            _MARKER + "\n" + _MEASURED + "\n| metric | value |\n",
        )
    ]


@pytest.mark.parametrize(
    "marker",
    [
        "<!-- pypi-bench-report -->",
        "<!-- pypi-bench-report run_id=99 run_attempt=5 -->",
        "<!-- pypi-bench-report run_id=100 run_attempt=1 -->",
    ],
)
def test_updates_the_comment_of_an_older_run(report_dir, mocker, marker):
    gh = _FakeGh(comments="7\t{}\n9\t{}\n".format(marker, _MARKER))
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    assert len(gh.writes) == 1
    assert gh.writes[0][:2] == (
        "PATCH",
        "repos/{}/issues/comments/7".format(_REPO),
    )


@pytest.mark.parametrize(
    "marker",
    [
        "<!-- pypi-bench-report run_id=100 run_attempt=2 -->",
        "<!-- pypi-bench-report run_id=100 run_attempt=3 -->",
        "<!-- pypi-bench-report run_id=101 run_attempt=1 -->",
    ],
)
def test_keeps_the_comment_of_a_newer_run(report_dir, mocker, marker):
    gh = _FakeGh(comments="7\t{}\n".format(marker))
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    assert gh.writes == []


def test_neutralizes_mentions_and_the_marker(report_dir, mocker):
    (report_dir / "report.md").write_text("hi @someone " + MARKER_PREFIX)
    gh = _FakeGh()
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    body = gh.writes[0][2]
    assert body.count(MARKER_PREFIX) == 1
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


def test_links_the_run_if_the_comment_is_too_large(report_dir, mocker):
    # The report is below its size cap, but each `@` needs 5 characters.
    (report_dir / "report.md").write_text("@" * (MAX_REPORT_BYTES // 2))
    gh = _FakeGh()
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    assert gh.writes[0][2] == (
        _MARKER
        + "\n"
        + _MEASURED
        + "\nThe report is too large for a comment, see [the run]({}).\n".format(
            _RUN_URL
        )
    )


def test_resolves_the_pr_among_other_open_prs(report_dir, mocker):
    gh = _FakeGh(
        open_prs=[
            _pr(40, sha="b" * 40),
            _pr(41, repo="other/rules_python"),
            _pr(42),
            _pr(43, ref="other"),
        ]
    )
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    assert gh.writes[0][:2] == ("POST", "repos/{}/issues/42/comments".format(_REPO))


@pytest.mark.parametrize(
    "open_prs",
    [
        # The pull request has another head.
        [_pr(42, sha="b" * 40)],
        # The run is of another pull request.
        [_pr(43)],
        # Two pull requests have the head of the run.
        [_pr(42), _pr(43, ref=_BRANCH)],
        [],
    ],
)
def test_rejects_a_pr_that_is_not_the_one_of_the_run(report_dir, mocker, open_prs):
    gh = _FakeGh(open_prs=open_prs)
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    with pytest.raises(SystemExit):
        post_report(report_dir)

    assert gh.writes == []


def test_creates_the_comment_without_a_baseline(report_dir, mocker):
    (report_dir / "status.txt").write_text("no-baseline\n")
    (report_dir / "baseline.txt").unlink()
    gh = _FakeGh()
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    assert gh.writes[0][:2] == ("POST", "repos/{}/issues/42/comments".format(_REPO))


def test_unchanged_without_a_comment_does_not_comment(report_dir, mocker):
    (report_dir / "status.txt").write_text("unchanged\n")
    gh = _FakeGh()
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    assert gh.writes == []


def test_unchanged_updates_the_comment_of_an_older_run(report_dir, mocker):
    (report_dir / "status.txt").write_text("unchanged\n")
    gh = _FakeGh(comments="7\t<!-- pypi-bench-report run_id=99 run_attempt=1 -->\n")
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    assert gh.writes == [
        (
            "PATCH",
            "repos/{}/issues/comments/7".format(_REPO),
            _MARKER
            + "\n"
            + _MEASURED
            + "\nThe exact metrics are now unchanged against main's `0123456`.\n",
        )
    ]


def test_unchanged_keeps_the_comment_of_a_newer_run(report_dir, mocker):
    (report_dir / "status.txt").write_text("unchanged\n")
    gh = _FakeGh(comments="7\t<!-- pypi-bench-report run_id=101 run_attempt=1 -->\n")
    mocker.patch("pypi_bench_comment._gh_api", side_effect=gh)

    post_report(report_dir)

    assert gh.writes == []


@pytest.mark.parametrize(
    "status", ["", "same", "unchanged\nchanged", "changed; rm", "Unchanged"]
)
def test_rejects_a_bad_status(report_dir, mocker, status):
    (report_dir / "status.txt").write_text(status)
    gh = mocker.patch("pypi_bench_comment._gh_api")

    with pytest.raises(SystemExit):
        post_report(report_dir)

    gh.assert_not_called()


@pytest.mark.parametrize("baseline", ["", "abc", "g" * 40, "A" * 40, "a" * 41])
def test_rejects_a_bad_baseline_when_unchanged(report_dir, mocker, baseline):
    (report_dir / "status.txt").write_text("unchanged\n")
    (report_dir / "baseline.txt").write_text(baseline)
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
    # Serialized per branch of the run, so that the reports are posted in
    # order; a pending report is not canceled.
    assert workflow["concurrency"]["cancel-in-progress"] is False
    assert "workflow_run.head_branch" in workflow["concurrency"]["group"]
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


def test_bench_workflow_uploads_the_status():
    workflow = _workflow("pypi_bench.yaml")
    paths = []
    for step in workflow["jobs"]["metrics"]["steps"]:
        if step.get("name") == "Upload the report":
            paths = step["with"]["path"].splitlines()
    assert "bench-report/status.txt" in paths
    assert "bench-report/baseline.txt" in paths
