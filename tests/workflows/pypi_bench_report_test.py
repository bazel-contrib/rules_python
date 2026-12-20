"""Tests for .github/workflows/pypi_bench_report.py."""

import dataclasses
import io
import json
import subprocess
import zipfile
from pathlib import Path

import pytest
from pypi_bench_report import MAX_BASELINE_COMMITS, write_report

_REPO = "bazel-contrib/rules_python"


@dataclasses.dataclass
class _Env:
    # The directory of the git repository and of the outputs.
    root: Path
    # The `$GITHUB_STEP_SUMMARY` file.
    summary: Path
    # The `$GITHUB_EVENT_PATH` file.
    event: Path


def _git(root, *args):
    return subprocess.run(
        ["git", *args], cwd=root, check=True, capture_output=True, text=True
    ).stdout.strip()


def _commit(root, message):
    _git(root, "commit", "--allow-empty", "--quiet", "-m", message)
    return _git(root, "rev-parse", "HEAD")


@pytest.fixture(name="env", autouse=True)
def fixture_env(tmp_path, monkeypatch):
    root = tmp_path / "repo"
    root.mkdir()
    _git(root, "init", "--quiet", "--initial-branch=main")
    _git(root, "config", "user.name", "Test")
    _git(root, "config", "user.email", "test@example.org")
    monkeypatch.chdir(root)
    env = _Env(
        root=root,
        summary=tmp_path / "summary.md",
        event=tmp_path / "event.json",
    )
    monkeypatch.setenv("GITHUB_EVENT_PATH", str(env.event))
    monkeypatch.setenv("GITHUB_REPOSITORY", _REPO)
    monkeypatch.setenv("GITHUB_STEP_SUMMARY", str(env.summary))
    return env


def _set_event(env, head, base):
    env.event.write_text(
        json.dumps(
            {
                "pull_request": {
                    "number": 42,
                    "head": {"sha": head},
                    "base": {"sha": base},
                },
            }
        )
    )


def _zip(metrics):
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w") as archive:
        archive.writestr("metrics.json", json.dumps(metrics))
    return data.getvalue()


def _mock_gh(mocker, artifacts):
    """Mocks `gh api` with the metrics artifacts of each commit."""

    ids = {}
    for commit in artifacts:
        ids[commit] = len(ids) + 1

    def gh_api(path):
        prefix = "repos/{}/actions/artifacts".format(_REPO)
        if path.startswith(prefix + "?name=pypi-bench-metrics-"):
            commit = path.rsplit("-", 1)[1]
            found = []
            if commit in ids:
                found.append({"id": ids[commit], "expired": False})
            return json.dumps({"artifacts": found}).encode()
        for commit, artifact_id in ids.items():
            if path == "{}/{}/zip".format(prefix, artifact_id):
                return _zip(artifacts[commit])
        raise AssertionError("unexpected path: " + path)

    return mocker.patch("pypi_bench_report._gh_api", side_effect=gh_api)


def _mock_render(mocker):
    def render(paths):
        names = []
        for path in paths:
            names.append(path.name)
        return "report of " + " ".join(names) + "\n"

    return mocker.patch("pypi_bench_report._render", side_effect=render)


def _branch(env, main_commits):
    """Returns the main commits and the head of a branch from the last one."""
    commits = []
    for i in range(main_commits):
        commits.append(_commit(env.root, "main {}".format(i)))
    _git(env.root, "checkout", "--quiet", "-b", "pr")
    head = _commit(env.root, "pr")
    _git(env.root, "checkout", "--quiet", "main")
    return commits, head


def test_merge_base_baseline(env, mocker):
    commits, head = _branch(env, 2)
    # main moved on after the branch.
    base = _commit(env.root, "main later")
    _set_event(env, head, base)
    _mock_gh(mocker, {commits[-1]: {"bazel": "9", "fixtures": {}}})
    render = _mock_render(mocker)
    head_metrics = env.root / "head.json"

    write_report(head_metrics, env.root / "out")

    report = (env.root / "out" / "report.md").read_text()
    assert report == (
        "Baseline: the merge base `{}`.\n\nreport of base.json head.json\n"
    ).format(commits[-1])
    assert env.summary.read_text() == report
    assert (env.root / "out" / "pr_number.txt").read_text() == "42\n"
    assert json.loads((env.root / "out" / "base.json").read_text()) == {
        "bazel": "9",
        "fixtures": {},
    }
    render.assert_called_once_with([env.root / "out" / "base.json", head_metrics])


def test_older_baseline(env, mocker):
    commits, head = _branch(env, 3)
    _set_event(env, head, commits[-1])
    _mock_gh(mocker, {commits[0]: {"bazel": "9", "fixtures": {}}})
    _mock_render(mocker)

    write_report(env.root / "head.json", env.root / "out")

    report = (env.root / "out" / "report.md").read_text()
    assert report.startswith(
        "Baseline: `{}`, 2 commits before the merge base `{}`".format(
            commits[0], commits[-1]
        )
    )


def test_no_baseline(env, mocker):
    commits, head = _branch(env, 2)
    _set_event(env, head, commits[-1])
    _mock_gh(mocker, {})
    _mock_render(mocker)

    write_report(env.root / "head.json", env.root / "out")

    report = (env.root / "out" / "report.md").read_text()
    assert report == (
        "No baseline metrics in the 2 first-parent commits from the merge "
        "base `{}`, so only the head is shown.\n\nreport of head.json\n"
    ).format(commits[-1])


def test_the_search_is_bounded(env, mocker):
    commits, head = _branch(env, MAX_BASELINE_COMMITS + 1)
    _set_event(env, head, commits[-1])
    # Only the commit after the bound has metrics.
    gh_api = _mock_gh(mocker, {commits[0]: {"bazel": "9", "fixtures": {}}})
    _mock_render(mocker)

    write_report(env.root / "head.json", env.root / "out")

    assert gh_api.call_count == MAX_BASELINE_COMMITS
    report = (env.root / "out" / "report.md").read_text()
    assert report.startswith("No baseline metrics in the 50 first-parent")
