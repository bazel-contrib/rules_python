#!/usr/bin/env python3
"""Downloads the cross-built release artifacts of a commit from Buildkite.

BazelCI's "release artifacts: Ubuntu" task cross-builds them for every commit
of main and the release branches and uploads them as artifacts of its job;
see upload_cross_built.sh. This finds a passed build of the commit that wasn't
started by a pull request, waits for it if it's still running, checks the
files against the job's SHA256SUMS, and saves them to OUT_DIR.

The Buildkite REST API needs a token with the read_builds and read_artifacts
scopes in the BUILDKITE_API_TOKEN environment variable.

Usage: download_from_buildkite.py --commit SHA --out-dir OUT_DIR
"""

import argparse
import hashlib
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

_API = "https://api.buildkite.com/v2/organizations/bazel/pipelines/rules-python-python"
# BazelCI appends the platform to the task's name, e.g. "... on :ubuntu: ...".
_JOB_NAME_PREFIX = "release artifacts: Ubuntu on "
_FINISHED_STATES = ("passed", "failed", "canceled", "skipped", "not_run")


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    # The artifact download URLs redirect to presigned storage URLs, which
    # reject requests that also carry the Buildkite token, so redirects are
    # followed by hand, without it.
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def _request(url: str, token: str):
    request = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
    opener = urllib.request.build_opener(_NoRedirect)
    try:
        return opener.open(request, timeout=60)
    except urllib.error.HTTPError as e:
        if e.code in (301, 302, 303, 307, 308):
            return urllib.request.urlopen(e.headers["Location"], timeout=300)
        raise


def _get_json(url: str, token: str):
    with _request(url, token) as response:
        return json.load(response)


def _find_job(build: dict) -> dict | None:
    for job in build.get("jobs", []):
        if (job.get("name") or "").startswith(_JOB_NAME_PREFIX):
            return job
    return None


def _find_build(commit: str, token: str) -> dict | None:
    query = urllib.parse.urlencode({"commit": commit, "per_page": 100})
    builds = _get_json(f"{_API}/builds?{query}", token)
    for build in builds:
        # Builds of pull requests run untrusted code on untrusted agents; only
        # use builds of pushes, e.g. to main or a release branch.
        if build.get("pull_request"):
            continue
        return build
    return None


def _wait_for_job(commit: str, token: str, timeout_s: int) -> tuple[dict, dict]:
    deadline = time.monotonic() + timeout_s
    while True:
        build = _find_build(commit, token)
        job = _find_job(build) if build else None
        if build and job and job.get("state") in _FINISHED_STATES:
            if job["state"] != "passed":
                raise SystemExit(
                    f"::error::{job['name']} {job['state']} in {build['web_url']}"
                )
            return build, job
        if time.monotonic() > deadline:
            where = build["web_url"] if build else f"any build of {commit}"
            raise SystemExit(
                f"::error::No passed release artifacts job in {where} after {timeout_s}s"
            )
        state = job["state"] if job else "not started"
        print(f"Waiting for the release artifacts job ({state})", flush=True)
        time.sleep(60)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--commit", required=True, help="The commit SHA.")
    parser.add_argument("--out-dir", required=True, type=Path)
    parser.add_argument(
        "--timeout",
        type=int,
        default=3600,
        help="Seconds to wait for the build to finish.",
    )
    args = parser.parse_args()

    token = os.environ.get("BUILDKITE_API_TOKEN")
    if not token:
        print("::error::BUILDKITE_API_TOKEN is not set", file=sys.stderr)
        return 1

    build, job = _wait_for_job(args.commit, token, args.timeout)
    print(f"Downloading the artifacts of {job['web_url']}")
    artifacts = _get_json(
        f"{_API}/builds/{build['number']}/jobs/{job['id']}/artifacts?per_page=100",
        token,
    )

    args.out_dir.mkdir(parents=True, exist_ok=True)
    files = {}
    for artifact in artifacts:
        # upload_cross_built.sh uploads release-artifacts/<file>.
        name = Path(artifact["path"]).name
        with _request(artifact["download_url"], token) as response:
            files[name] = response.read()
    if "SHA256SUMS" not in files:
        print(f"::error::{job['web_url']} has no SHA256SUMS artifact")
        return 1

    expected = {}
    for line in files.pop("SHA256SUMS").decode().splitlines():
        digest, name = line.split(maxsplit=1)
        expected[name.lstrip("*")] = digest
    if set(expected) != set(files):
        print(
            f"::error::Artifacts {sorted(files)} don't match SHA256SUMS {sorted(expected)}"
        )
        return 1
    for name, data in sorted(files.items()):
        if hashlib.sha256(data).hexdigest() != expected[name]:
            print(f"::error::{name} doesn't match its SHA256SUMS entry")
            return 1
        path = args.out_dir / name
        path.write_bytes(data)
        path.chmod(0o755)
        print(f"  {name} ({len(data)} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
