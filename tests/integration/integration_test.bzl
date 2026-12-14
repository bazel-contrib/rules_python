# Copyright 2023 The Bazel Authors. All rights reserved.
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
"""Helpers for running bazel-in-bazel integration tests."""

load("@bazel_binaries//:defs.bzl", "bazel_binaries")
load(
    "@rules_bazel_integration_test//bazel_integration_test:defs.bzl",
    "bazel_integration_test",
    "integration_test_utils",
)
load("//python:py_test.bzl", "py_test")

# Inherited into integration test actions so `runner.py` can locate Bazelisk's
# cache (`BAZELISK_HOME`, `LOCALAPPDATA`, `XDG_CACHE_HOME`) and fall back to
# `USERPROFILE` on Windows when `TEST_TMPDIR` is outside `execroot`.
_ADDITIONAL_ENV_INHERIT = [
    # keep-sorted start
    "BAZELISK_HOME",
    "LOCALAPPDATA",
    "USERPROFILE",
    "XDG_CACHE_HOME",
    # keep-sorted end
]

def _workspace_bazel_versions(versions):
    """Return the Bazel versions that evaluate WORKSPACE files.

    Bazel 9 ignores WORKSPACE files and accepts `--enable_workspace` as a
    no-op, so a WORKSPACE test on Bazel 9 or later repeats its bzlmod
    counterpart. `self` is the Bazel version of `.bazelversion` (9 or later
    today), which is not known here, so it is skipped too.

    Args:
        versions: {type}`list[str]` the configured Bazel versions, e.g.
            `bazel_binaries.versions.all`.

    Returns:
        {type}`list[str]` the versions before Bazel 9.
    """
    result = []
    for version in versions:
        major, _, _ = version.partition(".")
        if not major.isdigit():
            continue
        if int(major) < 9:
            result.append(version)
    return result

def _test_runner(*, name, bazel_version, py_main, py_deps, py_data):
    """Returns the test runner target for an integration test.

    Args:
        name: Base name of the integration test.
        bazel_version: Inner Bazel version string.
        py_main: Optional `.py` entry point for a custom runner.
        py_deps: Extra `deps` for the custom runner `py_test`.
        py_data: Extra `data` for the custom runner `py_test`.

    Returns:
        Label string of the runner target to pass to `bazel_integration_test`.
    """
    if not py_main:
        return str(Label("//tests/integration:default_test_runner"))

    test_runner = "{}_bazel_{}_py_runner".format(name, bazel_version)
    py_test(
        name = test_runner,
        srcs = [py_main],
        main = py_main,
        data = py_data,
        deps = [str(Label("//tests/integration:runner_lib"))] + py_deps,
        # Hide from ... patterns; should only be run as part
        # of the bazel integration test
        tags = ["manual"],
    )
    return test_runner

