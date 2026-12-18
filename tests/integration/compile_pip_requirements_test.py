"""Check that `compile_pip_requirements` tests and updates lock files."""

import os
import subprocess
import sys
import unittest

from tests.integration import runner

# The lock file that `//:os_specific_requirements` uses on the host.
_HOST_LOCK_FILE = {
    # keep-sorted start
    "darwin": "requirements_lock_darwin.txt",
    "linux": "requirements_lock_linux.txt",
    "win32": "requirements_lock_windows.txt",
    # keep-sorted end
}[sys.platform]

# Windows programs need these, e.g. Python's ssl module needs `SYSTEMROOT`.
# `bazel run` passes them on, but `runner.TestCase.bazel_env` doesn't have
# them.
_WINDOWS_SYSTEM_ENV = (
    # keep-sorted start
    "APPDATA",
    "COMSPEC",
    "LOCALAPPDATA",
    "PATHEXT",
    "PROGRAMDATA",
    "SYSTEMDRIVE",
    "SYSTEMROOT",
    "USERPROFILE",
    "WINDIR",
    # keep-sorted end
)


class CompilePipRequirementsTest(runner.TestCase):
    def _run_update(self, target: str) -> None:
        """Runs an `.update` target the way a user's `bazel run` does.

        The inner Bazel needs `TEST_TMPDIR`, but the update tool only checks
        the lock file when it sees `TEST_TMPDIR`. Before Bazel 9.0.0, `bazel
        run` cannot unset inherited environment variables (Bazel 7 lacks
        `--run_env`, and Bazel 8's `--run_env` cannot unset variables), so
        write the run script and run it without `TEST_TMPDIR`.
        """
        suffix = ".bat" if os.name == "nt" else ".sh"
        script = self.test_tmp_dir / ("update" + suffix)
        cache_dir = self.test_tmp_dir / "pip_cache"
        self.run_bazel(
            "run",
            f"--script_path={script}",
            target,
            "--",
            f"--cache-dir={cache_dir}",
        )

        env = dict(self.bazel_env)
        del env["TEST_TMPDIR"]
        if os.name == "nt":
            for name in _WINDOWS_SYSTEM_ENV:
                if name in os.environ:
                    env[name] = os.environ[name]
        args = [str(script)]
        result = runner.ExecuteResult(
            args,
            env,
            self.repo_root,
            subprocess.run(
                args,
                text=True,
                encoding="utf-8",
                errors="replace",
                capture_output=True,
                cwd=self.repo_root,
                env=env,
                check=False,
            ),
        )
        if result.exit_code:
            raise runner.ExecuteError(result)

    def test_lock_files_are_up_to_date(self):
        self.run_bazel("test", "//...")

    def test_update_regenerates_lock_file(self):
        for target, lock_file in (
            ("//:requirements.update", "requirements_lock.txt"),
            ("//:os_specific_requirements.update", _HOST_LOCK_FILE),
        ):
            with self.subTest(target=target):
                self.make_workspace_files_writable(lock_file)
                path = self.repo_root / lock_file
                expected = path.read_text(encoding="utf-8")
                self.assertNotEqual(expected, "\n")

                path.write_text("\n", encoding="utf-8")
                self._run_update(target)

                # `read_text` normalizes `\r\n` to `\n` with default
                # `newline=None`, tolerating Windows CRLF checkouts while still
                # checking trailing newlines.
                self.assertEqual(expected, path.read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
