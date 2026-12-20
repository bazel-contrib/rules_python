#!/usr/bin/env python3
"""Posts the uv.lock hub benchmark report as one pull request comment.

It runs in `pypi_bench_comment.yaml` on the `workflow_run` of
`pypi_bench.yaml`, so that it can comment on pull requests from forks. The
report artifact was written by pull request code, so it is untrusted data:
the pull request number must be an integer and the only open pull request
with the head commit, branch and repository of the run, the report has a size
cap, and it is posted as markdown without mentions or the marker of the
comment. The marker has the id and the attempt of the run, so that the report
of an older run does not replace the one of a newer run.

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

# The start of the hidden marker that finds the comment of a previous run.
MARKER_PREFIX = "<!-- pypi-bench-report"

# The hidden marker of the comment of a run.
_MARKER_TEMPLATE = MARKER_PREFIX + " run_id={} run_attempt={} -->"

_MARKER_RE = re.compile(
    re.escape(MARKER_PREFIX) + r" run_id=([0-9]{1,20}) run_attempt=([0-9]{1,10}) -->"
)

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
    """Exits unless the pull request is the only open one of the run.

    The `pull_requests` of the run are empty for pull requests from forks, so
    the pull request is found by the head commit, branch and repository of
    the run instead.
    """
    head_repo = workflow_run["head_repository"]["full_name"]
    matches = []
    lines = _gh_api(
        "--paginate",
        "--jq",
        ".[] | {number, sha: .head.sha, ref: .head.ref, repo: .head.repo.full_name}",
        "repos/{}/pulls?state=open&per_page=100".format(repo),
    ).splitlines()
    for line in lines:
        pull_request = json.loads(line)
        if (
            pull_request["sha"] == workflow_run["head_sha"]
            and pull_request["ref"] == workflow_run["head_branch"]
            and pull_request["repo"] == head_repo
        ):
            matches.append(pull_request["number"])
    if matches != [pr_number]:
        sys.exit(
            "::error::Expected pull request {} to be the only open one of {} "
            "at {}, got {}".format(
                pr_number, head_repo, workflow_run["head_sha"], matches
            )
        )


def _comment_body(report: str, marker: str) -> str:
    """Returns the comment of a report, without its mentions or marker."""
    report = report.replace(MARKER_PREFIX, "")
    # An HTML entity, so that `@user` does not notify the user.
    report = report.replace("@", "&#64;")
    return "{}\n{}".format(marker, report)


def _find_comment(repo: str, pr_number: int) -> tuple[int, tuple[int, int]] | None:
    """Returns the id and the run of the comment of a previous run, if any.

    The run is the `(id, attempt)` of the marker, `(0, 0)` for a marker
    without them.
    """
    lines = _gh_api(
        "--paginate",
        "--jq",
        '.[] | select(.user.login == "{}") | select(.body | startswith("{}")) '
        '| [.id, (.body | split("\\n") | .[0])] | @tsv'.format(_BOT, MARKER_PREFIX),
        "repos/{}/issues/{}/comments".format(repo, pr_number),
    ).splitlines()
    if not lines:
        return None
    comment_id, marker = lines[0].split("\t", 1)
    match = _MARKER_RE.fullmatch(marker)
    if match is None:
        return int(comment_id), (0, 0)
    return int(comment_id), (int(match.group(1)), int(match.group(2)))


def _post(repo: str, pr_number: int, report: str, run: tuple[int, int]) -> None:
    """Creates the comment or updates the one of an older run."""
    body = _comment_body(report, _MARKER_TEMPLATE.format(*run))
    comment = _find_comment(repo, pr_number)
    if comment is None:
        method = "POST"
        path = "repos/{}/issues/{}/comments".format(repo, pr_number)
    elif comment[1] >= run:
        print(
            "Keeping comment {}: it is of run {}, newer than or equal to {}".format(
                comment[0], comment[1], run
            )
        )
        return
    else:
        method = "PATCH"
        path = "repos/{}/issues/comments/{}".format(repo, comment[0])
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
    run = (workflow_run["id"], workflow_run["run_attempt"])
    _post(repo, pr_number, report, run)


def _main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--report-dir", required=True, type=Path)
    args = parser.parse_args()
    post_report(args.report_dir)


if __name__ == "__main__":
    _main()
