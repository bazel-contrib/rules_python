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


def _mock_gh(mocker, artifacts, artifact_runs=None, runs=None, zips=None):
    """Mocks `gh api` with the metrics artifacts of each commit.

    Args:
        mocker: the `mocker` fixture.
        artifacts: the metrics of the artifact of each commit.
        artifact_runs: the overrides of the `workflow_run` of the artifact of
            a commit.
        runs: the overrides of the workflow run of the artifact of a commit.
        zips: the overrides of the archive of the artifact of a commit.
    """
    artifact_runs = artifact_runs or {}
    runs = runs or {}
    zips = zips or {}
    ids = {}
    for commit in artifacts:
        ids[commit] = len(ids) + 1

    def gh_api(path):
        prefix = "repos/{}/actions/artifacts".format(_REPO)
        if path.startswith(prefix + "?name=pypi-bench-metrics-"):
            commit = path.rsplit("-", 1)[1]
            found = []
            if commit in ids:
                workflow_run = {
                    "id": 1000 + ids[commit],
                    "head_sha": commit,
                    "head_branch": "main",
                }
                workflow_run.update(artifact_runs.get(commit, {}))
                found.append(
                    {"id": ids[commit], "expired": False, "workflow_run": workflow_run}
                )
            return json.dumps({"artifacts": found}).encode()
        for commit, artifact_id in ids.items():
            if path == "{}/{}/zip".format(prefix, artifact_id):
                if commit in zips:
                    return zips[commit]
                return _zip(artifacts[commit])
            if path == "repos/{}/actions/runs/{}".format(_REPO, 1000 + artifact_id):
                run = {
                    "id": 1000 + artifact_id,
                    "event": "push",
                    "conclusion": "success",
                    "head_sha": commit,
                    "head_branch": "main",
                    "path": ".github/workflows/pypi_bench.yaml",
                }
                run.update(runs.get(commit, {}))
                return json.dumps(run).encode()
        raise AssertionError("unexpected path: " + path)

    return mocker.patch("pypi_bench_report._gh_api", side_effect=gh_api)


def _mock_render(mocker):
    def render(paths):
        names = []
        for path in paths:
            names.append(path.name)
        return "report of " + " ".join(names) + "\n"

    return mocker.patch("pypi_bench_report._render", side_effect=render)


def _write_head(env, metrics=None):
    """Writes the metrics of the head and returns their path."""
    if metrics is None:
        metrics = {"bazel": "9", "fixtures": {}}
    path = env.root / "head.json"
    path.write_text(json.dumps(metrics))
    return path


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
    head_metrics = _write_head(env)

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

    write_report(_write_head(env), env.root / "out")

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

    write_report(_write_head(env), env.root / "out")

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

    write_report(_write_head(env), env.root / "out")

    assert gh_api.call_count == MAX_BASELINE_COMMITS
    report = (env.root / "out" / "report.md").read_text()
    assert report.startswith("No baseline metrics in the 50 first-parent")


@pytest.mark.parametrize(
    "artifact_run,run,zip_data",
    [
        # A pull request run uploaded an artifact of the name.
        ({}, {"event": "pull_request"}, None),
        ({"head_branch": "feature"}, {}, None),
        ({"head_sha": "b" * 40}, {}, None),
        ({}, {"conclusion": "failure"}, None),
        ({}, {"path": ".github/workflows/other.yaml"}, None),
        ({}, {"head_sha": "b" * 40}, None),
        # The download or the parsing fails.
        ({}, {}, b"not a zip"),
        ({}, {}, b"PK\x05\x06" + b"\x00" * 18),
    ],
)
def test_skips_an_unverified_or_broken_baseline(
    env, mocker, artifact_run, run, zip_data
):
    commits, head = _branch(env, 2)
    _set_event(env, head, commits[-1])
    zips = {}
    if zip_data is not None:
        zips[commits[-1]] = zip_data
    _mock_gh(
        mocker,
        {
            commits[0]: {"bazel": "older", "fixtures": {}},
            commits[-1]: {"bazel": "merge base", "fixtures": {}},
        },
        artifact_runs={commits[-1]: artifact_run},
        runs={commits[-1]: run},
        zips=zips,
    )
    _mock_render(mocker)

    write_report(_write_head(env), env.root / "out")

    report = (env.root / "out" / "report.md").read_text()
    assert report.startswith("Baseline: `{}`, 1 commits before".format(commits[0]))
    assert json.loads((env.root / "out" / "base.json").read_text()) == {
        "bazel": "older",
        "fixtures": {},
    }


def _fixtures(**fixtures):
    return {"bazel": "9", "fixtures": fixtures}


def _read_status(env):
    return (env.root / "out" / "status.txt").read_text()


@pytest.mark.parametrize(
    "base,head,status",
    [
        # Only the noisy metrics differ.
        (
            _fixtures(dev={"hub_targets": 5, "analysis_ms": 1.0}),
            _fixtures(dev={"hub_targets": 5, "analysis_ms": 2.0}),
            "unchanged\n",
        ),
        (
            _fixtures(dev={"hub_targets": 5}),
            _fixtures(dev={"hub_targets": 6}),
            "changed\n",
        ),
        # A metric that only one side has.
        (
            _fixtures(dev={"hub_targets": 5}),
            _fixtures(dev={"hub_targets": 5, "hub_files": 1}),
            "changed\n",
        ),
        # The fixture sets differ.
        (
            _fixtures(dev={"hub_targets": 5}),
            _fixtures(dev={"hub_targets": 5}, other={}),
            "changed\n",
        ),
    ],
)
def test_status(env, mocker, base, head, status):
    commits, head_commit = _branch(env, 1)
    _set_event(env, head_commit, commits[-1])
    _mock_gh(mocker, {commits[-1]: base})
    _mock_render(mocker)

    write_report(_write_head(env, head), env.root / "out")

    assert _read_status(env) == status
    assert (env.root / "out" / "baseline.txt").read_text() == commits[-1] + "\n"
    # The summary is always written.
    assert env.summary.read_text().startswith("Baseline: the merge base")


def test_status_without_a_baseline(env, mocker):
    commits, head = _branch(env, 1)
    _set_event(env, head, commits[-1])
    _mock_gh(mocker, {})
    _mock_render(mocker)

    write_report(_write_head(env), env.root / "out")

    assert _read_status(env) == "no-baseline\n"
    assert not (env.root / "out" / "baseline.txt").exists()
