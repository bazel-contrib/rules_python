# Copyright 2024 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

import hashlib
import json
import logging
import os
import os.path
import pathlib
import re
import shlex
import subprocess
import sys
import unittest
from collections.abc import Callable, Mapping

_logger = logging.getLogger(__name__)

# Set to "0" (e.g. via the `env` of `rules_python_integration_test()`) to keep
# the inner Bazel caches private to the test, e.g. to test a cold fetch.
_SHARED_CACHE_ENV = "RULES_PYTHON_INTEGRATION_TEST_SHARED_CACHE"

# The inner Bazel version, e.g. "8.9.0" or "self"; set by
# `rules_python_integration_test()`.
_BAZEL_VERSION_ENV = "RULES_PYTHON_INTEGRATION_TEST_BAZEL_VERSION"

# The directory under the outer Bazel's output user root that holds the
# shared caches. It is short to keep the Windows paths short.
_SHARED_CACHE_DIR = "rpi_cache"

# The inner Bazel servers are short-lived, so start the repo contents cache
# garbage collection soon after they go idle, and drop entries the tests
# haven't used for a week.
_REPO_CONTENTS_CACHE_GC_IDLE_DELAY = "1m"
_REPO_CONTENTS_CACHE_GC_MAX_AGE = "7d"


def _windows_short_base_dir(outer_test_tmpdir: pathlib.Path) -> pathlib.Path | None:
    """Returns a short base directory under the outer `output_base` on Windows.

    On Windows, `TEST_TMPDIR` is nested deep inside the outer Bazel `execroot`
    (e.g. `C:\\b\\<base>\\execroot\\_main\\_tmp\\<32-char-hash>`). If the inner
    Bazel places its `output_user_root` inside `TEST_TMPDIR`, the inner
    `execroot` prefix exceeds 110 characters and Rust tool builds (such as
    `@rules_rust//util/process_wrapper` and `cargo_toml_variable_extractor`)
    exceed the 260-character Windows `MAX_PATH` limit in `link.exe` (`LNK1181`).
    """
    for parent in outer_test_tmpdir.parents:
        if parent.name == "execroot":
            digest = hashlib.sha256(str(outer_test_tmpdir).encode()).hexdigest()[:8]
            return parent.parent / digest
    return None


def _uses_private_cache(bazel_version: str) -> bool:
    """Returns whether `bazel_version` should keep per-test private caches.

    Bazel 8.3.0 introduced `--repo_contents_cache`, and Bazel 9.0.1
    (bazelbuild/bazel#28582, backported to 8.8.0 in bazelbuild/bazel#30034)
    replants symlinks before caching so the contents cache can be shared across
    output bases (#4495, #4605). Integration tests pin Bazel 8+ to 8.9.0+ and
    9.3.3+ (see `MODULE.bazel`) and `.bazelversion` (`self`) to 9.1.1+, so all
    Bazel 8+ test versions share both caches. Bazel 7 and unrecognized versions
    keep per-test caches.

    Args:
        bazel_version: Bazel version string such as `"8.9.0"`, `"10.0.0rc4"`,
            or `"self"`.

    Returns:
        True if `bazel_version` should keep private per-test caches, False if
        both `--repository_cache` and `--repo_contents_cache` should be shared.
    """
    if bazel_version == "self":
        return False
    match = re.match(r"(\d+)\.", bazel_version)
    if not match:
        return True
    return int(match.group(1)) < 8


def shared_cache_root(
    outer_test_tmpdir: pathlib.PurePath, environ: Mapping[str, str]
) -> pathlib.PurePath | None:
    """Returns the directory for the caches shared by all inner Bazels.

    The outer `TEST_TMPDIR` is under the outer Bazel's `execroot`, e.g.
    `<output_user_root>/<hash>/execroot/_main/_tmp/<hash>`, so the caches go
    in the outer output user root, e.g. `~/.cache/bazel/_bazel_<user>` or
    `C:\\b`. It is the same for all tests of a CI job, is often kept by the CI
    agent and is short on Windows. If `TEST_TMPDIR` isn't under an `execroot`,
    e.g. with `--test_tmpdir`, the caches go under the home directory instead.

    Args:
        outer_test_tmpdir: The `TEST_TMPDIR` of the outer Bazel.
        environ: The environment of the test.

    Returns:
        The cache directory, or None if neither is available.
    """
    for parent in outer_test_tmpdir.parents:
        if parent.name == "execroot":
            return parent.parent.parent / _SHARED_CACHE_DIR
    home = environ.get("HOME", "")
    # Bazel's `tools/test/test-setup.sh` sets `HOME="$TEST_TMPDIR"` when `HOME`
    # is unset in the client environment (standard on Windows), so ignore it
    # here and fall back to `USERPROFILE` instead.
    if home and type(outer_test_tmpdir)(home) == outer_test_tmpdir:
        home = ""
    if not home:
        home = environ.get("USERPROFILE", "")
    if not home:
        return None
    return type(outer_test_tmpdir)(home) / ".cache" / "rules_python_integration"


