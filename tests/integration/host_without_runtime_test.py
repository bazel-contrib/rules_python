"""Integration test for a `_host` repo without a runtime for the host.

The `python_3_12_99_host` repo only has a riscv64 runtime. Fetching and
vendoring it must work on any host, and so must building with the default
version; only building its interpreter fails.
"""

import unittest

from tests.integration import runner


class HostWithoutRuntimeTest(runner.TestCase):
    def test_fetch_and_vendor_work_but_build_fails(self):
        self.run_bazel("fetch", "--repo=@python_3_12_99_host")
        self.run_bazel(
            "vendor",
            f"--vendor_dir={self.test_tmp_dir / 'vendor'}",
            "--repo=@python_3_12_99_host",
        )

        # The default version has a runtime for the host, so it still builds.
        self.run_bazel("build", "//:main")

        result = self.run_bazel("build", "@python_3_12_99_host//:python", check=False)
        self.assertNotEqual(result.exit_code, 0, "Expected build to fail")
        self.assert_result_matches(result, r"There is no Python 3\.12\.99 runtime")


if __name__ == "__main__":
    unittest.main()
