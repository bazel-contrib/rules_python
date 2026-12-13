import re
import unittest

from tests.integration import runner

_STRICT = "--repo_env=RULES_PYTHON_FAIL_ON_DEPRECATION=1"
_ISSUE = re.escape("https://github.com/bazel-contrib/rules_python/issues/2945")


def _implicit_init_warning(target: str) -> str:
    return rf"Target {target} is using implicit __init__\.py creation"


class DeprecationWarningsTest(runner.TestCase):
    def test_warns_about_implicit_init(self):
        """The warning is printed, but the build passes by default."""
        result = self.run_bazel("build", "//:bin")
        self.assert_result_matches(result, _implicit_init_warning("@@?//:bin"))
        self.assert_result_matches(result, _ISSUE)

    def test_strict_mode_fails_for_the_root_module(self):
        """The warning fails the build in strict mode."""
        result = self.run_bazel("build", _STRICT, "//:bin", check=False)
        self.assertNotEqual(result.exit_code, 0, "Expected build to fail")
        self.assert_result_matches(result, _implicit_init_warning("@@?//:bin"))
        self.assert_result_matches(
            result, r"This is an error because RULES_PYTHON_FAIL_ON_DEPRECATION=1"
        )

    def test_strict_mode_only_warns_for_dependencies(self):
        """A dependency can't be changed by the user, so it only warns."""
        if not self.bzlmod:
            self.skipTest("the dependency module needs bzlmod")
        result = self.run_bazel("build", _STRICT, "@dep//:bin")
        self.assert_result_matches(result, _implicit_init_warning("@@dep[+~]//:bin"))

    def test_rules_python_targets_do_not_warn(self):
        """The rules_python targets don't use implicit __init__.py files."""
        result = self.run_bazel(
            "build", "@rules_python//python/private:py_console_script_gen_py"
        )
        output = result.stdout + result.stderr
        self.assertNotIn("is using implicit __init__.py creation", output)


if __name__ == "__main__":
    unittest.main()
