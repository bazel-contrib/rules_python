import os
import unittest
from unittest import mock

from python.private.pypi.whl_installer import wheel_installer


class PipEnvironmentTest(unittest.TestCase):
    @mock.patch.dict(os.environ, {"PIP_REQUIRE_VIRTUALENV": "true", "FOO": "bar"})
    def test_drops_require_virtualenv_from_host(self) -> None:
        env = wheel_installer._pip_environment({})

        self.assertNotIn("PIP_REQUIRE_VIRTUALENV", env)
        self.assertEqual(env["FOO"], "bar")

    @mock.patch.dict(os.environ, {"PIP_REQUIRE_VIRTUALENV": "true"})
    def test_keeps_require_virtualenv_set_by_user(self) -> None:
        env = wheel_installer._pip_environment({"PIP_REQUIRE_VIRTUALENV": "true"})

        self.assertEqual(env["PIP_REQUIRE_VIRTUALENV"], "true")

    @mock.patch.dict(os.environ, {"PIP_REQUIRE_VIRTUALENV": "true"})
    def test_does_not_change_os_environ(self) -> None:
        wheel_installer._pip_environment({"BAR": "baz"})

        self.assertEqual(os.environ["PIP_REQUIRE_VIRTUALENV"], "true")
        self.assertNotIn("BAR", os.environ)


if __name__ == "__main__":
    unittest.main()
