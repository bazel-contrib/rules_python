#!/usr/bin/env python3
"""Unit tests for buildkite_web.py."""

import io
import json
import os
import shutil
import subprocess
import tempfile
import unittest
import urllib.error
import urllib.request
from email.message import Message
from pathlib import Path
from unittest import mock

import buildkite_web

_JOB_ID = "01a298dc-9269-4154-8146-59bdece58f4d"
_STEP_ID = "01a298dc-9260-492e-8dc3-b0ac872f9d9f"
_BUILD = buildkite_web.Build("bazel-contrib", "rules-python", "23")
_LOG_URL = f"https://buildkite.com/organizations/bazel-contrib/pipelines/rules-python/builds/23/jobs/{_JOB_ID}/download.txt"
_PUBLIC_JOBS = {
    "records": [
        {
            "id": _JOB_ID,
            "name": ":pipeline: Set up test jobs",
            "state": "finished",
            "exit_status": 127,
            "path": f"/bazel-contrib/rules-python/builds/23#{_JOB_ID}",
        }
    ],
    "has_next_page": False,
}


def _completed(returncode: int, stdout="", stderr=""):
    return subprocess.CompletedProcess(
        args=[], returncode=returncode, stdout=stdout, stderr=stderr
    )


class _FakeResponse(io.BytesIO):
    """Stands in for the response of `urllib.request.urlopen`."""

    def __init__(self, body: bytes, content_type: str = "application/json"):
        super().__init__(body)
        self.headers = Message()
        self.headers["Content-Type"] = content_type


