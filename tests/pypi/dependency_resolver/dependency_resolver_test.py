import unittest

from python.private.pypi.dependency_resolver import dependency_resolver


class AbsolutePathPrefixTest(unittest.TestCase):
    def test_posix_runfiles_dir(self):
        self.assertEqual(
            "/out/req.test.runfiles/repo+/",
            dependency_resolver._absolute_path_prefix(
                "repo+/requirements_lock.txt",
                "/out/req.test.runfiles/repo+/requirements_lock.txt",
            ),
        )

    def test_windows_runfiles_dir_with_backslashes(self):
        # The Windows launcher sets RUNFILES_DIR with backslashes and the
        # runfiles library appends the runfiles path with forward slashes.
        self.assertEqual(
            "c:/out/req.test.exe.runfiles/repo+/",
            dependency_resolver._absolute_path_prefix(
                "repo+/requirements_lock.txt",
                "c:\\out\\req.test.exe.runfiles/repo+/requirements_lock.txt",
            ),
        )

    def test_nested_requirements_path(self):
        self.assertEqual(
            "c:/out/req.test.exe.runfiles/repo+/",
            dependency_resolver._absolute_path_prefix(
                "repo+/sub/dir/requirements_lock.txt",
                "c:\\out\\req.test.exe.runfiles/repo+/sub/dir/requirements_lock.txt",
            ),
        )


if __name__ == "__main__":
    unittest.main()