def _rc_value(path: pathlib.PurePath) -> str:
    """Quotes a path for a bazelrc file.

    Bazel's rc file parser treats a backslash as an escape character and
    splits words on whitespace, so use forward slashes, which Bazel also
    accepts on Windows, and quote the value.

    Args:
        path: Directory path to format as a bazelrc flag value.

    Returns:
        The quoted POSIX-style path safe for a bazelrc flag value.
    """
    value = path.as_posix().replace("\\", "\\\\").replace('"', '\\"')
    return f'"{value}"'


def shared_cache_bazelrc(
    environ: Mapping[str, str], test_tmp_dir: pathlib.Path
) -> pathlib.Path | None:
    """Writes a bazelrc that shares the inner Bazel repository caches.

    The inner Bazel keeps its `output_user_root`, and with it the default
    repository cache, under the test's `TEST_TMPDIR`, so every test downloads
    and fetches all external repositories again. Pointing all Bazel 8+ tests at
    one repository cache and one repo contents cache lets them reuse downloads
    and fetched repositories; see `shared_cache_root()` for the location and
    `_uses_private_cache()` for the minimum Bazel version assumptions.
    Bazel 7 keeps its per-test caches. The workspace `.bazelrc` is still read.

    Args:
        environ: The environment of the test.
        test_tmp_dir: Directory to write the rc file to.

    Returns:
        The rc file to pass with `--bazelrc`, or None when there is no cache
        directory, for Bazel 7 or an unknown Bazel version, or when the test
        opts out with `RULES_PYTHON_INTEGRATION_TEST_SHARED_CACHE=0`.
    """
    if environ.get(_SHARED_CACHE_ENV) == "0":
        return None
    if _uses_private_cache(environ.get(_BAZEL_VERSION_ENV, "")):
        return None
    cache_root = shared_cache_root(
        pathlib.Path(environ.get("TEST_TMPDIR", "")), environ
    )
    if cache_root is None:
        return None
    lines = [
        f"common --repository_cache={_rc_value(cache_root / 'repos')}",
        f"common --repo_contents_cache={_rc_value(cache_root / 'contents')}",
        "common --repo_contents_cache_gc_idle_delay="
        + _REPO_CONTENTS_CACHE_GC_IDLE_DELAY,
        "common --repo_contents_cache_gc_max_age=" + _REPO_CONTENTS_CACHE_GC_MAX_AGE,
    ]
    bazelrc = test_tmp_dir / "shared_cache.bazelrc"
    bazelrc.write_text("".join(line + "\n" for line in lines))
    return bazelrc


def bazelisk_home(environ: Mapping[str, str], platform: str) -> str:
    """Returns the cache directory of Bazelisk, the same as outside the test.

    The `self` Bazel is the `bazel` on `PATH`, which can be Bazelisk. It
    needs a cache directory, but the inner Bazel doesn't get `HOME`, so
    that it doesn't read the user's `~/.bazelrc`. Pass the directory that
    Bazelisk would use outside the test (Go's `os.UserCacheDir()`) instead,
    which also reuses the Bazel versions it already downloaded.

    Args:
        environ: The environment of the test.
        platform: The `sys.platform` of the test.

    Returns:
        The directory, or an empty string if it is unknown.
    """
    explicit_home = environ.get("BAZELISK_HOME", "")
    if explicit_home:
        return explicit_home
    if platform == "win32":
        local_appdata = environ.get("LOCALAPPDATA", "")
        if not local_appdata:
            return ""
        return local_appdata + "\\bazelisk"
    home = environ.get("HOME", "")
    if platform == "darwin":
        if not home:
            return ""
        return home + "/Library/Caches/bazelisk"
    xdg_cache_home = environ.get("XDG_CACHE_HOME", "")
    if xdg_cache_home:
        return xdg_cache_home + "/bazelisk"
    if not home:
        return ""
    return home + "/.cache/bazelisk"


