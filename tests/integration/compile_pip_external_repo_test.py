"""Check that a `compile_pip_requirements` test passes from another repo.

The workspace depends on `tests/integration/compile_pip_requirements` as the
`@compile_pip_requirements` repo. Its `requirements.test` target must not
consider the lock file out of date when it runs from there.
"""

import unittest

from tests.integration import runner


class CompilePipExternalRepoTest(runner.TestCase):
    def test_external_requirements_test(self):
        self.run_bazel("test", "@compile_pip_requirements//...")


if __name__ == "__main__":
    unittest.main()
