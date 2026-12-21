#!/usr/bin/env python3
"""Reads Buildkite build jobs and job logs with `bk` or the public web API.

The `bk` token works only for the organizations it was created for, e.g.
`bazel` but not `bazel-contrib`. Public pipelines need no token, so when `bk`
is missing or fails, the functions here read the public endpoints instead:

  * `https://buildkite.com/<org>/<pipeline>/builds/<n>/data/jobs.json`: the
    jobs of a build as `{"records": [...]}`.
  * `https://buildkite.com/organizations/<org>/pipelines/<pipeline>/builds/<n>/jobs/<job>/download.txt`:
    the raw log of a job.

Usage:
  import buildkite_web

  build, job_id = buildkite_web.parse_url(
      "https://buildkite.com/bazel-contrib/rules-python/builds/23#<job_uuid>"
  )
  jobs = buildkite_web.fetch_jobs(build)
  buildkite_web.download_job_log(build, job_id, "job.log")
"""

from __future__ import annotations

import dataclasses
import json
import re
import shutil
import subprocess
import sys
import urllib.parse
import urllib.request

DEFAULT_PIPELINE = "bazel/rules-python-python"

_WEB_ROOT = "https://buildkite.com"
_HOSTS = frozenset(["buildkite.com", "www.buildkite.com"])
_NAME = r"[A-Za-z0-9_-]+"
_JOB_ID = r"[0-9a-fA-F-]{36}"
# `/<org>/<pipeline>/builds/<n>`, the URL of the build page.
_BUILD_PATH_RE = re.compile(rf"^/({_NAME})/({_NAME})/builds/(\d+)(?:\.json|/|$)")
# `/organizations/<org>/pipelines/<pipeline>/builds/<n>/jobs/<job>/...`, the
# URLs of job logs.
_ORG_BUILD_PATH_RE = re.compile(
    rf"^/organizations/({_NAME})/pipelines/({_NAME})/builds/(\d+)"
    rf"(?:/jobs/({_JOB_ID}))?(?:/|$)"
)
_JOB_ID_RE = re.compile(_JOB_ID)
_HEADERS = {"Accept": "application/json", "User-Agent": "rules-python-agent"}


@dataclasses.dataclass(frozen=True)
class Build:
    """A Buildkite build."""

    # Organization slug, e.g. `bazel-contrib`.
    org: str
    # Pipeline slug, e.g. `rules-python`.
    pipeline: str
    # Build number as a string, e.g. `23`.
    number: str

    @property
    def slug(self) -> str:
        """`<org>/<pipeline>`, the pipeline argument of `bk`."""
        return f"{self.org}/{self.pipeline}"

    @property
    def web_url(self) -> str:
        """The URL of the build page."""
        return f"{_WEB_ROOT}/{self.org}/{self.pipeline}/builds/{self.number}"

    def job_log_url(self, job_id: str) -> str:
        """Returns the URL of the raw log of `job_id`."""
        return (
            f"{_WEB_ROOT}/organizations/{self.org}/pipelines/{self.pipeline}"
            f"/builds/{self.number}/jobs/{job_id}/download.txt"
        )


def is_job_id(value: str) -> bool:
    """Returns whether `value` is a Buildkite job UUID."""
    return bool(_JOB_ID_RE.fullmatch(value))


def parse_url(url: str) -> tuple[Build, str] | None:
    """Parses a Buildkite build, job or job log URL.

    Args:
        url: e.g. `https://buildkite.com/<org>/<pipeline>/builds/<n>#<job>` or
            `https://buildkite.com/organizations/<org>/pipelines/<pipeline>/builds/<n>/jobs/<job>/log`.

    Returns:
        The build and the job UUID (empty if the URL names no job), or None if
        `url` is not a Buildkite build URL.
    """
    parsed = urllib.parse.urlsplit(url)
    if parsed.netloc not in _HOSTS:
        return None
    job_id = parsed.fragment if is_job_id(parsed.fragment) else ""
    match = _ORG_BUILD_PATH_RE.match(parsed.path)
    if match:
        job_id = match.group(4) or job_id
    else:
        match = _BUILD_PATH_RE.match(parsed.path)
    if not match:
        return None
    return Build(match.group(1), match.group(2), match.group(3)), job_id