def make_writable(path: pathlib.Path) -> Callable[[], None]:
    """Makes a workspace file safe to change and returns how to undo it.

    The workspace files are runfiles symlinks into the source tree, so
    writing through them changes the sources. Bazel then doesn't upload the
    test result to the cache (`--guard_against_concurrent_changes`), and a
    local run leaves edits in the checkout. A symlink is replaced by a copy
    of its target; undoing restores the symlink. A regular file gets its
    content back, and a file that doesn't exist yet is removed.

    Args:
        path: The workspace file the test will write, replace, or remove.

    Returns:
        A function that undoes the test's changes to `path`.
    """
    if path.is_symlink():
        target = os.readlink(path)
        content = path.read_bytes()
        path.unlink()
        path.write_bytes(content)

        def restore_symlink() -> None:
            path.unlink(missing_ok=True)
            os.symlink(target, path)

        return restore_symlink
    if path.exists():
        content = path.read_bytes()

        def restore_content() -> None:
            path.write_bytes(content)

        return restore_content

    def remove() -> None:
        path.unlink(missing_ok=True)

    return remove


def skipped_targets(build_event_json_file: pathlib.Path) -> list[str]:
    """Returns the labels of the targets that Bazel skipped.

    Bazel skips incompatible targets that a wildcard pattern matches and
    reports each of them as an aborted `TargetComplete` build event with
    the `SKIPPED` reason. The summary text that lists them differs between
    Bazel versions, so read the build events instead.

    Args:
        build_event_json_file: The file written by Bazel's
            `--build_event_json_file`.

    Returns:
        The skipped target labels in the order of their events.
    """
    labels = []
    with build_event_json_file.open() as f:
        for line in f:
            event = json.loads(line)
            target = event["id"].get("targetCompleted")
            if target is None:
                continue
            if event.get("aborted", {}).get("reason") == "SKIPPED":
                labels.append(target["label"])
    return labels


class ExecuteError(Exception):
    def __init__(self, result):
        self.result = result

    def __str__(self):
        return self.result.describe()


class ExecuteResult:
    def __init__(
        self,
        args: list[str],
        env: dict[str, str],
        cwd: pathlib.Path,
        proc_result: subprocess.CompletedProcess,
    ):
        self.args = args
        self.env = env
        self.cwd = cwd
        self.exit_code = proc_result.returncode
        self.stdout = proc_result.stdout
        self.stderr = proc_result.stderr

    def describe(self) -> str:
        env_lines = [
            "  " + shlex.quote(f"{key}={value}")
            for key, value in sorted(self.env.items())
        ]
        env = " \\\n".join(env_lines)
        args = shlex.join(self.args)
        maybe_stdout_nl = "" if self.stdout.endswith("\n") else "\n"
        maybe_stderr_nl = "" if self.stderr.endswith("\n") else "\n"
        return f"""\
COMMAND:
cd {self.cwd} && \\
env \\
{env} \\
  {args}
RESULT: exit_code: {self.exit_code}
==================== STDOUT BEGIN ====================
{self.stdout}{maybe_stdout_nl}==================== STDOUT END ====================
==================== STDERR BEGIN ====================
{self.stderr}{maybe_stderr_nl}==================== STDERR END ====================
"""


