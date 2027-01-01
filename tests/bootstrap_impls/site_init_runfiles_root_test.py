"""Tests for the runfiles-root fallback in the site-init template."""

from __future__ import annotations

import os
import unittest
from unittest import mock

from tests.bootstrap_impls.bootstrap_template_loader import load_functions

_SITE_INIT_TEMPLATE = "python/private/site_init_template.py"
_SITE_INIT_RELATIVE_PATH = (
    "_main/app_test.venv/lib/python3.14/site-packages/_bazel_site_init.py"
)


class FindRunfilesRootTest(unittest.TestCase):
    def setUp(self) -> None:
        self.module = load_functions(
            _SITE_INIT_TEMPLATE,
            [
                "_is_windows",
                "_get_windows_path_with_unc_prefix",
                "_find_runfiles_root",
            ],
        )
        self.module["_SELF_RUNFILES_RELATIVE_PATH"] = _SITE_INIT_RELATIVE_PATH

    def test_fallback_starts_at_the_file(self) -> None:
        # <runfiles root>/<runfiles-relative path>.  Walk up exactly to the
        # runfiles root; one extra dirname lands in the directory above it.
        runfiles_root = os.path.join(
            "execroot", "_main", "bazel-out", "bin", "app_test.runfiles"
        )
        self.module["__file__"] = os.path.join(
            runfiles_root, *_SITE_INIT_RELATIVE_PATH.split("/")
        )
        with mock.patch.dict(os.environ, {}, clear=True):
            self.assertEqual(self.module["_find_runfiles_root"](), runfiles_root)


if __name__ == "__main__":
    unittest.main()
