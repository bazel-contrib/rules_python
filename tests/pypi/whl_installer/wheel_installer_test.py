import json
import os
import pathlib
import sys
import tempfile
import unittest
from unittest import mock

from python.private.pypi.whl_installer import wheel_installer


class PipEnvironmentTest(unittest.TestCase):
    @mock.patch.dict(
        os.environ,
        {"PIP_REQUIRE_VIRTUALENV": "true", "PIP_REQUIRE_VENV": "true", "FOO": "bar"},
    )
    def test_turns_off_require_virtualenv_from_host(self) -> None:
        env = wheel_installer._pip_environment({})

        self.assertEqual(env["PIP_REQUIRE_VIRTUALENV"], "false")
        self.assertNotIn("PIP_REQUIRE_VENV", env)
        self.assertEqual(env["FOO"], "bar")

    @mock.patch.dict(os.environ, clear=True)
    def test_turns_off_require_virtualenv_when_unset(self) -> None:
        # Not leaving it unset overrides pip configuration files.
        env = wheel_installer._pip_environment({})

        self.assertEqual(env, {"PIP_REQUIRE_VIRTUALENV": "false"})

    @mock.patch.dict(os.environ, {"PIP_REQUIRE_VIRTUALENV": "false"})
    def test_keeps_require_virtualenv_set_by_user(self) -> None:
        env = wheel_installer._pip_environment({"PIP_REQUIRE_VIRTUALENV": "true"})

        self.assertEqual(env["PIP_REQUIRE_VIRTUALENV"], "true")

    @mock.patch.dict(os.environ, {"PIP_REQUIRE_VIRTUALENV": "true"})
    def test_does_not_change_os_environ(self) -> None:
        wheel_installer._pip_environment({"BAR": "baz"})

        self.assertEqual(os.environ["PIP_REQUIRE_VIRTUALENV"], "true")
        self.assertNotIn("BAR", os.environ)


class MainTest(unittest.TestCase):
    def setUp(self) -> None:
        tmpdir = tempfile.TemporaryDirectory()
        self.addCleanup(tmpdir.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(tmpdir.name)

    @mock.patch.dict(os.environ, {"PIP_REQUIRE_VIRTUALENV": "true"})
    def test_pip_runs_without_require_virtualenv_from_host(self) -> None:
        argv = [
            "wheel_installer",
            "--requirement=foo==1.0",
            "--environment",
            json.dumps({"arg": {"BAR": "baz"}}),
        ]
        # Stands in for the wheel that pip would have written.
        pathlib.Path("foo-1.0-py3-none-any.whl").touch()

        with mock.patch.object(sys, "argv", argv), mock.patch.object(
            wheel_installer.subprocess, "run"
        ) as run:
            wheel_installer.main()

        run.assert_called_once()
        env = run.call_args.kwargs["env"]
        self.assertEqual(env["PIP_REQUIRE_VIRTUALENV"], "false")
        self.assertEqual(env["BAR"], "baz")


if __name__ == "__main__":
    unittest.main()
