#!/usr/bin/env python3
"""Reads Buildkite build jobs and job logs with `bk` or the public web API.

Each `bk` call sets `BUILDKITE_ORGANIZATION_SLUG=<org>` in the subprocess
environment so multi-org `~/.config/bk.yaml` setups select the matching org
token without mutating `selected_org`. Public pipelines need no token, so when
`bk` is missing, lacks a token for that org, or fails, the functions here read
the public endpoints instead:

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
import os
import re
import shutil
import subprocess
import sys
import urllib.parse
import urllib.request

DEFAULT_PIPELINE = "bazel/rules-python-python"

# Cap HTTP and `bk` CLI calls so a stalled connection cannot wedge CI monitors.
_HTTP_TIMEOUT_SECONDS = 30
_BK_TIMEOUT_SECONDS = 30

_WEB_ROOT = "https://buildkite.com"
_HOSTS = frozenset(
    [
        # keep-sorted start
        "buildkite.com",
        "www.buildkite.com",
        # keep-sorted end
    ]
)
_NAME = r"[A-Za-z0-9][A-Za-z0-9_-]*"
_NAME_RE = re.compile(rf"\A{_NAME}\Z")
_DIGITS_RE = re.compile(r"\A[0-9]+\Z")
_CONTROL_CHAR_RE = re.compile(r"[\x00-\x1f\x7f-\x9f]")
_HEX = "[0-9a-fA-F]"
_JOB_ID = rf"{_HEX}{{8}}-{_HEX}{{4}}-{_HEX}{{4}}-{_HEX}{{4}}-{_HEX}{{12}}"
# `/<org>/<pipeline>/builds/<n>`, the URL of the build page.
_BUILD_PATH_RE = re.compile(rf"\A/({_NAME})/({_NAME})/builds/([0-9]+)(?:\.json|/|\Z)")
# `/organizations/<org>/pipelines/<pipeline>/builds/<n>/jobs/<job>/...`, the
# URLs of job logs.
_ORG_BUILD_PATH_RE = re.compile(
    rf"\A/organizations/({_NAME})/pipelines/({_NAME})/builds/([0-9]+)"
    rf"(?:/jobs/({_JOB_ID}))?(?:/|\Z)"
)
_JOB_ID_RE = re.compile(rf"\A{_JOB_ID}\Z")
_HEADERS = {
    # keep-sorted start
    "Accept": "application/json",
    "User-Agent": "rules-python-agent",
    # keep-sorted end
}


def is_valid_slug(value: str) -> bool:
    """Returns whether `value` is a valid Buildkite org or pipeline slug."""
    return bool(_NAME_RE.fullmatch(value))


def is_valid_build_number(value: str) -> bool:
    """Returns whether `value` is an ASCII Buildkite build number."""
    return bool(_DIGITS_RE.fullmatch(value))


def bk_env(org: str | None) -> dict[str, str]:
    """Returns a subprocess environment dict for invoking `bk` on `org`.

    Args:
        org: Buildkite organization slug, or None when unknown.

    Returns:
        Copy of `os.environ`, with `BUILDKITE_ORGANIZATION_SLUG` set to `org`
        when `org` is not None.

    Raises:
        ValueError: If `org` is not None and not a valid Buildkite slug.
    """
    env = os.environ.copy()
    if org is None:
        return env
    if not is_valid_slug(org):
        raise ValueError(f"Invalid Buildkite org slug {org!r}.")
    env["BUILDKITE_ORGANIZATION_SLUG"] = org
    return env


def is_job_id(value: str) -> bool:
    """Returns whether `value` is a Buildkite job UUID."""
    return bool(_JOB_ID_RE.fullmatch(value))


def parse_url(url: str) -> tuple[Build, str] | None:
    """Parses a Buildkite build, job or job log URL.

    Args:
        url: e.g. `https://buildkite.com/<org>/<pipeline>/builds/<n>#<job>`,
            `https://buildkite.com/<org>/<pipeline>/builds/<n>/steps/canvas?jid=<job>`
            or
            `https://buildkite.com/organizations/<org>/pipelines/<pipeline>/builds/<n>/jobs/<job>/log`.
            A `sid` query parameter names a step, not a job, and is ignored.

    Returns:
        The build and the job UUID (empty if the URL names no job), or None if
        `url` is not a Buildkite build URL.
    """
    # `urllib.parse.urlsplit` silently strips `\r`, `\n`, and `\t`, so reject
    # control characters before parsing.
    if _CONTROL_CHAR_RE.search(url):
        return None
    parsed = urllib.parse.urlsplit(url)
    if (
        parsed.scheme != "https"
        or parsed.username is not None
        or parsed.password is not None
        or parsed.hostname not in _HOSTS
    ):
        return None
    job_id = ""
    candidates = urllib.parse.parse_qs(parsed.query).get("jid", [])
    candidates.append(parsed.fragment)
    for candidate in candidates:
        if is_job_id(candidate):
            job_id = candidate
            break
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
    if len(parts) != 3 or not _DIGITS_RE.fullmatch(parts[2]):
        raise ValueError(
            f"Invalid Buildkite build '{spec}': expected a build URL, "
            "'<org>/<pipeline>/<number>' or '<number>'."
        )
    for name in parts[:2]:
        if not _NAME_RE.fullmatch(name):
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
        Job records. Each has `web_url` set from its relative `path` when
        present and valid.

    Raises:
        urllib.error.URLError: If the request fails, e.g. for a private
            pipeline.
        ValueError: If the response is not a JSON object with a `records`
            list of dicts, or if Buildkite reports additional job pages
            (`has_next_page` is truthy).
    """
    url = f"{build.web_url}/data/jobs.json"
    req = urllib.request.Request(url, headers=_HEADERS)
    with urllib.request.urlopen(req, timeout=_HTTP_TIMEOUT_SECONDS) as resp:
        data = json.loads(resp.read().decode())
    if not isinstance(data, dict) or not isinstance(data.get("records"), list):
        raise ValueError(f"{url} returned no list of job records.")
    # The undocumented public `/data/jobs.json` endpoint ignores standard page
    # query parameters and exposes no pagination cursor, so fail closed rather
    # than returning a truncated job list.
    if data.get("has_next_page"):
        raise ValueError(
            f"{url} has additional job pages (has_next_page=true); "
            "public pagination is unsupported."
        )
    jobs: list[dict[str, object]] = []
    for record in data["records"]:
        if not isinstance(record, dict):
            raise ValueError(f"{url} returned a non-object job record.")
        path = record.get("path")
        if (
            not record.get("web_url")
            and isinstance(path, str)
            and path.startswith("/")
            and not path.startswith("//")
        ):
            record["web_url"] = _WEB_ROOT + path
        jobs.append(record)
    return jobs


