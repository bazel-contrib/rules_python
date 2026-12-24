#!/usr/bin/env python3
"""Unit tests for agent_notify.py."""

import io
import shutil
import subprocess
import unittest
from unittest import mock

import agent_notify

_AGENTAPI = "/usr/bin/agentapi"


class FormatLineTest(unittest.TestCase):
    def test_joins_non_blank_lines(self) -> None:
        self.assertEqual(
            agent_notify.format_line("CI Job Failed", "First\n\n  Second  \nThird\n"),
            "=== CI Job Failed === First | Second | Third",
        )

    def test_single_line_message(self) -> None:
        self.assertEqual(
            agent_notify.format_line("Title", "Body"), "=== Title === Body"
        )

    def test_strips_title_newlines_and_control_chars(self) -> None:
        self.assertEqual(
            agent_notify.format_line(
                "Bad\nTitle\x1b[31m\x00",
                "\x1b[1mAlert\x1b[0m\x07\nSecond\x9bline",
            ),
            "=== Bad Title === Alert | Secondline",
        )


@mock.patch.object(subprocess, "run", autospec=True)
class SendMessageTest(unittest.TestCase):
    def _assert_printed(self, mock_run: mock.MagicMock, stdout: io.StringIO) -> None:
        mock_run.assert_not_called()
        self.assertEqual(stdout.getvalue(), "=== Title === Body | More\n")

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_prints_one_line_without_agentapi(
        self, unused_which: mock.MagicMock, mock_run: mock.MagicMock
    ) -> None:
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            sent = agent_notify.send_message("Title", "Body\nMore", "conv")
        self.assertFalse(sent)
        self._assert_printed(mock_run, stdout)

    @mock.patch.object(shutil, "which", autospec=True, return_value=None)
    def test_check_raises_without_printing_when_agentapi_missing(
        self, unused_which: mock.MagicMock, mock_run: mock.MagicMock
    ) -> None:
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            with self.assertRaises(FileNotFoundError):
                agent_notify.send_message("Title", "Body", "conv", check=True)
        self.assertEqual(stdout.getvalue(), "")
        mock_run.assert_not_called()

    @mock.patch.object(shutil, "which", autospec=True, return_value=_AGENTAPI)
    def test_prints_one_line_without_conv_id(
        self, unused_which: mock.MagicMock, mock_run: mock.MagicMock
    ) -> None:
        for conv_id in (None, ""):
            with self.subTest(conv_id=conv_id):
                with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
                    sent = agent_notify.send_message("Title", "Body\nMore", conv_id)
                self.assertFalse(sent)
                self._assert_printed(mock_run, stdout)

    @mock.patch.object(shutil, "which", autospec=True, return_value=_AGENTAPI)
    def test_uses_agentapi(
        self, unused_which: mock.MagicMock, mock_run: mock.MagicMock
    ) -> None:
        mock_run.return_value = subprocess.CompletedProcess(args=[], returncode=0)
        sent = agent_notify.send_message("Title", "Body\nMore", "conv")
        self.assertTrue(sent)
        mock_run.assert_called_once_with(
            ["agentapi", "send-message", "--title=Title", "--", "conv", "Body\nMore"],
            timeout=15,
        )

    @mock.patch.object(shutil, "which", autospec=True, return_value=_AGENTAPI)
    def test_agentapi_failure_returns_false(
        self, unused_which: mock.MagicMock, mock_run: mock.MagicMock
    ) -> None:
        mock_run.return_value = subprocess.CompletedProcess(args=[], returncode=1)
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            sent = agent_notify.send_message("Title", "Body\nMore", "conv")
        self.assertFalse(sent)
        self.assertEqual(stdout.getvalue(), "=== Title === Body | More\n")

    @mock.patch.object(shutil, "which", autospec=True, return_value=_AGENTAPI)
    def test_agentapi_timeout_falls_back_to_stdout(
        self, unused_which: mock.MagicMock, mock_run: mock.MagicMock
    ) -> None:
        mock_run.side_effect = subprocess.TimeoutExpired(["agentapi"], 15)
        with mock.patch("sys.stdout", new_callable=io.StringIO) as stdout:
            sent = agent_notify.send_message("Title", "Body\nMore", "conv")
        self.assertFalse(sent)
        self.assertEqual(stdout.getvalue(), "=== Title === Body | More\n")

    @mock.patch.object(shutil, "which", autospec=True, return_value=_AGENTAPI)
    def test_check_raises_with_output_note(
        self, unused_which: mock.MagicMock, mock_run: mock.MagicMock
    ) -> None:
        mock_run.side_effect = subprocess.CalledProcessError(
            1, ["agentapi"], output="out", stderr="err"
        )
        with self.assertRaises(subprocess.CalledProcessError) as ctx:
            agent_notify.send_message("Title", "Body", "conv", check=True)
        self.assertIn("err", "\n".join(ctx.exception.__notes__))
        mock_run.assert_called_once_with(
            ["agentapi", "send-message", "--title=Title", "--", "conv", "Body"],
            capture_output=True,
            text=True,
            check=True,
            timeout=15,
        )


if __name__ == "__main__":
    unittest.main()
