#!/usr/bin/env python3
"""Posts the uv.lock hub benchmark report as one pull request comment.

It runs in `pypi_bench_comment.yaml` on the `workflow_run` of
`pypi_bench.yaml`, so that it can comment on pull requests from forks. The
report artifact was written by pull request code, so it is untrusted data:
the pull request number must be an integer whose pull request has the head
commit of the run, the report has a size cap, and it is posted as markdown
without mentions or the marker of the comment.

Usage:

    pypi_bench_comment.py --report-dir=DIR

`DIR` has the `report.md` and `pr_number.txt` files of
`pypi_bench_report.py`. The run comes from `$GITHUB_EVENT_PATH`.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

# The hidden marker that finds the comment of a previous run.
MARKER = "<!-- pypi-bench-report -->"

# The size cap of the report, below the 65536 characters of a comment.
MAX_REPORT_BYTES = 60000

# The author of the comments of the workflow.
_BOT = "github-actions[bot]"

_PR_NUMBER_RE = re.compile(r"[1-9][0-9]{0,9}")


def _gh_api(*args: str) -> str:
    return subprocess.run(
        ["gh", "api", *args], check=True, capture_output=True, text=True
    ).stdout


def _read_pr_number(path: Path) -> int:
    text = path.read_text(encoding="utf-8").strip()
    if not _PR_NUMBER_RE.fullmatch(text):
        sys.exit("::error::Expected a pull request number, got {!r}".format(text))
    return int(text)


def _read_report(path: Path) -> str:
    if path.stat().st_size > MAX_REPORT_BYTES:
        sys.exit(
            "::error::The report has {} bytes, more than {}".format(
                path.stat().st_size, MAX_REPORT_BYTES
            )
        )
    return path.read_bytes().decode("utf-8")


def _check_pr(repo: str, pr_number: int, workflow_run: dict) -> None:
    """Exits unless the pull request has the head commit of the run."""
    run_prs = []
    for pull_request in workflow_run["pull_requests"]:
        run_prs.append(pull_request["number"])
    # The list is empty for pull requests from forks.
    if run_prs and pr_number not in run_prs:
        sys.exit(
            "::error::Pull request {} is not one of the run: {}".format(
                pr_number, run_prs
            )
        )
    pull_request = json.loads(_gh_api("repos/{}/pulls/{}".format(repo, pr_number)))
    if pull_request["head"]["sha"] != workflow_run["head_sha"]:
        sys.exit(
            "::error::Pull request {} is at {}, but the run is of {}".format(
                pr_number, pull_request["head"]["sha"], workflow_run["head_sha"]
            )
        )


def _comment_body(report: str) -> str:
    """Returns the comment of a report, without its mentions or marker."""
    report = report.replace(MARKER, "")
    # An HTML entity, so that `@user` does not notify the user.
    report = report.replace("@", "&#64;")
    return "{}\n## uv.lock hub benchmarks\n\n{}".format(MARKER, report)


def _find_comment(repo: str, pr_number: int) -> int | None:
    """Returns the id of the comment of a previous run, if any."""
    ids = _gh_api(
        "--paginate",
        "--jq",
        '.[] | select(.user.login == "{}") | select(.body | startswith("{}")) '
        "| .id".format(_BOT, MARKER),
        "repos/{}/issues/{}/comments".format(repo, pr_number),
    ).split()
    if not ids:
        return None
    return int(ids[0])


def _post(repo: str, pr_number: int, body: str) -> None:
    """Creates the comment or updates the one of a previous run."""
    comment_id = _find_comment(repo, pr_number)
    if comment_id is None:
        method = "POST"
        path = "repos/{}/issues/{}/comments".format(repo, pr_number)
    else:
        method = "PATCH"
        path = "repos/{}/issues/comments/{}".format(repo, comment_id)
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
        json.dump({"body": body}, f)
    try:
        _gh_api("--method", method, "--input", f.name, path)
    finally:
        os.unlink(f.name)


def post_report(report_dir: Path) -> None:
    """Posts the report of the run of `$GITHUB_EVENT_PATH`."""
    with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as f:
        workflow_run = json.load(f)["workflow_run"]
    repo = os.environ["GITHUB_REPOSITORY"]

    pr_number = _read_pr_number(report_dir / "pr_number.txt")
    report = _read_report(report_dir / "report.md")
    _check_pr(repo, pr_number, workflow_run)
    _post(repo, pr_number, _comment_body(report))


def _main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report-dir", required=True, type=Path)
    args = parser.parse_args()
    post_report(args.report_dir)


if __name__ == "__main__":
    _main()