def parse_spec(spec: str) -> Build:
    """Parses a build URL, `<org>/<pipeline>/<n>` or a bare build number.

    Args:
        spec: Build URL, `<org>/<pipeline>/<n>`, or `<n>` of
            `DEFAULT_PIPELINE`.

    Returns:
        The build.

    Raises:
        ValueError: If `spec` is none of the above.
    """
    parsed = parse_url(spec)
    if parsed:
        return parsed[0]
    parts = spec.split("/")
    if len(parts) == 1:
        parts = DEFAULT_PIPELINE.split("/") + parts
    if len(parts) != 3 or not parts[2].isdigit():
        raise ValueError(
            f"Invalid Buildkite build '{spec}': expected a build URL, "
            "'<org>/<pipeline>/<number>' or '<number>'."
        )
    for name in parts[:2]:
        if not re.fullmatch(_NAME, name):
            raise ValueError(f"Invalid Buildkite slug '{name}' in '{spec}'.")
    return Build(parts[0], parts[1], parts[2])


def _first_line(text: str) -> str:
    for line in text.splitlines():
        if line.strip():
            return line.strip()
    return ""


def fetch_public_jobs(build: Build) -> list[dict[str, object]]:
    """Fetches the jobs of a public build without auth.

    Args:
        build: The build.

    Returns:
        Job records. Each has `web_url` set from its `path`.

    Raises:
        urllib.error.URLError: If the request fails, e.g. for a private
            pipeline.
        json.JSONDecodeError: If the response is not JSON.
    """
    req = urllib.request.Request(f"{build.web_url}/data/jobs.json", headers=_HEADERS)
    with urllib.request.urlopen(req) as resp:
        data = json.loads(resp.read().decode())
    if data.get("has_next_page"):
        print(
            f"⚠️ Only the first page of jobs of {build.web_url} was read.",
            file=sys.stderr,
        )
    jobs = data.get("records", [])
    for job in jobs:
        if not job.get("web_url") and job.get("path"):
            job["web_url"] = _WEB_ROOT + str(job["path"])
    return jobs


def fetch_jobs(build: Build) -> list[dict[str, object]]:
    """Fetches the jobs of a build with `bk`, or without auth if that fails.

    Args:
        build: The build.

    Returns:
        Job records.

    Raises:
        urllib.error.URLError: If `bk` fails and so does the public endpoint.
        json.JSONDecodeError: If the public endpoint does not return JSON.
    """
    if shutil.which("bk"):
        cmd = ["bk", "build", "view", build.number, "-p", build.slug, "--json"]
        res = subprocess.run(cmd, capture_output=True, text=True)
        reason = _first_line(res.stderr) or f"exit code {res.returncode}"
        if res.returncode == 0:
            try:
                data = json.loads(res.stdout)
            except json.JSONDecodeError as e:
                data = None
                reason = f"invalid JSON: {e}"
            if isinstance(data, dict) and isinstance(data.get("jobs"), list):
                return data["jobs"]
        print(
            f"ℹ️ 'bk build view' failed for {build.slug}#{build.number} "
            f"({reason}); reading the public build instead.",
            file=sys.stderr,
        )
    return fetch_public_jobs(build)


def download_public_job_log(build: Build, job_id: str) -> bytes:
    """Downloads the raw log of a job of a public build without auth.

    Args:
        build: The build.
        job_id: Job UUID.

    Returns:
        The raw log.

    Raises:
        urllib.error.URLError: If the request fails.
        ValueError: If Buildkite returns an HTML page instead of the log.
    """
    url = build.job_log_url(job_id)
    req = urllib.request.Request(url, headers={"User-Agent": _HEADERS["User-Agent"]})
    with urllib.request.urlopen(req) as resp:
        content_type = resp.headers.get("Content-Type", "")
        content = resp.read()
    if content_type.startswith("text/html"):
        raise ValueError(f"{url} returned an HTML page instead of the job log.")
    return content


def download_job_log(build: Build, job_id: str, output_path: str) -> None:
    """Writes the raw log of a job to `output_path`.

    Uses `bk job log`, or the public log URL if `bk` is missing or fails.

    Args:
        build: The build.
        job_id: Job UUID.
        output_path: File to write the log to.

    Raises:
        urllib.error.URLError: If `bk` fails and so does the public URL.
        ValueError: If the public URL returns an HTML page.
    """
    if shutil.which("bk"):
        cmd = ["bk", "job", "log", job_id, "--no-timestamps"]
        res = subprocess.run(cmd, capture_output=True)
        if res.returncode == 0 and res.stdout.strip():
            with open(output_path, "wb") as f:
                f.write(res.stdout)
            return
        reason = _first_line(res.stderr.decode(errors="replace"))
        print(
            f"ℹ️ 'bk job log' failed for job {job_id} "
            f"({reason or f'exit code {res.returncode}'}); "
            "downloading the public log instead.",
            file=sys.stderr,
        )
    content = download_public_job_log(build, job_id)
    with open(output_path, "wb") as f:
        f.write(content)
