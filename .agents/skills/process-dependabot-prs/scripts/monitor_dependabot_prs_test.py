#!/usr/bin/env python3
"""Unit tests for monitor_dependabot_prs.py."""

import io
import pathlib
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

import monitor_dependabot_prs

_PR = {
    "number": 4301,
    "title": "build(deps): bump foo",
    "url": "https://github.com/bazel-contrib/rules_python/pull/4301",
    "headRefName": "dependabot/pip/foo",
    "headRefOid": "0123456789abcdef",
    "mergeable": "MERGEABLE",
    "mergeStateStatus": "CLEAN",
}


@mock.patch.object(subprocess, "run", autospec=True)
@mock.patch.object(
    monitor_dependabot_prs,
    "fetch_open_dependabot_prs",
    autospec=True,
    return_value=[_PR],
)
class MonitorTest(unittest.TestCase):
    def setUp(self) -> None:
        tmp_dir = tempfile.TemporaryDirectory()
        self.addCleanup(tmp_dir.cleanup)
        scratch_dir = pathlib.Path(tmp_dir.name)
        self.state_file = scratch_dir / "state.json"
        for name, value in (
            ("_SCRATCH_DIR", scratch_dir),
            ("_STATE_FILE", self.state_file),
            ("_LOCK_FILE", scratch_dir / ".lock"),
        ):
            patcher = mock.patch.object(monitor_dependabot_prs, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def _assert_notified_stdout(self, stdout: str) -> None:
        self.assertIn("=== Dependabot PRs Ready === 🔔 Detected 1 new", stdout)
        self.assertIn("#4301: build(deps): bump foo", stdout)

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_prints_without_conv_id(self, unused_which, unused_fetch, mock_run):
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            self.assertEqual(monitor_dependabot_prs.poll_once(None), 1)
            self.assertEqual(monitor_dependabot_prs.poll_once(None), 0)
        self._assert_notified_stdout(stdout.getvalue())
        self.assertIn("Notified stdout about 1 Dependabot PR(s).", stdout.getvalue())
        self.assertNotIn("None", stdout.getvalue())
        mock_run.assert_not_called()

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_keeps_prs_unseen_without_agentapi(
        self, unused_which, unused_fetch, mock_run
    ) -> None:
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            with self.assertRaises(FileNotFoundError):
                monitor_dependabot_prs.poll_once("conv")
        self.assertEqual(stdout.getvalue(), "")
        self.assertFalse(self.state_file.exists())
        mock_run.assert_not_called()

    @mock.patch.object(shutil, "which", autospec=True, return_value="/bin/agentapi")
    def test_keeps_prs_unseen_when_agentapi_fails(
        self, unused_which, unused_fetch, mock_run
    ) -> None:
        mock_run.side_effect = subprocess.CalledProcessError(1, ["agentapi"])
        with self.assertRaises(subprocess.CalledProcessError):
            monitor_dependabot_prs.poll_once("conv")
        self.assertFalse(self.state_file.exists())

    @mock.patch.object(shutil, "which", autospec=True, return_value="/bin/agentapi")
    def test_notifies_conversation(self, unused_which, unused_fetch, mock_run):
        mock_run.return_value = subprocess.CompletedProcess(args=[], returncode=0)
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            self.assertEqual(monitor_dependabot_prs.poll_once("conv"), 1)
        self.assertIn("Notified conversation conv about 1", stdout.getvalue())
        self.assertTrue(self.state_file.exists())
        (cmd,), _ = mock_run.call_args
        self.assertEqual(
            cmd[:5],
            ["agentapi", "send-message", "--title=Dependabot PRs Ready", "--", "conv"],
        )

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_exit_on_notify(self, unused_which, mock_fetch, mock_run) -> None:
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            monitor_dependabot_prs.main(["--exit-on-notify", "--interval=0"])
        self._assert_notified_stdout(stdout.getvalue())
        mock_fetch.assert_called_once_with()
        self.assertTrue(self.state_file.exists())

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_exit_on_notify_after_error(
        self, unused_which, mock_fetch, mock_run
    ) -> None:
        mock_fetch.side_effect = OSError("gh not found")
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            with mock.patch("sys.stderr", new_callable=io.StringIO):
                with self.assertRaises(SystemExit) as ctx:
                    monitor_dependabot_prs.main(["--exit-on-notify"])
        self.assertEqual(ctx.exception.code, 1)
        self.assertIn("=== Dependabot Monitor Error ===", stdout.getvalue())
        self.assertIn("gh not found", stdout.getvalue())

    def test_conv_id_is_optional(self, unused_fetch, unused_run) -> None:
        self.assertIsNone(monitor_dependabot_prs.parse_args([]).conv_id)
        args = monitor_dependabot_prs.parse_args(["conv", "--exit-on-notify"])
        self.assertEqual(args.conv_id, "conv")
        self.assertTrue(args.exit_on_notify)


if __name__ == "__main__":
    unittest.main()