class ParseTest(unittest.TestCase):
    def test_parse_url(self) -> None:
        cases = {
            "https://buildkite.com/bazel-contrib/rules-python/builds/23": "",
            "https://buildkite.com/bazel-contrib/rules-python/builds/23.json": "",
            f"https://buildkite.com/bazel-contrib/rules-python/builds/23#{_JOB_ID}": _JOB_ID,
            f"https://www.buildkite.com/organizations/bazel-contrib/pipelines/rules-python/builds/23/jobs/{_JOB_ID}/log": _JOB_ID,
            _LOG_URL: _JOB_ID,
            f"https://BuildKite.com:443/bazel-contrib/rules-python/builds/23#{_JOB_ID}": _JOB_ID,
            f"https://buildkite.com/bazel-contrib/rules-python/builds/23/steps/canvas?jid={_JOB_ID}": _JOB_ID,
            f"https://buildkite.com/bazel-contrib/rules-python/builds/23?jid={_JOB_ID}#{_STEP_ID}": _JOB_ID,
            # `sid` names a step, not a job.
            f"https://buildkite.com/bazel-contrib/rules-python/builds/23/steps/canvas?sid={_STEP_ID}": "",
            "https://buildkite.com/bazel-contrib/rules-python/builds/23#not-a-uuid": "",
            "https://buildkite.com/bazel-contrib/rules-python/builds/23#"
            + "-" * 36: "",
        }
        for url, job_id in cases.items():
            with self.subTest(url=url):
                self.assertEqual(buildkite_web.parse_url(url), (_BUILD, job_id))

    def test_parse_url_rejects_other_urls(self) -> None:
        for url in (
            "https://evil.com/bazel-contrib/rules-python/builds/23",
            "https://buildkite.com.evil.com/bazel-contrib/rules-python/builds/23",
            "https://buildkite.com/bazel-contrib/rules-python",
            "https://github.com/bazel-contrib/rules_python/actions/runs/1/job/2",
            "http://buildkite.com/bazel-contrib/rules-python/builds/23",
            "javascript://buildkite.com/bazel-contrib/rules-python/builds/23",
            "https://user@buildkite.com/bazel-contrib/rules-python/builds/23",
            "https://buildkite.com/-org/rules-python/builds/23",
            "https://buildkite.com/bazel-contrib/-pipe/builds/23",
            "https://buildkite.com/bazel-contrib/rules-python/builds/²",
            "https://buildkite.com/bazel-contrib/rules-python/builds/23\n",
            "23",
        ):
            with self.subTest(url=url):
                self.assertIsNone(buildkite_web.parse_url(url))

    def test_is_job_id(self) -> None:
        self.assertTrue(buildkite_web.is_job_id(_JOB_ID))
        self.assertTrue(buildkite_web.is_job_id(_JOB_ID.upper()))
        for value in (
            "",
            "-" * 36,
            _JOB_ID.replace("-", "") + "abcd",
            _JOB_ID + "0",
            _JOB_ID + "\n",
        ):
            with self.subTest(value=value):
                self.assertFalse(buildkite_web.is_job_id(value))

    def test_parse_spec(self) -> None:
        cases = {
            "https://buildkite.com/bazel-contrib/rules-python/builds/23": _BUILD,
            "bazel-contrib/rules-python/23": _BUILD,
            "15707": buildkite_web.Build("bazel", "rules-python-python", "15707"),
        }
        for spec, build in cases.items():
            with self.subTest(spec=spec):
                self.assertEqual(buildkite_web.parse_spec(spec), build)

    def test_parse_spec_rejects_invalid(self) -> None:
        for spec in (
            "",
            "a/b",
            "a/b/c",
            "../b/1",
            "-org/pipe/1",
            "org/-pipe/1",
            "a/b/²",
            "²",
            "a/b/1\n",
            "https://evil.com/a/b/builds/1",
        ):
            with self.subTest(spec=spec):
                with self.assertRaises(ValueError):
                    buildkite_web.parse_spec(spec)

    def test_bk_env_sets_validated_org_without_mutating_environ(self) -> None:
        with mock.patch.dict(
            os.environ,
            {"BUILDKITE_ORGANIZATION_SLUG": "bazel", "KEEP": "1"},
            clear=True,
        ):
            env = buildkite_web.bk_env("bazel-contrib")
            self.assertEqual(env["BUILDKITE_ORGANIZATION_SLUG"], "bazel-contrib")
            self.assertEqual(env["KEEP"], "1")
            self.assertEqual(os.environ["BUILDKITE_ORGANIZATION_SLUG"], "bazel")

            inherited = buildkite_web.bk_env(None)
            self.assertEqual(inherited["BUILDKITE_ORGANIZATION_SLUG"], "bazel")

        with mock.patch.dict(os.environ, {"KEEP": "1"}, clear=True):
            inherited = buildkite_web.bk_env(None)
            self.assertNotIn("BUILDKITE_ORGANIZATION_SLUG", inherited)
            self.assertEqual(inherited["KEEP"], "1")

    def test_bk_env_rejects_invalid_org_slugs(self) -> None:
        for bad_org in (
            "",
            "-org",
            "../etc",
            "org/sub",
            "org name",
            "org\nbad",
            "org=1",
        ):
            with self.subTest(bad_org=bad_org):
                self.assertFalse(buildkite_web.is_valid_slug(bad_org))
                with self.assertRaises(ValueError) as ctx:
                    buildkite_web.bk_env(bad_org)
                self.assertNotIn("\n", str(ctx.exception))
                self.assertIn(repr(bad_org), str(ctx.exception))

    def test_build_rejects_invalid_fields(self) -> None:
        invalid_cases = (
            ("", "rules-python", "23"),
            ("../evil", "rules-python", "23"),
            ("org\nbad", "rules-python", "23"),
            ("bazel-contrib", "", "23"),
            ("bazel-contrib", "-pipe", "23"),
            ("bazel-contrib", "a/b", "23"),
            ("bazel-contrib", "rules-python", ""),
            ("bazel-contrib", "rules-python", "abc"),
            ("bazel-contrib", "rules-python", "²"),
            ("bazel-contrib", "rules-python", "23\n"),
        )
        for org, pipeline, number in invalid_cases:
            with self.subTest(org=org, pipeline=pipeline, number=number):
                with self.assertRaises(ValueError) as ctx:
                    buildkite_web.Build(org, pipeline, number)
                self.assertNotIn("\n", str(ctx.exception))

    def test_urls(self) -> None:
        self.assertEqual(_BUILD.slug, "bazel-contrib/rules-python")
        self.assertEqual(
            _BUILD.web_url, "https://buildkite.com/bazel-contrib/rules-python/builds/23"
        )
        self.assertEqual(_BUILD.job_log_url(_JOB_ID), _LOG_URL)
        for bad_id in ("", "../etc/passwd", "--help", _JOB_ID + "\n"):
            with self.subTest(bad_id=bad_id):
                with self.assertRaises(ValueError):
                    _BUILD.job_log_url(bad_id)


