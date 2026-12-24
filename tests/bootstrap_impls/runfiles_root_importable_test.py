import importlib
import os
import sys
import unittest


class RunfilesRootImportableTest(unittest.TestCase):
    def test_importable_via_workspace_prefix(self):
        workspace = os.environ["TEST_WORKSPACE"]
        module_name = f"{workspace}.tests.bootstrap_impls.runfiles_root_importable_lib"
        try:
            module = importlib.import_module(module_name)
        except ImportError as exc:
            raise AssertionError(
                f"Failed to import {module_name}\n"
                + "sys.path:\n"
                + "\n".join(f"{i}: {v}" for i, v in enumerate(sys.path))
            ) from exc
        self.assertEqual(module.SENTINEL, "runfiles_root_importable")


if __name__ == "__main__":
    unittest.main()