def fetch_jobs(build: Build) -> list[dict[str, object]]:
    """Fetches the jobs of a build with `bk`, or without auth if that fails.

    Args:
        build: The build.

    Returns:
        Job records.

    Raises:
        urllib.error.URLError: If `bk` fails and so does the public endpoint.
        http.client.HTTPException: If the public response breaks off.
        ValueError: If the public endpoint returns no list of job records or
            reports additional unread pages.
    """
    if shutil.which("bk"):
        cmd = [
            "bk",
            "build",
            "view",
            f"--pipeline={build.slug}",
            "--json",
            "--",
            build.number,
        ]
        try:
            res = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=_BK_TIMEOUT_SECONDS,
                env=bk_env(build.org),
            )
        except subprocess.TimeoutExpired:
            reason = f"timed out after {_BK_TIMEOUT_SECONDS}s"
        else:
            if res.returncode == 0:
                try:
                    data = json.loads(res.stdout)
                except json.JSONDecodeError as e:
                    reason = f"invalid JSON: {e}"
                else:
                    if isinstance(data, dict) and isinstance(data.get("jobs"), list):
                        return data["jobs"]
                    reason = "no 'jobs' list in its JSON"
            else:
                reason = _first_line(res.stderr) or f"exit code {res.returncode}"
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
        ValueError: If `job_id` is not a Buildkite UUID or Buildkite returns
            an HTML page instead of the log.
    """
    url = build.job_log_url(job_id)
    req = urllib.request.Request(url, headers={"User-Agent": _HEADERS["User-Agent"]})
    with urllib.request.urlopen(req, timeout=_HTTP_TIMEOUT_SECONDS) as resp:
        content_type = resp.headers.get_content_type()
        content = resp.read()
    if content_type == "text/html":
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
        http.client.HTTPException: If the public response breaks off.
        ValueError: If `job_id` is not a Buildkite UUID or the public URL
            returns an HTML page.
    """
    if not is_job_id(job_id):
        raise ValueError(f"Invalid Buildkite job ID '{job_id}'.")
    if shutil.which("bk"):
        cmd = ["bk", "job", "log", "--no-timestamps", "--", job_id]
        try:
            res = subprocess.run(
                cmd,
                capture_output=True,
                timeout=_BK_TIMEOUT_SECONDS,
                env=bk_env(build.org),
            )
        except subprocess.TimeoutExpired:
            reason = f"timed out after {_BK_TIMEOUT_SECONDS}s"
        else:
            if res.returncode == 0 and res.stdout.strip():
                with open(output_path, "wb") as f:
                    f.write(res.stdout)
                return
            reason = _first_line(res.stderr.decode(errors="replace"))
            if not reason:
                reason = (
                    "empty log"
                    if res.returncode == 0
                    else f"exit code {res.returncode}"
                )
        print(
            f"ℹ️ 'bk job log' failed for job {job_id} ({reason}); "
            "downloading the public log instead.",
            file=sys.stderr,
        )
    content = download_public_job_log(build, job_id)
    with open(output_path, "wb") as f:
        f.write(content)