@mock.patch.object(urllib.request, "urlopen", autospec=True)
@mock.patch.object(subprocess, "run", autospec=True)
class FetchJobsTest(unittest.TestCase):
    def _assert_public_jobs(self, jobs, mock_urlopen: mock.MagicMock) -> None:
        self.assertEqual(len(jobs), 1)
        self.assertEqual(
            jobs[0]["web_url"],
            f"https://buildkite.com/bazel-contrib/rules-python/builds/23#{_JOB_ID}",
        )
        (req,), kwargs = mock_urlopen.call_args
        self.assertEqual(
            req.full_url,
            "https://buildkite.com/bazel-contrib/rules-python/builds/23/data/jobs.json",
        )
        self.assertEqual(kwargs.get("timeout"), 30)

    @mock.patch.object(shutil, "which", autospec=True, return_value="/bin/bk")
    def test_uses_bk(self, unused_which, mock_run, mock_urlopen) -> None:
        mock_run.return_value = _completed(0, stdout='{"jobs": [{"id": "x"}]}')
        self.assertEqual(buildkite_web.fetch_jobs(_BUILD), [{"id": "x"}])
        mock_run.assert_called_once()
        (cmd,), kwargs = mock_run.call_args
        self.assertEqual(
            cmd,
            [
                "bk",
                "build",
                "view",
                "--pipeline=bazel-contrib/rules-python",
                "--json",
                "--",
                "23",
            ],
        )
        self.assertEqual(kwargs["capture_output"], True)
        self.assertEqual(kwargs["text"], True)
        self.assertEqual(kwargs["timeout"], 30)
        self.assertEqual(kwargs["env"]["BUILDKITE_ORGANIZATION_SLUG"], "bazel-contrib")
        mock_urlopen.assert_not_called()

    @mock.patch.object(shutil, "which", autospec=True, return_value="/bin/bk")
    def test_falls_back_when_bk_fails(self, unused_which, mock_run, mock_urlopen):
        mock_run.return_value = _completed(
            1,
            stderr="Error: GET https://api.buildkite.com/v2/organizations/bazel-contrib/pipelines/rules-python/builds/23: 404 No organization found",
        )
        mock_urlopen.return_value = _FakeResponse(json.dumps(_PUBLIC_JOBS).encode())
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            jobs = buildkite_web.fetch_jobs(_BUILD)
        self._assert_public_jobs(jobs, mock_urlopen)
        self.assertIn("404 No organization found", stderr.getvalue())

    @mock.patch.object(shutil, "which", autospec=True, return_value="/bin/bk")
    def test_falls_back_when_bk_times_out(self, unused_which, mock_run, mock_urlopen):
        mock_run.side_effect = subprocess.TimeoutExpired(["bk"], 30)
        mock_urlopen.return_value = _FakeResponse(json.dumps(_PUBLIC_JOBS).encode())
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            jobs = buildkite_web.fetch_jobs(_BUILD)
        self._assert_public_jobs(jobs, mock_urlopen)
        self.assertIn("timed out after 30s", stderr.getvalue())

    @mock.patch.object(shutil, "which", autospec=True, return_value="/bin/bk")
    def test_falls_back_when_bk_output_is_unusable(
        self, unused_which, mock_run, mock_urlopen
    ) -> None:
        cases = {
            "not json": "invalid JSON",
            '{"state": "passed"}': "no 'jobs' list",
            '[{"id": "x"}]': "no 'jobs' list",
        }
        for stdout, reason in cases.items():
            with self.subTest(stdout=stdout):
                mock_run.return_value = _completed(0, stdout=stdout)
                mock_urlopen.return_value = _FakeResponse(
                    json.dumps(_PUBLIC_JOBS).encode()
                )
                with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                    jobs = buildkite_web.fetch_jobs(_BUILD)
                self._assert_public_jobs(jobs, mock_urlopen)
                self.assertIn(reason, stderr.getvalue())

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_rejects_next_page(self, unused_which, mock_run, mock_urlopen):
        data = dict(_PUBLIC_JOBS, has_next_page=True)
        mock_urlopen.return_value = _FakeResponse(json.dumps(data).encode())
        with self.assertRaises(ValueError) as ctx:
            buildkite_web.fetch_jobs(_BUILD)
        self.assertIn("has_next_page=true", str(ctx.exception))

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_rejects_unexpected_public_json(
        self, unused_which, mock_run, mock_urlopen
    ) -> None:
        for body in (
            b"[]",
            b'"records"',
            b"{}",
            b'{"records": {}}',
            b'{"records": ["bad"]}',
        ):
            with self.subTest(body=body):
                mock_urlopen.return_value = _FakeResponse(body)
                with self.assertRaises(ValueError):
                    buildkite_web.fetch_jobs(_BUILD)

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_ignores_authority_escaping_paths(
        self, unused_which, mock_run, mock_urlopen
    ) -> None:
        for bad_path in ("@evil.com/x", "//evil.com/x", "relative/path"):
            with self.subTest(bad_path=bad_path):
                payload = {
                    "records": [{"id": _JOB_ID, "path": bad_path}],
                    "has_next_page": False,
                }
                mock_urlopen.return_value = _FakeResponse(json.dumps(payload).encode())
                jobs = buildkite_web.fetch_jobs(_BUILD)
                self.assertNotIn("web_url", jobs[0])

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_falls_back_without_bk(self, unused_which, mock_run, mock_urlopen):
        mock_urlopen.return_value = _FakeResponse(json.dumps(_PUBLIC_JOBS).encode())
        jobs = buildkite_web.fetch_jobs(_BUILD)
        self._assert_public_jobs(jobs, mock_urlopen)
        mock_run.assert_not_called()

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_public_error_bubbles_up(self, unused_which, mock_run, mock_urlopen):
        mock_urlopen.side_effect = urllib.error.HTTPError(
            _BUILD.web_url, 404, "Not Found", Message(), None
        )
        with self.assertRaises(urllib.error.HTTPError):
            buildkite_web.fetch_jobs(_BUILD)


