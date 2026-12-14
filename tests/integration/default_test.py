"""Runs `bazel info` and `bazel test //...` in the test workspace.

This is the runner of `rules_python_integration_test()` targets without a
`py_main`.
"""

import unittest

from tests.integration import runner


class DefaultTest(runner.TestCase):
    def test_all(self):
        self.run_bazel("info")
        self.run_bazel("test", "//...")


if __name__ == "__main__":
    unittest.main()
