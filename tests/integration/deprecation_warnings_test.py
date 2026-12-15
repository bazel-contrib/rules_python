import unittest

from tests.integration import runner

_WARNING = r"Target {} is using implicit __init__\.py creation"


class DeprecationWarningsTest(runner.TestCase):
    def test_fails_for_the_root_module(self):
        result = self.run_bazel("build", "//:bin", check=False)
        self.assertNotEqual(result.exit_code, 0, "Expected build to fail")
        self.assert_result_matches(result, _WARNING.format("@@?//:bin"))

    def test_warns_for_dependencies(self):
        result = self.run_bazel("build", "@dep//:bin")
        self.assert_result_matches(result, _WARNING.format("@@dep[+~]//:bin"))


if __name__ == "__main__":
    unittest.main()
