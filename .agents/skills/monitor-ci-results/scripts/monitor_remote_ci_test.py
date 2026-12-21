#!/usr/bin/env python3
"""Unit tests for monitor_remote_ci.py."""

import fcntl
import http.client
import io
import pathlib
import tempfile
import unittest
from unittest import mock

import buildkite_web
import monitor_remote_ci

_BUILD_URL = "https://buildkite.com/bazel-contrib/rules-python/builds/23"


@mock.patch.object(buildkite_web, "fetch_jobs", autospec=True)
class GetBuildkiteJobsTest(unittest.TestCase):
    def test_returns_jobs(self, mock_fetch) -> None:
        mock_fetch.return_value = [{"id": "x"}]
        self.assertEqual(
            monitor_remote_ci.get_buildkite_jobs(_BUILD_URL), [{"id": "x"}]
        )
        mock_fetch.assert_called_once_with(
            buildkite_web.Build("bazel-contrib", "rules-python", "23")
        )

    def test_fetch_errors_return_no_jobs(self, mock_fetch) -> None:
        for error in (
            http.client.IncompleteRead(b"partial"),
            http.client.RemoteDisconnected("closed"),
            OSError("network down"),
            ValueError("returned no list of job records"),
        ):
            with self.subTest(error=error):
                mock_fetch.side_effect = error
                with mock.patch("sys.stderr", new_callable=io.StringIO) as stderr:
                    jobs = monitor_remote_ci.get_buildkite_jobs(_BUILD_URL)
                self.assertEqual(jobs, [])
                self.assertIn("Could not fetch Buildkite jobs", stderr.getvalue())

    def test_other_urls_return_no_jobs(self, mock_fetch) -> None:
        with mock.patch("sys.stderr", new_callable=io.StringIO):
            jobs = monitor_remote_ci.get_buildkite_jobs("https://example.com/builds/1")
        self.assertEqual(jobs, [])
        mock_fetch.assert_not_called()


@mock.patch.object(monitor_remote_ci, "get_pr_checks", autospec=True)
class MainTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(tmp_dir.cleanup)
        self.scratch_dir = pathlib.Path(tmp_dir.name)
        patcher = mock.patch.object(monitor_remote_ci, "_SCRATCH_DIR", self.scratch_dir)
        patcher.start()
        self.addCleanup(patcher.stop)
        # Keep the tests independent of an `agentapi` on the host.
        patcher = mock.patch("shutil.which", autospec=True, return_value=None)
        patcher.start()
        self.addCleanup(patcher.stop)

    def _main(self, *argv: str) -> str:
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            monitor_remote_ci.main(["4242", "--interval=0", *argv])
        return stdout.getvalue()

    def _assert_notified(self, stdout: str, message: str) -> None:
        lines = []
        for line in stdout.splitlines():
            if line.startswith("=== CI Monitor === "):
                lines.append(line)
        self.assertEqual(len(lines), 1, stdout)
        self.assertIn(message, lines[0])

    def test_notifies_completion(self, mock_checks) -> None:
        mock_checks.return_value = []
        stdout = self._main("--max-iterations=1")
        self._assert_notified(stdout, "CI monitoring for PR #4242 completed")

    def test_notifies_running_monitor(self, mock_checks) -> None:
        stdout = io.StringIO()
        with open(self.scratch_dir / ".monitored_pr_4242.lock", "a+") as lock:
            fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            with mock.patch("sys.stdout", stdout):
                with self.assertRaises(SystemExit) as ctx:
                    monitor_remote_ci.main(["4242"])
        self.assertEqual(ctx.exception.code, 0)
        mock_checks.assert_not_called()
        self._assert_notified(stdout.getvalue(), "already running in another process")

    def test_notifies_fatal_error(self, mock_checks) -> None:
        mock_checks.side_effect = KeyError("boom")
        stdout = io.StringIO()
        with mock.patch("sys.stdout", stdout), self.assertRaises(KeyError):
            monitor_remote_ci.main(["4242", "--interval=0"])
        self._assert_notified(stdout.getvalue(), "KeyError: 'boom'")


if __name__ == "__main__":
    unittest.main()