class TestCase(unittest.TestCase):
    def setUp(self):
        super().setUp()
        self.repo_root = pathlib.Path(os.environ["BIT_WORKSPACE_DIR"])
        bazel = pathlib.Path(os.environ["BIT_BAZEL_BINARY"])
        # Windows doesn't interpret shebangs, so prepend any script interpreter.
        interpreter = []
        if os.name == "nt":
            with bazel.open("rb") as f:
                first_line = f.readline()
            if first_line.startswith(b"#!"):
                interpreter = first_line[2:].decode().split()
                if interpreter and interpreter[0].endswith("/env"):
                    interpreter = interpreter[1:]
        outer_test_tmpdir = pathlib.Path(os.environ["TEST_TMPDIR"])
        short_base = (
            _windows_short_base_dir(outer_test_tmpdir) if os.name == "nt" else None
        )
        if short_base is not None:
            self.test_tmp_dir = short_base / "t"
            self.tmp_dir = short_base / "g"
            startup_flags = (f"--output_base={short_base / 'b'}",)
        else:
            self.test_tmp_dir = outer_test_tmpdir / "bit_test_tmp"
            # Put the global tmp not under the test tmp to better match how a real
            # execution has entirely different directories for these.
            self.tmp_dir = outer_test_tmpdir / "bit_tmp"
            startup_flags = ()
        self.test_tmp_dir.mkdir(parents=True, exist_ok=True)
        self.tmp_dir.mkdir(parents=True, exist_ok=True)
        bazelrc = shared_cache_bazelrc(os.environ, self.test_tmp_dir)
        if bazelrc is not None:
            startup_flags = (*startup_flags, f"--bazelrc={bazelrc}")
        self.bazel_cmd = (*interpreter, str(bazel), *startup_flags)
        self.bazel_env = {
            "PATH": os.environ["PATH"],
            "TEST_TMPDIR": str(self.test_tmp_dir),
            "TMP": str(self.tmp_dir),
            "TEMP": str(self.tmp_dir),
            # rules_bazel_integration_test's `bazel.sh` wrapper
            # (`BIT_BAZEL_BINARY`) sources
            # `bazel_tools/tools/bash/runfiles/runfiles.bash` via
            # `RUNFILES_DIR` to locate Bazelisk.
            "RUNFILES_DIR": os.environ["TEST_SRCDIR"],
        }
        bazelisk_cache = bazelisk_home(os.environ, sys.platform)
        if bazelisk_cache:
            self.bazel_env["BAZELISK_HOME"] = bazelisk_cache
        # Always set by `rules_python_integration_test()`;
        # "0" runs the inner Bazel in WORKSPACE mode.
        self.bzlmod = os.environ["RULES_PYTHON_INTEGRATION_TEST_BZLMOD"] == "1"
        # Flags inserted after the command of every Bazel invocation.
        self.bazel_flags = (
            [] if self.bzlmod else ["--noenable_bzlmod", "--enable_workspace"]
        )

    def make_workspace_files_writable(self, *paths: str) -> None:
        """Lets the test change workspace files without changing the sources.

        Args:
            *paths: Paths relative to the workspace root; see
                `make_writable()`. The changes are undone when the test ends.
        """
        for path in paths:
            self.addCleanup(make_writable(self.repo_root / path))

    def run_bazel(self, *args: str, check: bool = True) -> ExecuteResult:
        """Run a bazel invocation.

        Args:
            *args: The args to pass to bazel; the leading `bazel` command is
                added automatically. The first value must be the Bazel command
                (e.g. `build`), after which `self.bazel_flags` are inserted.
            check: True if the execution must succeed, False if failure
                should not raise an error.
        Returns:
            An `ExecuteResult` from running Bazel
        """
        command, *command_args = args
        cmd_args = [*self.bazel_cmd, command, *self.bazel_flags, *command_args]
        env = self.bazel_env
        _logger.info("executing: %s", shlex.join(cmd_args))
        cwd = self.repo_root
        proc_result = subprocess.run(
            args=cmd_args,
            text=True,
            capture_output=True,
            cwd=cwd,
            env=env,
            check=False,
        )
        exec_result = ExecuteResult(cmd_args, env, cwd, proc_result)
        if check and exec_result.exit_code:
            raise ExecuteError(exec_result)
        else:
            return exec_result

    def assert_result_matches(self, result: ExecuteResult, regex: str) -> None:
        """Assert stdout/stderr of an invocation matches a regex.

        Args:
            result: ExecuteResult from `run_bazel` whose stdout/stderr will
                be checked.
            regex: Pattern to match, using `re.search` semantics.
        """
        if not re.search(regex, result.stdout + result.stderr):
            self.fail(
                "Bazel output did not match expected pattern\n"
                + f"expected pattern: {regex}\n"
                + f"invocation details:\n{result.describe()}"
            )
