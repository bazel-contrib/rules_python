#!/usr/bin/env python3
"""Writes the uv.lock hub benchmark report of a pull request.

It runs in `pypi_bench.yaml` after the metrics of the head are built. It
finds the metrics artifact of the merge base of the pull request with its
base branch, or of the nearest older first-parent commit that has one,
renders the report with `//tests/pypi/graph_harness/bench:report` and
writes it to the job summary and to `<out-dir>/report.md`, together with the
pull request number in `<out-dir>/pr_number.txt` for
`pypi_bench_comment.py`.

Usage:

    pypi_bench_report.py --head=metrics.json --out-dir=DIR

The `--head` file is the `metrics.json` of `:metrics_ci`. The details of
the pull request come from `$GITHUB_EVENT_PATH`.
"""

import argparse
import io
import json
import os
import subprocess
import zipfile
from pathlib import Path

# The prefix of the artifact name of the metrics of a commit of main, see
# pypi_bench.yaml.
ARTIFACT_PREFIX = "pypi-bench-metrics-"

# The number of first-parent commits, from the merge base back, that are
# searched for a baseline.
MAX_BASELINE_COMMITS = 50

# The file of the metrics in the artifact.
_METRICS_FILE = "metrics.json"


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


def _find_artifact(repo: str, commit: str) -> int | None:
    """Returns the id of the unexpired metrics artifact of a commit."""
    path = "repos/{}/actions/artifacts?name={}{}".format(repo, ARTIFACT_PREFIX, commit)
    for artifact in json.loads(_gh_api(path))["artifacts"]:
        if not artifact["expired"]:
            return artifact["id"]
    return None


def _download_metrics(repo: str, artifact_id: int, out: Path) -> None:
    """Writes the metrics file of an artifact to `out`."""
    data = _gh_api("repos/{}/actions/artifacts/{}/zip".format(repo, artifact_id))
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        out.write_bytes(archive.read(_METRICS_FILE))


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

    Returns:
        The commit of the baseline, or None if no candidate has metrics.
    """
    for commit in candidates:
        artifact_id = _find_artifact(repo, commit)
        if artifact_id is not None:
            _download_metrics(repo, artifact_id, out)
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
    else:
        paths = [base, head]
    report = _header(candidates, baseline) + "\n\n" + _render(paths)

    (out_dir / "report.md").write_text(report, encoding="utf-8")
    (out_dir / "pr_number.txt").write_text(
        "{}\n".format(pull_request["number"]), encoding="utf-8"
    )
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