@dataclasses.dataclass(frozen=True)
class Build:
    """A Buildkite build.

    Raises:
        ValueError: If `org` or `pipeline` is not a valid Buildkite slug, or
            `number` is not ASCII digits.
    """

    # Organization slug, e.g. `bazel-contrib`.
    org: str
    # Pipeline slug, e.g. `rules-python`.
    pipeline: str
    # Build number as a string, e.g. `23`.
    number: str

    def __post_init__(self) -> None:
        if not is_valid_slug(self.org):
            raise ValueError(f"Invalid Buildkite org slug {self.org!r}.")
        if not is_valid_slug(self.pipeline):
            raise ValueError(f"Invalid Buildkite pipeline slug {self.pipeline!r}.")
        if not is_valid_build_number(self.number):
            raise ValueError(f"Invalid Buildkite build number {self.number!r}.")

    @property
    def slug(self) -> str:
        """`<org>/<pipeline>`, the pipeline argument of `bk`."""
        return f"{self.org}/{self.pipeline}"

    @property
    def web_url(self) -> str:
        """The URL of the build page."""
        return f"{_WEB_ROOT}/{self.org}/{self.pipeline}/builds/{self.number}"

    def job_log_url(self, job_id: str) -> str:
        """Returns the URL of the raw log of `job_id`.

        Args:
            job_id: Buildkite job UUID.

        Returns:
            Public raw log download URL for `job_id`.

        Raises:
            ValueError: If `job_id` is not a valid Buildkite job UUID.
        """
        if not is_job_id(job_id):
            raise ValueError(f"Invalid Buildkite job ID '{job_id}'.")
        return f"{_WEB_ROOT}/organizations/{self.org}/pipelines/{self.pipeline}/builds/{self.number}/jobs/{job_id}/download.txt"
