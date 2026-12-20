#!/usr/bin/env python3
"""Writes the uv.lock hub benchmark report of a pull request.

It runs in `pypi_bench.yaml` after the metrics of the head are built. It
finds the metrics artifact of the merge base of the pull request with its
base branch, or of the nearest older first-parent commit that has one,
uploaded by a successful `push` run of `pypi_bench.yaml` on main, renders the report with `//tests/pypi/graph_harness/bench:report` and
writes it to the job summary and to `<out-dir>/report.md`, together with the
pull request number in `<out-dir>/pr_number.txt`, the status of the exact
metrics in `<out-dir>/status.txt` and the baseline commit, if any, in
`<out-dir>/baseline.txt` for `pypi_bench_comment.py`. The status is
`unchanged` if each fixture of the head and the baseline has the same exact
metrics, `changed` if not and `no-baseline` without a baseline.

Usage:

    pypi_bench_report.py --head=metrics.json --out-dir=DIR

The `--head` file is the `metrics.json` of `:metrics_ci`. The details of
the pull request come from `$GITHUB_EVENT_PATH`. The repository root must be
on `PYTHONPATH`, for `report.py` of the benchmarks.
"""

import argparse
import io
import json
import os
import subprocess
import zipfile
from pathlib import Path

from tests.pypi.graph_harness.bench.report import EXACT

# The prefix of the artifact name of the metrics of a commit of main, see
# pypi_bench.yaml.
ARTIFACT_PREFIX = "pypi-bench-metrics-"

# The number of first-parent commits, from the merge base back, that are
# searched for a baseline.
MAX_BASELINE_COMMITS = 50

# The file of the metrics in the artifact.
_METRICS_FILE = "metrics.json"

# The workflow that uploads the baseline artifacts.
_WORKFLOW_PATH = ".github/workflows/pypi_bench.yaml"


def _git(*args: str) -> str:
    return subprocess.run(
        ["git", *args], check=True, capture_output=True, text=True
    ).stdout.strip()


def _gh_api(path: str) -> bytes:
    return subprocess.run(
        ["gh", "api", "--", path], check=True, capture_output=True
    ).stdout


def _candidates(head_sha: str, base_sha: str) -> list[str]:
    """Returns the merge base and the older first-parent commits to search."""
    merge_base = _git("merge-base", "--end-of-options", head_sha, base_sha)
    return _git(
        "rev-list",
        "--first-parent",
        "--max-count={}".format(MAX_BASELINE_COMMITS),
        "--end-of-options",
        merge_base,
    ).splitlines()


def _find_artifacts(repo: str, commit: str) -> list[int]:
    """Returns the ids of the unexpired metrics artifacts of a commit.

    Pull request runs, also of forks, can upload artifacts of the same name,
    so only the artifacts of a successful `push` run of the workflow on main
    for the commit are returned.
    """
    path = "repos/{}/actions/artifacts?name={}{}".format(repo, ARTIFACT_PREFIX, commit)
    ids = []
    for artifact in json.loads(_gh_api(path))["artifacts"]:
        workflow_run = artifact["workflow_run"]
        if artifact["expired"]:
            continue
        if workflow_run["head_sha"] != commit or workflow_run["head_branch"] != "main":
            continue
        if _is_main_push_run(repo, workflow_run["id"], commit):
            ids.append(artifact["id"])
    return ids


def _is_main_push_run(repo: str, run_id: int, commit: str) -> bool:
    """Returns whether a run is a successful push run of the workflow on main."""
    run = json.loads(_gh_api("repos/{}/actions/runs/{}".format(repo, run_id)))
    return (
        run["event"] == "push"
        and run["conclusion"] == "success"
        and run["path"] == _WORKFLOW_PATH
        and run["head_sha"] == commit
        and run["head_branch"] == "main"
    )


def _download_metrics(repo: str, artifact_id: int) -> bytes:
    """Returns the metrics file of an artifact."""
    data = _gh_api("repos/{}/actions/artifacts/{}/zip".format(repo, artifact_id))
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        metrics = archive.read(_METRICS_FILE)
    # Fails on a broken file.
    json.loads(metrics)
    return metrics


def _read_json(path: Path) -> dict:
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def _render(paths: list[Path]) -> str:
    """Returns the markdown of `:report` for the metrics files."""
    args = []
    for path in paths:
        args.append(str(path.resolve()))
    return subprocess.run(
        ["bazel", "run", "//tests/pypi/graph_harness/bench:report", "--", *args],
        check=True,
        capture_output=True,
        text=True,
    ).stdout


def _baseline(repo: str, candidates: list[str], out: Path) -> str | None:
    """Downloads the metrics of the first candidate that has them.

    A candidate whose download or parsing fails is skipped.

    Returns:
        The commit of the baseline, or None if no candidate has metrics.
    """
    for commit in candidates:
        for artifact_id in _find_artifacts(repo, commit):
            try:
                metrics = _download_metrics(repo, artifact_id)
            except (
                subprocess.CalledProcessError,
                zipfile.BadZipFile,
                KeyError,
                ValueError,
            ) as e:
                print(
                    "::warning::Skipping the metrics artifact {} of {}: {}".format(
                        artifact_id, commit, e
                    )
                )
                continue
            out.write_bytes(metrics)
            return commit
    return None


def _header(candidates: list[str], baseline: str | None) -> str:
    if baseline is None:
        return (
            "No baseline metrics in the {} first-parent commits from the "
            "merge base `{}`, so only the head is shown."
        ).format(len(candidates), candidates[0])
    if baseline == candidates[0]:
        return "Baseline: the merge base `{}`.".format(baseline)
    return (
        "Baseline: `{}`, {} commits before the merge base `{}`, which has no metrics."
    ).format(baseline, candidates.index(baseline), candidates[0])


def _exact_status(base: dict, head: dict) -> str:
    """Returns `unchanged` if the fixtures have the same exact metrics."""
    if sorted(base["fixtures"]) != sorted(head["fixtures"]):
        return "changed"
    for name, base_metrics in base["fixtures"].items():
        head_metrics = head["fixtures"][name]
        for key, _ in EXACT:
            if base_metrics.get(key) != head_metrics.get(key):
                return "changed"
    return "unchanged"


def write_report(head: Path, out_dir: Path) -> None:
    """Writes the report of the pull request of `$GITHUB_EVENT_PATH`."""
    with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as f:
        pull_request = json.load(f)["pull_request"]
    repo = os.environ["GITHUB_REPOSITORY"]

    candidates = _candidates(pull_request["head"]["sha"], pull_request["base"]["sha"])
    out_dir.mkdir(parents=True, exist_ok=True)
    base = out_dir / "base.json"
    baseline = _baseline(repo, candidates, base)
    if baseline is None:
        paths = [head]
        status = "no-baseline"
    else:
        paths = [base, head]
        status = _exact_status(_read_json(base), _read_json(head))
        (out_dir / "baseline.txt").write_text(baseline + "\n", encoding="utf-8")
    report = _header(candidates, baseline) + "\n\n" + _render(paths)

    (out_dir / "report.md").write_text(report, encoding="utf-8")
    (out_dir / "pr_number.txt").write_text(
        "{}\n".format(pull_request["number"]), encoding="utf-8"
    )
    (out_dir / "status.txt").write_text(status + "\n", encoding="utf-8")
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as f:
        f.write(report)


def _main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--head", required=True, type=Path)
    parser.add_argument("--out-dir", required=True, type=Path)
    args = parser.parse_args()
    write_report(args.head, args.out_dir)


if __name__ == "__main__":
    _main()
