#!/usr/bin/env python3
"""Gets Buildkite build results with `bk`, or without auth for public builds.

Usage:
  get_buildkite_results.py <pr_number | build_url | org/pipeline/number>
      [--jobs <glob>] [--download]

For a PR number, the script reads the build of its
`buildkite_web.DEFAULT_PIPELINE` check. Without `--jobs` and `--download`, it
shows the build with `bk build view`. Otherwise, or when `bk` is missing or
cannot read the org of the build, it lists the jobs matching `--jobs`, and
`--download` writes their logs to `<job_name>_<job_id>.log` in the current
directory.
"""

import argparse
import fnmatch
import http.client
import json
import pathlib
import re
import shutil
import subprocess
import sys

# Skill scripts run directly from the source tree, not through Bazel, so put
# the shared `.agents/scripts` on the import path.
_SCRIPTS_DIR = str(pathlib.Path(__file__).resolve().parents[3] / "scripts")
if _SCRIPTS_DIR not in sys.path:
    sys.path.append(_SCRIPTS_DIR)
import buildkite_web  # noqa: E402

# Cap `bk build view` so a stalled CLI call falls back cleanly.
_BK_TIMEOUT_SECONDS = 30
_FETCH_ERRORS = (OSError, ValueError, http.client.HTTPException)


def check_cli(cmd_name, install_url):
    try:
        subprocess.run(
            [cmd_name, "--version"],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    except Exception:
        print(
            f"❌ Error: '{cmd_name}' CLI is not installed or not in PATH.",
            file=sys.stderr,
        )
        print(f"Please install it from {install_url}", file=sys.stderr)
        sys.exit(1)


def get_build_url_from_pr(pr_number):
    """Returns the build URL of the `DEFAULT_PIPELINE` check of a PR."""
    check_cli("gh", "https://cli.github.com/")
    cmd = ["gh", "pr", "checks", str(pr_number), "--json", "name,link"]
    try:
        res = subprocess.run(cmd, capture_output=True, text=True, check=True)
    except subprocess.CalledProcessError as e:
        print(f"❌ Error fetching PR checks: {e.stderr}", file=sys.stderr)
        sys.exit(1)
    others = []
    for check in json.loads(res.stdout):
        link = check.get("link", "")
        parsed = buildkite_web.parse_url(link)
        if not parsed:
            continue
        if parsed[0].slug == buildkite_web.DEFAULT_PIPELINE:
            return parsed[0].web_url
        others.append(link)
    print(
        f"❌ No '{buildkite_web.DEFAULT_PIPELINE}' Buildkite check found for "
        f"PR #{pr_number}. Pass the build URL of another Buildkite check "
        f"instead: {', '.join(others) or 'none found'}.",
        file=sys.stderr,
    )
    sys.exit(1)


def view_with_bk(build):
    """Shows the build with `bk`.

    Args:
        build: Parsed `buildkite_web.Build` target to inspect.

    Returns:
        False if `bk` is missing, times out, or cannot read the build.
    """
    if shutil.which("bk") is None:
        return False
    cmd = [
        "bk",
        "build",
        "view",
        f"--pipeline={build.slug}",
        "--",
        build.number,
    ]
    try:
        res = subprocess.run(
            cmd,
            timeout=_BK_TIMEOUT_SECONDS,
            env=buildkite_web.bk_env(build.org),
        )
    except subprocess.TimeoutExpired:
        print(
            f"ℹ️ 'bk' timed out reading build '{build.web_url}'; reading the "
            "public build instead.",
            file=sys.stderr,
        )
        return False
    if res.returncode != 0:
        print(
            f"ℹ️ 'bk' cannot read build '{build.web_url}'; reading the public "
            "build instead.",
            file=sys.stderr,
        )
        return False
    return True


def list_jobs(build, job_glob, download, *, use_bk=True):
    """Lists the jobs of a build and downloads their logs.

    Args:
        build: Parsed `buildkite_web.Build` target to query.
        job_glob: Optional `fnmatch` pattern filtering job names.
        download: Whether to download matching script job logs to disk.
        use_bk: Whether to try `bk` before falling back to public endpoints.

    Returns:
        The number of logs that failed to download.

    Raises:
        OSError, ValueError, http.client.HTTPException: If the jobs cannot be
            fetched.
    """
    if use_bk:
        jobs = buildkite_web.fetch_jobs(build)
    else:
        jobs = buildkite_web.fetch_public_jobs(build)
    print(f"Build {build.web_url}: {len(jobs)} jobs")
    failures = 0
    for job in jobs:
        name = str(job.get("name") or job.get("label") or "")
        if job_glob and not fnmatch.fnmatch(name, job_glob):
            continue
        job_id = str(job.get("id") or "")
        print(f"{job.get('state')}\texit={job.get('exit_status')}\t{job_id}\t{name}")
        if not download or not job_id or job.get("type") != "script":
            continue
        if not buildkite_web.is_job_id(job_id):
            failures += 1
            print(
                f"⚠️ Skipping download for invalid Buildkite job ID {job_id!r}.",
                file=sys.stderr,
            )
            continue
        safe_name = re.sub(r"[^a-zA-Z0-9]", "_", name)
        log_path = f"{safe_name}_{job_id}.log"
        try:
            buildkite_web.download_job_log(build, job_id, log_path)
        except _FETCH_ERRORS as e:
            failures += 1
            print(f"⚠️ Could not download the log of {job_id}: {e!r}", file=sys.stderr)
            continue
        print(f"📥 Wrote {log_path}", file=sys.stderr)
    return failures


def main(argv=None):
    parser = argparse.ArgumentParser(
        description="Gets Buildkite build results using the 'bk' CLI."
    )
    parser.add_argument(
        "pr", help="PR number, Build URL, or Build ID (org/pipeline/build)"
    )
    parser.add_argument(
        "--jobs",
        help="Glob-style filtering of job names to display or download",
    )
    parser.add_argument("--download", action="store_true", help="Download job logs")
    args = parser.parse_args(argv)

    target = args.pr
    if target.isdigit() and len(target) < 10:
        print(
            f"🔍 Inspecting PR #{target} via gh to find Buildkite URL...",
            file=sys.stderr,
        )
        target = get_build_url_from_pr(target)

    try:
        build = buildkite_web.parse_spec(target)
    except ValueError as e:
        print(f"❌ {e}", file=sys.stderr)
        sys.exit(1)
    print(f"🚀 Querying Buildkite for build: {build.web_url}\n", file=sys.stderr)

    use_bk = True
    if not args.jobs and not args.download:
        if view_with_bk(build):
            return
        use_bk = False
    try:
        failures = list_jobs(build, args.jobs, args.download, use_bk=use_bk)
    except _FETCH_ERRORS as e:
        print(f"❌ Could not fetch the jobs of {build.web_url}: {e!r}", file=sys.stderr)
        sys.exit(1)
    if failures:
        print(f"❌ {failures} job log(s) failed to download.", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