@mock.patch.object(urllib.request, "urlopen", autospec=True)
@mock.patch.object(subprocess, "run", autospec=True)
class DownloadJobLogTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(tmp_dir.cleanup)
        self.log_path = Path(tmp_dir.name) / "job.log"

    @mock.patch.object(shutil, "which", autospec=True, return_value="/bin/bk")
    def test_uses_bk(self, unused_which, mock_run, mock_urlopen) -> None:
        mock_run.return_value = _completed(0, stdout=b"bk log\n", stderr=b"")
        buildkite_web.download_job_log(_BUILD, _JOB_ID, str(self.log_path))
        self.assertEqual(self.log_path.read_bytes(), b"bk log\n")
        mock_run.assert_called_once()
        (cmd,), kwargs = mock_run.call_args
        self.assertEqual(cmd, ["bk", "job", "log", "--no-timestamps", "--", _JOB_ID])
        self.assertEqual(kwargs["capture_output"], True)
        self.assertEqual(kwargs["timeout"], 30)
        self.assertEqual(kwargs["env"]["BUILDKITE_ORGANIZATION_SLUG"], "bazel-contrib")
        mock_urlopen.assert_not_called()

    @mock.patch.object(shutil, "which", autospec=True, return_value="/bin/bk")
    def test_rejects_invalid_job_id_before_running_bk(
        self, unused_which, mock_run, mock_urlopen
    ) -> None:
        with self.assertRaises(ValueError):
            buildkite_web.download_job_log(_BUILD, "--flag", str(self.log_path))
        mock_run.assert_not_called()
        mock_urlopen.assert_not_called()

    @mock.patch.object(shutil, "which", autospec=True, return_value="/bin/bk")
    def test_falls_back_when_bk_fails(self, unused_which, mock_run, mock_urlopen):
        mock_run.return_value = _completed(1, stdout=b"", stderr=b"404 No job found")
        mock_urlopen.return_value = _FakeResponse(b"public log\n", "text/plain")
        with mock.patch("sys.stderr", new_callable=io.StringIO):
            buildkite_web.download_job_log(_BUILD, _JOB_ID, str(self.log_path))
        self.assertEqual(self.log_path.read_bytes(), b"public log\n")
        (req,), kwargs = mock_urlopen.call_args
        self.assertEqual(req.full_url, _LOG_URL)
        self.assertEqual(kwargs.get("timeout"), 30)

    @mock.patch.object(shutil, "which", autospec=True, return_value="/bin/bk")
    def test_falls_back_when_bk_times_out(self, unused_which, mock_run, mock_urlopen):
        mock_run.side_effect = subprocess.TimeoutExpired(["bk"], 30)
        mock_urlopen.return_value = _FakeResponse(b"public log\n", "text/plain")
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            buildkite_web.download_job_log(_BUILD, _JOB_ID, str(self.log_path))
        self.assertEqual(self.log_path.read_bytes(), b"public log\n")
        self.assertIn("timed out after 30s", stderr.getvalue())

    @mock.patch.object(shutil, "which", autospec=True, return_value="/bin/bk")
    def test_falls_back_when_bk_log_is_empty(
        self, unused_which, mock_run, mock_urlopen
    ) -> None:
        mock_run.return_value = _completed(0, stdout=b"\n", stderr=b"")
        mock_urlopen.return_value = _FakeResponse(b"public log\n", "text/plain")
        with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
            buildkite_web.download_job_log(_BUILD, _JOB_ID, str(self.log_path))
        self.assertEqual(self.log_path.read_bytes(), b"public log\n")
        self.assertIn("empty log", stderr.getvalue())

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_rejects_html_page(self, unused_which, mock_run, mock_urlopen) -> None:
        for content_type in ("text/html", "TEXT/HTML; charset=utf-8"):
            with self.subTest(content_type=content_type):
                mock_urlopen.return_value = _FakeResponse(
                    b"<!DOCTYPE html>", content_type
                )
                with self.assertRaises(ValueError):
                    buildkite_web.download_job_log(_BUILD, _JOB_ID, str(self.log_path))
                self.assertFalse(self.log_path.exists())


if __name__ == "__main__":
    unittest.main()
