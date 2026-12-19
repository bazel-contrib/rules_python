#!/usr/bin/env python3
"""Downloads the cross-built release artifacts of a commit from Buildkite.

The release artifacts job of dev/buildkite/pipeline.py cross-builds them in the
bazel-contrib organization's shared Buildkite pipeline and uploads them as
artifacts of the job; see cross_build.sh. The pipeline is public, so its build
data and artifacts can be read without a Buildkite token.

This finds the commit's Buildkite builds through the commit's GitHub statuses,
keeps those that Buildkite says ran for the commit on main or a release branch
(not for a pull request), waits for the release artifacts job, and downloads
its files. It checks each file against the SHA-256 that Buildkite recorded
when the job uploaded it, so a file changed later in the storage bucket, which
untrusted jobs can also write to, is rejected, and checks that the files match
the job's SHA256SUMS. It writes the runfiles wheel to WHEEL_DIR and the other
files to OUT_DIR.

The GitHub API calls use the GITHUB_TOKEN environment variable if it's set.

Usage: download_from_buildkite.py --commit SHA --out-dir OUT_DIR --wheel-dir WHEEL_DIR
"""

import argparse
import hashlib
import json
import os
import re
import sys
import time
import urllib.request
from pathlib import Path

_BUILDKITE = "https://buildkite.com"
# The bazel-contrib pipeline that runs dev/buildkite/pipeline.py.
_PIPELINE = "bazel-contrib/rules-python"
_GITHUB_STATUSES = (
    "https://api.github.com/repos/bazel-contrib/rules_python/commits/{}/statuses"
)
_BUILD_URL = re.compile(rf"^{_BUILDKITE}/{_PIPELINE}/builds/(\d+)$")
# The key of the job in dev/buildkite/pipeline.py.
_JOB_KEY = "release-artifacts"
_RELEASE_BRANCH = re.compile(r"^(main|release/\d+\.\d+)$")


def _get(url: str, headers: dict[str, str] | None = None) -> bytes:
    request = urllib.request.Request(url, headers=headers or {})
    with urllib.request.urlopen(request, timeout=300) as response:
        return response.read()


def _get_json(url: str, headers: dict[str, str] | None = None):
    return json.loads(_get(url, {"Accept": "application/json", **(headers or {})}))


def _build_numbers(commit: str) -> list[int]:
    """Returns the Buildkite builds that the commit's statuses link to."""
    headers = {"Accept": "application/vnd.github+json"}
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    statuses = _get_json(_GITHUB_STATUSES.format(commit) + "?per_page=100", headers)
    numbers = set()
    for status in statuses:
        match = _BUILD_URL.match(status.get("target_url") or "")
        if match:
            numbers.add(int(match.group(1)))
    return sorted(numbers, reverse=True)


def _trusted_build(number: int, commit: str, allow_pull_requests: bool) -> dict | None:
    """Returns the build's data if it built the commit outside a pull request."""
    build = _get_json(f"{_BUILDKITE}/{_PIPELINE}/builds/{number}.json")
    if build.get("commit_id") != commit:
        return None
    if allow_pull_requests:
        return build
    # Pull request builds run untrusted code.
    if build.get("pull_request"):
        return None
    if not _RELEASE_BRANCH.match(build.get("branch_name") or ""):
        return None
    return build


def _release_job(number: int) -> dict | None:
    jobs = _get_json(f"{_BUILDKITE}/{_PIPELINE}/builds/{number}/data/jobs.json")
    for job in jobs["records"]:
        if job.get("step_key") == _JOB_KEY:
            return job
    return None


def _wait_for_job(
    commit: str,
    build_number: int | None,
    allow_pull_requests: bool,
    timeout_s: int,
) -> dict:
    deadline = time.monotonic() + timeout_s
    while True:
        numbers = [build_number] if build_number else _build_numbers(commit)
        waiting = []
        for number in numbers:
            if not _trusted_build(number, commit, allow_pull_requests):
                continue
            job = _release_job(number)
            if not job:
                continue
            if job["state"] == "finished":
                if job.get("passed"):
                    return job
                print(f"::warning::{_BUILDKITE}{job['path']} failed")
                continue
            waiting.append(f"{_BUILDKITE}{job['path']} ({job['state']})")
        if time.monotonic() > deadline:
            raise SystemExit(
                f"::error::No passed release artifacts job for {commit} after"
                f" {timeout_s}s; checked builds {numbers}"
            )
        print(f"Waiting for {', '.join(waiting) or f'a build of {commit}'}", flush=True)
        time.sleep(60)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--commit", required=True, help="The full commit SHA.")
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument("--wheel-dir", required=True, type=Path)
    parser.add_argument(
        "--build",
        type=int,
        help="The Buildkite build number, instead of finding it from the statuses.",
    )
    parser.add_argument(
        "--allow-pull-request-builds",
        action="store_true",
        help="Accept pull request builds too. Only for testing the script.",
    )
    parser.add_argument(
        "--timeout",
        type=int,
        default=3600,
        help="Seconds to wait for the build to finish.",
    )
    args = parser.parse_args()

    job = _wait_for_job(
        args.commit, args.build, args.allow_pull_request_builds, args.timeout
    )
    print(f"Downloading the artifacts of {_BUILDKITE}{job['path']}")
    artifacts = _get_json(f"{_BUILDKITE}{job['base_path']}/artifacts")

    files = {}
    for artifact in artifacts:
        # cross_build.sh uploads release-artifacts/<file>.
        name = Path(artifact["path"]).name
        # The URL redirects to the file in the storage bucket.
        data = _get(f"{_BUILDKITE}{artifact['url']}")
        if hashlib.sha256(data).hexdigest() != artifact["sha256sum"]:
            print(f"::error::{name} doesn't match the SHA-256 that Buildkite recorded")
            return 1
        files[name] = data
    if "SHA256SUMS" not in files:
        print(f"::error::{_BUILDKITE}{job['path']} has no SHA256SUMS artifact")
        return 1

    expected = {}
    for line in files.pop("SHA256SUMS").decode().splitlines():
        digest, name = line.split(maxsplit=1)
        expected[name.lstrip("*")] = digest
    if set(expected) != set(files):
        print(
            f"::error::Artifacts {sorted(files)} don't match SHA256SUMS"
            f" {sorted(expected)}"
        )
        return 1

    if not any(name.endswith(".whl") for name in files):
        print(f"::error::{_BUILDKITE}{job['path']} has no wheel artifact")
        return 1

    args.out_dir.mkdir(parents=True, exist_ok=True)
    args.wheel_dir.mkdir(parents=True, exist_ok=True)
    for name, data in sorted(files.items()):
        if hashlib.sha256(data).hexdigest() != expected[name]:
            print(f"::error::{name} doesn't match its SHA256SUMS entry")
            return 1
        if name.endswith(".whl"):
            path = args.wheel_dir / name
            path.write_bytes(data)
        else:
            path = args.out_dir / name
            path.write_bytes(data)
            path.chmod(0o755)
        print(f"  {name} ({len(data)} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