def rules_python_integration_test(
        name,
        workspace_path = None,
        extra_workspace_paths = None,
        bzlmod = True,
        tags = None,
        py_main = None,
        py_deps = None,
        py_data = None,
        bazel_versions = None,
        env = None,
        additional_env_inherit = None,
        **kwargs):
    """Runs a bazel-in-bazel integration test.

    Args:
        name: Name of the test. This gets appended by the bazel version.
        workspace_path: The directory name. Defaults to `name` without the
            `_test` suffix.
        extra_workspace_paths: `list[str] | None`, more directories whose
            files the test needs, e.g. a local repository that the workspace
            refers to by a relative path.
        bzlmod: bool, default True. If true, run with bzlmod enabled, otherwise
            disable bzlmod. The test runner is told the mode via the
            `RULES_PYTHON_INTEGRATION_TEST_BZLMOD` environment variable, which
            `runner.TestCase` turns into Bazel flags.
        tags: Test tags.
        py_main: Optional `.py` file to run tests using. This source file is
            the main entry point of a `runner.TestCase` based test runner and
            responsible for executing tests. Defaults to `default_test.py`,
            which runs `bazel info` and `bazel test //...`.
        py_deps: Optional test runner deps to use for setup.
        py_data: Optional test runner data files to use for setup.
        bazel_versions: `list[str] | None`, the bazel versions to test. If
            not specified, defaults to all configured bazel versions, or to
            Bazel 7 and 8 when `bzlmod` is False, the versions that evaluate
            WORKSPACE.
        env: `dict[str, str] | None`, additional environment variables for
            the test. Set `RULES_PYTHON_INTEGRATION_TEST_SHARED_CACHE` to `"0"`
            to not share the inner Bazel's repository caches with other
            tests; see `runner.shared_cache_bazelrc()`.
        additional_env_inherit: `list[str] | None`, extra client environment
            variable names to inherit in addition to the cache and Bazelisk
            variables required by `runner.py`.
        **kwargs: Passed to the upstream `bazel_integration_tests` rule.
    """
    workspace_path = workspace_path or name.removesuffix("_test")
    py_deps = py_deps or []
    py_data = py_data or []
    tags = tags or []
    env = dict(env or {})
    additional_env_inherit = additional_env_inherit or []
    env_inherit_vars = list(_ADDITIONAL_ENV_INHERIT)
    for var in additional_env_inherit:
        if var not in env_inherit_vars:
            env_inherit_vars.append(var)
    env.setdefault(
        "RULES_PYTHON_INTEGRATION_TEST_BZLMOD",
        "1" if bzlmod else "0",
    )

    # Because glob expansion happens at loading time, the bazel-* symlinks
    # in the workspaces can recursively expand to tens-of-thousands of entries,
    # which consumes lots of CPU and RAM and can render the system unusable.
    # To help prevent that, cap the size of the glob expansion.
    workspace_files = []
    for path in [workspace_path] + (extra_workspace_paths or []):
        workspace_files.extend(integration_test_utils.glob_workspace_files(path))
    if len(workspace_files) > 1000:
        fail("Workspace {} has too many files. This likely means a bazel-* " +
             "symlink is being followed when it should be ignored.")

    # bazel_integration_tests creates a separate file group target of the workspace
    # files for each bazel version, even though the file groups are the same
    # for each one.
    # To avoid that, manually create a single filegroup once and re-use it.
    native.filegroup(
        name = name + "_workspace_files",
        srcs = workspace_files + [
            "downloader_cfg.bazelrc",
            "//:distribution",
        ],
    )
    kwargs.setdefault("size", "enormous")
    if bazel_versions == None:
        if bzlmod:
            bazel_versions = bazel_binaries.versions.all
        else:
            bazel_versions = _workspace_bazel_versions(
                bazel_binaries.versions.all,
            )
            if not bazel_versions:
                fail((
                    "{}: no configured Bazel version before 9 evaluates " +
                    "WORKSPACE files; remove the WORKSPACE integration " +
                    "tests (`bzlmod = False`)"
                ).format(name))
    for bazel_version in bazel_versions:
        test_runner = _test_runner(
            name = name,
            bazel_version = bazel_version,
            py_main = py_main,
            py_deps = py_deps,
            py_data = py_data,
        )
        bazel_integration_test(
            name = "{}_bazel_{}".format(name, bazel_version),
            workspace_path = workspace_path,
            test_runner = test_runner,
            bazel_version = bazel_version,
            workspace_files = [name + "_workspace_files"],
            env = env | {
                # Tells the runner which Bazel it runs; see
                # `runner.shared_cache_bazelrc()`.
                "RULES_PYTHON_INTEGRATION_TEST_BAZEL_VERSION": bazel_version,
            },
            additional_env_inherit = env_inherit_vars,
            # Override the tags so that the `manual` tag isn't applied.
            tags = tags + [
                # These tests are very heavy weight, so much so that only a couple
                # can be run in parallel without harming their reliability,
                # overall runtime, and the system's stability. Unfortunately,
                # there doesn't appear to be a way to tell Bazel to limit their
                # concurrency, only disable it entirely with exclusive.
                "exclusive",
                # The runner shares the inner Bazel caches outside the
                # test directory; see `runner.shared_cache_root()`.
                "no-sandbox",
                # The CI RBE setup can't successfully run these tests remotely.
                "no-remote-exec",
                # A special tag is used so CI can run them as a separate job.
                "integration-test",
            ],
            **kwargs
        )
