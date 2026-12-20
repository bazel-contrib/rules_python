#!/usr/bin/env python3
"""Generate the jobs of the bazel-contrib Buildkite pipeline.

Usage: dev/buildkite/pipeline.py | buildkite-agent pipeline upload

The pipeline bootstrap runs it through the .buildkite/pipeline.py stub.

Emits Buildkite JSON using only the Python standard library; no input files
or credentials are required. The jobs are:

- Linux fast tests for the supported Bazel versions.
- The release artifacts job, which builds the files that the release workflow
  downloads; see dev/release_artifacts/download_from_buildkite.py.
- Buildifier and the tasks of .bazelci/presubmit.yml, which the bazel
  organization's BazelCI pipeline also runs. TASKS mirrors that file; keep the
  two in sync. Tasks on platforms without a bazel-contrib queue are skipped.

See dev/buildkite/README.md.
"""

from __future__ import annotations

import json
import shlex
from typing import Dict, List, Optional, Tuple, TypedDict, Union, cast

_BAZEL_VERSIONS = ("7.x", "8.x", "9.x")

# download_from_buildkite.py finds the job by this key.
RELEASE_ARTIFACTS_KEY = "release-artifacts"

# The version and warnings of the `buildifier` entry of .bazelci/presubmit.yml.
BUILDIFIER_VERSION = "8.2.1"
BUILDIFIER_WARNINGS = "all"

# The Buildkite agent rules of each BazelCI platform. Linux jobs have no rules:
# they run on the cluster's default queue, and the Default cluster has no queue
# named `default`. None marks a platform without bazel-contrib agents; its
# tasks stay in TASKS, in sync with .bazelci/presubmit.yml, but get no job.
AGENTS: Dict[str, Optional[Dict[str, str]]] = {
    "ubuntu2204": {},
    # The Default cluster only has the hosted `linux-small` queue so far; an
    # upload with these queues fails with "Queue 'macos_arm64' does not
    # exist". Set {"queue": "<name>"} once the queues exist.
    "macos_arm64": None,
    "windows": None,
    # No Debian agents; BazelCI runs these tasks.
    "debian13": None,
    # Needs the bazel organization's RBE setup (@buildkite_config); BazelCI
    # runs these tasks.
    "rbe_ubuntu2404": None,
}

# BazelCI adds these flags to the test_flags and coverage_flags of a task; see
# execute_bazel_test() in bazelci.py and pipelines/bazelci.yq of
# bazel-contrib/bazel-contrib-infra.
_BAZELCI_TEST_FLAGS = ("--build_tests_only", "--flaky_test_attempts=3")


class _Task(TypedDict, total=False):
    """A task of .bazelci/presubmit.yml; the keys have the same meaning.

    A tuple as `platform` or `bazel` expands the task like the BazelCI matrix:
    one job per value. Targets don't list `--`: the commands put one before
    the targets, so that `-` patterns are exclusions.
    """

    name: str
    platform: Union[str, Tuple[str, ...]]
    # USE_BAZEL_VERSION; without it, Bazelisk reads .bazelversion.
    bazel: Union[str, Tuple[str, ...]]
    working_directory: str
    # Run before the Bazel commands; batch_commands on Windows instead.
    shell_commands: List[str]
    batch_commands: List[str]
    build_flags: List[str]
    build_targets: List[str]
    test_flags: List[str]
    test_targets: List[str]
    coverage_flags: List[str]
    coverage_targets: List[str]
    # Exit statuses that don't fail the build, as Buildkite's soft_fail takes.
    soft_fail: List[Dict[str, int]]


def _merge(*bases: _Task, **fields) -> _Task:
    """Return the bases and fields merged like YAML `<<:` keys: the last wins."""
    task: _Task = {}
    for base in bases:
        task.update(base)
    task.update(cast(_Task, fields))
    return task


# The anchors of .bazelci/presubmit.yml. `skip_in_bazel_downstream_pipeline`
# is left out: this pipeline isn't Bazel's downstream pipeline.

# &minimum_supported_version
_MIN_BAZEL: _Task = {"bazel": "7.x"}

# &reusable_config
_REUSABLE_BUILD_FLAGS = [
    "--experimental_repository_cache_hardlinks=false",
    "--keep_going",
    "--build_tag_filters=-integration-test",
    "--verbose_failures",
    "--config=ci",
]
_REUSABLE_TEST_FLAGS = [
    "--test_tag_filters=-integration-test",
    "--config=ci",
]
_REUSABLE: _Task = {
    "build_targets": ["...", "@rules_python//examples/wheel/..."],
    "build_flags": _REUSABLE_BUILD_FLAGS,
    "test_targets": ["..."],
    "test_flags": _REUSABLE_TEST_FLAGS,
}

# &common_workspace_flags_min_bazel
_WORKSPACE_MIN_BAZEL: _Task = {
    "build_flags": [
        "--experimental_repository_cache_hardlinks=false",
        "--noenable_bzlmod",
        "--build_tag_filters=-integration-test",
    ],
    "test_flags": ["--noenable_bzlmod", "--test_tag_filters=-integration-test"],
    "coverage_flags": ["--noenable_bzlmod", "--test_tag_filters=-integration-test"],
}

# &common_workspace_flags
_WORKSPACE_FLAGS = ["--noenable_bzlmod", "--enable_workspace"]
_WORKSPACE: _Task = {
    "bazel": "7.x",
    "build_flags": [*_WORKSPACE_FLAGS, "--build_tag_filters=-integration-test"],
    "test_flags": [*_WORKSPACE_FLAGS, "--test_tag_filters=-integration-test"],
    "coverage_flags": [*_WORKSPACE_FLAGS, "--test_tag_filters=-integration-test"],
}

# &common_bazelinbazel_config
_BAZEL_IN_BAZEL: _Task = {
    "build_flags": ["--build_tag_filters=integration-test"],
    "test_flags": [
        "--test_tag_filters=integration-test",
        "--jobs=2",
        # Only a few of the expensive integration tests can run concurrently
        # without harming reliability and runtime.
        "--local_test_jobs=2",
    ],
    "build_targets": ["..."],
    "test_targets": ["..."],
}

# &reusable_build_test_all
_BUILD_TEST_ALL: _Task = {"build_targets": ["..."], "test_targets": ["..."]}

# &coverage_targets_bootstrap
_COVERAGE_BOOTSTRAP: _Task = {
    "coverage_targets": ["//tests/bootstrap_impls:stdlib_shadowing_system_python_test"],
}

# &coverage_targets_example_multi_python
_COVERAGE_MULTI_PYTHON: _Task = {
    "coverage_targets": [
        "//tests:my_lib_3_10_test",
        "//tests:my_lib_3_11_test",
        "//tests:my_lib_3_12_test",
        "//tests:my_lib_3_13_test",
        "//tests:my_lib_3_14_test",
        "//tests:my_lib_default_test",
        "//tests:version_3_10_test",
        "//tests:version_3_11_test",
        "//tests:version_3_12_test",
        "//tests:version_3_13_test",
        "//tests:version_3_14_test",
        "//tests:version_default_test",
    ],
}

# &gazelle_common_bcr
_GAZELLE_BCR: _Task = {
    "name": "Gazelle: BCR, Bazel {bazel}",
    "bazel": _BAZEL_VERSIONS,
    "working_directory": "gazelle/examples/bzlmod_build_file_generation",
    "shell_commands": [
        "echo 'common --override_module=rules_python=' >> .bazelrc",
        "bazel run //:gazelle_python_manifest.update",
        "bazel run //:gazelle -- update",
    ],
    "batch_commands": [
        "echo common --override_module=rules_python= >> .bazelrc ",
        " bazel run //:gazelle_python_manifest.update ",
        " bazel run //:gazelle -- update",
    ],
    "build_targets": ["//...", ":modules_map"],
    "test_targets": ["//..."],
}

# The matrix of .bazelci/presubmit.yml.
_MATRIX_PLATFORMS = ("ubuntu2204", "debian13", "macos_arm64", "windows")


def _compile_pip_requirements_commands(os_lock_file: str) -> List[str]:
    """Return commands that check that the requirements update targets work."""
    return [
        "echo '' > requirements_lock.txt",
        "! git diff --exit-code",
        "bazel run //:requirements.update",
        "git diff --exit-code",
        f"echo '' > {os_lock_file}",
        "! git diff --exit-code",
        "bazel run //:os_specific_requirements.update",
        "git diff --exit-code",
    ]


_FROM_EXTERNAL_REPO = (
    "tests/integration/compile_pip_requirements_test_from_external_repo"
)
# Checks that @compile_pip_requirements//:requirements_test does the right thing.
_FROM_EXTERNAL_REPO_COMMANDS = ["bazel test @compile_pip_requirements//..."]

_WINDOWS_NO_SYMLINKS_FLAGS = [
    "--keep_going",
    # The CI user may be able to create symlinks, so force the fallback.
    "--action_env=RULES_PYTHON_TESTING_DISABLE_SYMLINKS=1",
    # Without symlinks, Bazel creates a junction instead of a copy in the
    # runfiles tree for an output that isn't downloaded from the remote cache
    # yet, and a junction to a file doesn't work.
    "--remote_download_all",
    # Also a build flag, so that `bazel test` reuses the analysis cache.
    "--test_env=RULES_PYTHON_TESTING_DISABLE_SYMLINKS=1",
]

# Advisory jobs; release candidates and rolling releases may have regressions.
_ADVISORY = [{"exit_status": 1}, {"exit_status": 3}]

# The tasks of .bazelci/presubmit.yml, by task id, in the same order.
TASKS: Dict[str, _Task] = {
    # Runs next to the buildifier job: BazelCI's buildifier job can't run
    # other commands.
    "gazelle_check": {
        "name": "Lint: Gazelle",
        "platform": "ubuntu2204",
        "shell_commands": [".bazelci/check_gazelle.sh"],
    },
    "bcr_test": {
        "name": "BCR: Bazel {bazel}",
        "platform": _MATRIX_PLATFORMS,
        "working_directory": "examples/bzlmod",
        "bazel": _BAZEL_VERSIONS,
        "build_flags": ["--keep_going"],
        "test_flags": ["--keep_going"],
        "build_targets": ["//..."],
        "test_targets": ["//..."],
    },
    "gazelle_bcr_ubuntu": _merge(_GAZELLE_BCR, platform="ubuntu2204"),
    "gazelle_bcr_debian": _merge(_GAZELLE_BCR, platform="debian13"),
    "gazelle_bcr_macos_arm64": _merge(_GAZELLE_BCR, platform="macos_arm64"),
    "gazelle_extension_min": _merge(
        _WORKSPACE_MIN_BAZEL,
        _MIN_BAZEL,
        name="Gazelle: workspace, minimum supported Bazel version",
        platform="ubuntu2204",
        build_targets=["//..."],
        test_targets=["//..."],
        working_directory="gazelle",
    ),
    "gazelle_extension_workspace": _merge(
        _WORKSPACE,
        name="Gazelle: workspace",
        platform="ubuntu2204",
        build_targets=["//..."],
        test_targets=["//..."],
        working_directory="gazelle",
    ),
    "gazelle_extension": {
        "name": "Gazelle: default settings",
        "platform": "ubuntu2204",
        "build_targets": ["//..."],
        "test_targets": ["//..."],
        "working_directory": "gazelle",
    },
    "sphinxdocs_ubuntu": {
        "name": "Sphinxdocs: Ubuntu",
        "working_directory": "sphinxdocs",
        "platform": "ubuntu2204",
        "shell_commands": ["../.bazelci/isolate.sh sphinxdocs"],
        "build_targets": ["//..."],
        "test_targets": ["//..."],
    },
    "sphinxdocs_mac": {
        "name": "Sphinxdocs: Mac",
        "working_directory": "sphinxdocs",
        "platform": "macos_arm64",
        "shell_commands": ["../.bazelci/isolate.sh sphinxdocs"],
        "build_targets": ["//..."],
        "test_targets": ["//..."],
    },
    "ubuntu_min_workspace": _merge(
        _MIN_BAZEL,
        _REUSABLE,
        _WORKSPACE_MIN_BAZEL,
        name="Default: Ubuntu, workspace, minimum Bazel",
        platform="ubuntu2204",
    ),
    "ubuntu_min_bzlmod": _merge(
        _MIN_BAZEL,
        _REUSABLE,
        name="Default: Ubuntu, bzlmod, minimum Bazel",
        platform="ubuntu2204",
        bazel="7.x",
    ),
    "ubuntu": _merge(
        _REUSABLE,
        _COVERAGE_BOOTSTRAP,
        name="Default: Ubuntu, Bazel {bazel}",
        platform="ubuntu2204",
        bazel=_BAZEL_VERSIONS,
    ),
    "ubuntu_upcoming": _merge(
        _REUSABLE,
        name="Default: Ubuntu, upcoming Bazel",
        platform="ubuntu2204",
        bazel="last_rc",
        soft_fail=_ADVISORY,
    ),
    "ubuntu_rolling": {
        "name": "Default: Ubuntu, rolling Bazel",
        "platform": "ubuntu2204",
        "bazel": "rolling",
        "soft_fail": _ADVISORY,
        "test_targets": ["//tests/..."],
        "test_flags": [*_REUSABLE_TEST_FLAGS, "--keep_going"],
    },
    "ubuntu_workspace": _merge(
        _REUSABLE,
        _WORKSPACE,
        name="Default: Ubuntu, workspace",
        platform="ubuntu2204",
    ),
    "mac_workspace": _merge(
        _REUSABLE,
        _WORKSPACE,
        name="Default: Mac, workspace",
        platform="macos_arm64",
    ),
    # Most of tests/integration fail on Windows with workspace.
    "windows_workspace": _merge(
        _REUSABLE,
        _WORKSPACE,
        name="Default: Windows, workspace",
        platform="windows",
        build_targets=["...", "@rules_python//examples/wheel/..."],
        build_flags=[
            *_WORKSPACE_FLAGS,
            "--keep_going",
            "--build_tag_filters=-integration-test",
        ],
        test_targets=["..."],
        test_flags=[*_WORKSPACE_FLAGS, "--test_tag_filters=-integration-test"],
    ),
    "debian": _merge(
        _REUSABLE,
        name="Default: Debian, Bazel {bazel}",
        platform="debian13",
        bazel=_BAZEL_VERSIONS,
    ),
    "macos_arm64": _merge(
        _REUSABLE,
        name="Default: MacOS, Bazel {bazel}",
        platform="macos_arm64",
        bazel=_BAZEL_VERSIONS,
    ),
    "windows": _merge(
        _REUSABLE,
        name="Default: Windows, Bazel {bazel}",
        platform="windows",
        bazel=_BAZEL_VERSIONS,
        test_flags=[
            *_REUSABLE_TEST_FLAGS,
            "--test_tag_filters=-integration-test,-fix-windows",
        ],
    ),
    "rbe_min": _merge(
        _MIN_BAZEL,
        _REUSABLE,
        name="RBE: Ubuntu, minimum Bazel",
        platform="rbe_ubuntu2404",
        build_flags=[
            *_REUSABLE_BUILD_FLAGS,
            "--extra_toolchains=@buildkite_config//config:cc-toolchain",
            "--build_tag_filters=-docs",
        ],
        test_flags=[
            *_REUSABLE_TEST_FLAGS,
            "--test_tag_filters=-integration-test,-acceptance-test,-docs",
            "--extra_toolchains=@buildkite_config//config:cc-toolchain",
        ],
    ),
    "rbe": _merge(
        _REUSABLE,
        name="RBE: Ubuntu",
        platform="rbe_ubuntu2404",
        bazel="8.x",
        test_flags=[
            *_REUSABLE_TEST_FLAGS,
            "--test_tag_filters=-integration-test,-acceptance-test",
            "--extra_toolchains=@buildkite_config//config:cc-toolchain",
        ],
    ),
    "integration_test_build_file_generation_ubuntu_minimum_supported_workspace": _merge(
        _MIN_BAZEL,
        _BUILD_TEST_ALL,
        _WORKSPACE_MIN_BAZEL,
        name="examples/build_file_generation: Ubuntu, workspace, minimum Bazel",
        working_directory="examples/build_file_generation",
        platform="ubuntu2204",
    ),
    "integration_test_build_file_generation_ubuntu_workspace": _merge(
        _BUILD_TEST_ALL,
        _WORKSPACE,
        name="examples/build_file_generation: Ubuntu, workspace",
        working_directory="examples/build_file_generation",
        platform="ubuntu2204",
    ),
    "integration_test_build_file_generation_debian_workspace": _merge(
        _BUILD_TEST_ALL,
        _WORKSPACE,
        name="examples/build_file_generation: Debian, workspace",
        working_directory="examples/build_file_generation",
        platform="debian13",
    ),
    "integration_test_build_file_generation_macos_workspace": _merge(
        _BUILD_TEST_ALL,
        _WORKSPACE,
        name="examples/build_file_generation: macOS, workspace",
        working_directory="examples/build_file_generation",
        platform="macos_arm64",
    ),
    "integration_test_build_file_generation_windows_workspace": _merge(
        _BUILD_TEST_ALL,
        _WORKSPACE,
        name="examples/build_file_generation: Windows, workspace",
        working_directory="examples/build_file_generation",
        platform="windows",
    ),
    "integration_test_bzlmod_ubuntu_vendor": _merge(
        _BUILD_TEST_ALL,
        name="examples/bzlmod: bazel vendor",
        working_directory="examples/bzlmod",
        platform="ubuntu2204",
        shell_commands=[
            "bazel vendor --vendor_dir=./vendor //...",
            "bazel build --vendor_dir=./vendor //...",
            "rm -rf ./vendor",
        ],
    ),
    "integration_test_bzlmod_windows_no_symlinks": _merge(
        _BUILD_TEST_ALL,
        name="examples/bzlmod: Windows, without symlinks",
        working_directory="examples/bzlmod",
        platform="windows",
        bazel="8.x",
        # The last value wins, so this overrides the setting in .bazelrc to
        # check that binaries work without the privilege to create symlinks.
        batch_commands=["echo startup --nowindows_enable_symlinks >> .bazelrc"],
        build_flags=_WINDOWS_NO_SYMLINKS_FLAGS,
        test_flags=_WINDOWS_NO_SYMLINKS_FLAGS,
    ),
    "integration_test_multi_python_versions_ubuntu_workspace": _merge(
        _BUILD_TEST_ALL,
        _WORKSPACE,
        _COVERAGE_MULTI_PYTHON,
        name="examples/multi_python_versions: Ubuntu, workspace",
        working_directory="examples/multi_python_versions",
        platform="ubuntu2204",
    ),
    "integration_test_multi_python_versions_debian_workspace": _merge(
        _BUILD_TEST_ALL,
        _WORKSPACE,
        _COVERAGE_MULTI_PYTHON,
        name="examples/multi_python_versions: Debian, workspace",
        working_directory="examples/multi_python_versions",
        platform="debian13",
    ),
    "integration_test_multi_python_versions_macos_workspace": _merge(
        _BUILD_TEST_ALL,
        _WORKSPACE,
        _COVERAGE_MULTI_PYTHON,
        name="examples/multi_python_versions: MacOS, workspace",
        working_directory="examples/multi_python_versions",
        platform="macos_arm64",
    ),
    # Coverage isn't supported on Windows.
    "integration_test_multi_python_versions_windows_workspace": _merge(
        _BUILD_TEST_ALL,
        _WORKSPACE,
        name="examples/multi_python_versions: Windows, workspace",
        working_directory="examples/multi_python_versions",
        platform="windows",
    ),
    "integration_test_pip_parse_ubuntu_min_workspace": _merge(
        _MIN_BAZEL,
        _WORKSPACE_MIN_BAZEL,
        _BUILD_TEST_ALL,
        name="examples/pip_parse: Ubuntu, workspace, minimum supported Bazel version",
        working_directory="examples/pip_parse",
        platform="ubuntu2204",
    ),
    "integration_test_pip_parse_ubuntu_min_bzlmod": _merge(
        _MIN_BAZEL,
        _BUILD_TEST_ALL,
        name="examples/pip_parse: Ubuntu, bzlmod, minimum supported Bazel version",
        working_directory="examples/pip_parse",
        platform="ubuntu2204",
        bazel="7.x",
    ),
    "integration_test_pip_parse_ubuntu": _merge(
        _BUILD_TEST_ALL,
        name="examples/pip_parse: Ubuntu",
        working_directory="examples/pip_parse",
        platform="ubuntu2204",
    ),
    "integration_test_pip_parse_debian": _merge(
        _BUILD_TEST_ALL,
        name="examples/pip_parse: Debian",
        working_directory="examples/pip_parse",
        platform="debian13",
    ),
    "integration_test_pip_parse_macos": _merge(
        _BUILD_TEST_ALL,
        name="examples/pip_parse: MacOS",
        working_directory="examples/pip_parse",
        platform="macos_arm64",
    ),
    "integration_test_pip_parse_windows": _merge(
        _BUILD_TEST_ALL,
        name="examples/pip_parse: Windows",
        working_directory="examples/pip_parse",
        platform="windows",
    ),
    "integration_test_pip_parse_vendored_ubuntu_min_workspace": _merge(
        _MIN_BAZEL,
        _WORKSPACE_MIN_BAZEL,
        _BUILD_TEST_ALL,
        name="examples/pip_parse_vendored: Ubuntu, workspace, minimum Bazel",
        working_directory="examples/pip_parse_vendored",
        platform="ubuntu2204",
    ),
    "integration_test_pip_parse_vendored_ubuntu": _merge(
        _BUILD_TEST_ALL,
        _WORKSPACE,
        name="examples/pip_parse_vendored: Ubuntu",
        working_directory="examples/pip_parse_vendored",
        platform="ubuntu2204",
    ),
    "integration_test_pip_parse_vendored_debian": _merge(
        _BUILD_TEST_ALL,
        _WORKSPACE,
        name="examples/pip_parse_vendored: Debian",
        working_directory="examples/pip_parse_vendored",
        platform="debian13",
    ),
    "integration_test_pip_parse_vendored_macos": _merge(
        _BUILD_TEST_ALL,
        _WORKSPACE,
        name="examples/pip_parse_vendored: MacOS",
        working_directory="examples/pip_parse_vendored",
        platform="macos_arm64",
    ),
    # No Windows task: the checked in file is generated by a repository rule
    # that renders OS-specific paths.
    "integration_test_bazelinbazel_ubuntu": _merge(
        _BAZEL_IN_BAZEL,
        name="tests/integration bazel-in-bazel: Ubuntu",
        platform="ubuntu2204",
    ),
    "integration_test_bazelinbazel_debian": _merge(
        _BAZEL_IN_BAZEL,
        name="tests/integration bazel-in-bazel: Debian",
        platform="debian13",
    ),
    # The bazel-in-bazel tests on macOS and Windows have bitrotted; only run
    # the subset of most interest.
    "integration_test_bazelinbazel_macos": _merge(
        _BAZEL_IN_BAZEL,
        name="tests/integration bazel-in-bazel: macOS (subset)",
        platform="macos_arm64",
        build_targets=["//tests/integration:subset"],
        test_targets=["//tests/integration:subset"],
    ),
    "integration_test_bazelinbazel_windows": _merge(
        _BAZEL_IN_BAZEL,
        name="tests/integration bazel-in-bazel: Windows (subset)",
        platform="windows",
        build_targets=["//tests/integration:subset"],
        test_targets=["//tests/integration:subset"],
    ),
    "integration_test_compile_pip_requirements_ubuntu": _merge(
        _BUILD_TEST_ALL,
        name="compile_pip_requirements: Ubuntu",
        working_directory="tests/integration/compile_pip_requirements",
        platform="ubuntu2204",
        shell_commands=_compile_pip_requirements_commands(
            "requirements_lock_linux.txt"
        ),
    ),
    "integration_test_compile_pip_requirements_debian": _merge(
        _BUILD_TEST_ALL,
        name="compile_pip_requirements: Debian",
        working_directory="tests/integration/compile_pip_requirements",
        platform="debian13",
        shell_commands=_compile_pip_requirements_commands(
            "requirements_lock_linux.txt"
        ),
    ),
    "integration_test_compile_pip_requirements_macos": _merge(
        _BUILD_TEST_ALL,
        name="compile_pip_requirements: MacOS",
        working_directory="tests/integration/compile_pip_requirements",
        platform="macos_arm64",
        shell_commands=_compile_pip_requirements_commands(
            "requirements_lock_darwin.txt"
        ),
    ),
    # BazelCI ignores shell_commands on Windows; so does this pipeline.
    "integration_test_compile_pip_requirements_windows": _merge(
        _BUILD_TEST_ALL,
        name="compile_pip_requirements: Windows",
        working_directory="tests/integration/compile_pip_requirements",
        platform="windows",
        shell_commands=_compile_pip_requirements_commands(
            "requirements_lock_windows.txt"
        ),
    ),
    "integration_compile_pip_requirements_test_from_external_repo_ubuntu_min_workspace": (
        _merge(
            _MIN_BAZEL,
            _WORKSPACE_MIN_BAZEL,
            name=(
                "compile_pip_requirements_test_from_external_repo: Ubuntu, "
                "workspace, minimum Bazel"
            ),
            working_directory=_FROM_EXTERNAL_REPO,
            platform="ubuntu2204",
            shell_commands=_FROM_EXTERNAL_REPO_COMMANDS,
        )
    ),
    "integration_compile_pip_requirements_test_from_external_repo_ubuntu_min_bzlmod": (
        _merge(
            _MIN_BAZEL,
            name=(
                "compile_pip_requirements_test_from_external_repo: Ubuntu, "
                "bzlmod, minimum Bazel"
            ),
            working_directory=_FROM_EXTERNAL_REPO,
            platform="ubuntu2204",
            bazel="7.x",
            shell_commands=_FROM_EXTERNAL_REPO_COMMANDS,
        )
    ),
    "integration_compile_pip_requirements_test_from_external_repo_ubuntu": {
        "name": "compile_pip_requirements_test_from_external_repo: Ubuntu",
        "working_directory": _FROM_EXTERNAL_REPO,
        "platform": "ubuntu2204",
        "shell_commands": _FROM_EXTERNAL_REPO_COMMANDS,
    },
    "integration_compile_pip_requirements_test_from_external_repo_debian": {
        "name": "compile_pip_requirements_test_from_external_repo: Debian",
        "working_directory": _FROM_EXTERNAL_REPO,
        "platform": "debian13",
        "shell_commands": _FROM_EXTERNAL_REPO_COMMANDS,
    },
    "integration_compile_pip_requirements_test_from_external_repo_macos": {
        "name": "compile_pip_requirements_test_from_external_repo: macOS",
        "working_directory": _FROM_EXTERNAL_REPO,
        "platform": "macos_arm64",
        "shell_commands": _FROM_EXTERNAL_REPO_COMMANDS,
    },
    # Runs nothing: BazelCI ignores shell_commands on Windows, and the task has
    # no targets. It gets no job.
    "integration_compile_pip_requirements_test_from_external_repo_windows": {
        "name": "compile_pip_requirements_test_from_external_repo: Windows",
        "working_directory": _FROM_EXTERNAL_REPO,
        "platform": "windows",
        "shell_commands": _FROM_EXTERNAL_REPO_COMMANDS,
    },
}


def pipeline() -> Dict[str, List[Union[_Step, _Group]]]:
    """Return all jobs; the presubmit tasks are grouped by their name prefix."""
    steps: List[Union[_Step, _Group]] = []
    steps.extend(_other_steps())
    groups: Dict[str, _Group] = {}
    for step in task_steps():
        # e.g. "examples/pip_parse" for "examples/pip_parse: Ubuntu".
        group = step["label"].split(":")[0]
        if group not in groups:
            groups[group] = {"group": group, "steps": []}
            steps.append(groups[group])
        groups[group]["steps"].append(step)
    return {"steps": steps}


def jobs() -> List[_Step]:
    """Return all jobs in pipeline() order, without the groups."""
    return _other_steps() + task_steps()


def _other_steps() -> List[_Step]:
    """Return the jobs that aren't tasks of .bazelci/presubmit.yml."""
    return _fast_test_steps() + _release_artifacts_steps() + [_buildifier_step()]


def _fast_test_steps() -> List[_Step]:
    """Return Linux root-workspace fast tests for supported Bazel versions."""
    steps: List[_Step] = []
    for version in _BAZEL_VERSIONS:
        steps.append(
            {
                "label": f":python: Linux / Bazel {version} (fast tests)",
                "key": f"linux-bazel-{version[0]}",
                "env": {"USE_BAZEL_VERSION": version},
                "command": "set -euo pipefail\nbazel test --config=ci --config=fast-tests //...",
            }
        )
    return steps


def _release_artifacts_steps() -> List[_Step]:
    """Return the job that builds, checks and uploads the release artifacts.

    cross_build.sh cross-builds the platform binaries and builds the runfiles
    wheel, each in its own log group, then uploads the files with a
    SHA256SUMS file.
    """
    return [
        {
            "label": ":package: Release artifacts (cross-built and wheel)",
            "key": RELEASE_ARTIFACTS_KEY,
            "env": {},
            "command": "set -euo pipefail\ndev/release_artifacts/cross_build.sh",
            "timeout_in_minutes": 60,
        }
    ]


def _buildifier_step() -> _Step:
    """Return the buildifier job of BazelCI; the image runs buildifier."""
    return {
        "label": ":buildifier: Buildifier",
        "key": "buildifier",
        "plugins": [
            {
                "docker#v3.8.0": {
                    "image": "gcr.io/bazel-public/buildifier",
                    "environment": [
                        f"BUILDIFIER_VERSION={BUILDIFIER_VERSION}",
                        f"BUILDIFIER_WARNINGS={BUILDIFIER_WARNINGS}",
                    ],
                }
            }
        ],
    }


def task_steps() -> List[_Step]:
    """Return the jobs of TASKS, without the tasks that skipped_tasks() lists."""
    steps: List[_Step] = []
    for key, platform, bazel, task in _expand_tasks():
        agents = AGENTS[platform]
        command = _command(platform, task)
        if agents is None or command is None:
            continue
        label = task["name"].format(bazel=bazel)
        if not isinstance(task["platform"], str):
            label += f" ({platform})"
        step: _Step = {
            "label": label,
            "key": key,
            "env": {"USE_BAZEL_VERSION": bazel} if bazel else {},
            "command": command,
        }
        if agents:
            step["agents"] = agents
        if "soft_fail" in task:
            step["soft_fail"] = task["soft_fail"]
        if "test_targets" in task or "coverage_targets" in task:
            logs = "bazel-testlogs/**/test.log"
            if "working_directory" in task:
                logs = task["working_directory"] + "/" + logs
            step["artifact_paths"] = [logs]
        steps.append(step)
    return steps


def skipped_tasks() -> Dict[str, str]:
    """Return the job keys of TASKS that get no job, with the reason."""
    skipped: Dict[str, str] = {}
    for key, platform, _, task in _expand_tasks():
        if AGENTS[platform] is None:
            skipped[key] = f"no {platform} agents"
        elif _command(platform, task) is None:
            skipped[key] = f"no commands on {platform}"
    return skipped


def _expand_tasks() -> List[Tuple[str, str, str, _Task]]:
    """Return (job key, platform, bazel version, task) for each matrix entry."""
    expanded: List[Tuple[str, str, str, _Task]] = []
    for task_id, task in TASKS.items():
        for platform, platform_suffix in _values(task.get("platform"), "-{}"):
            bazel_values = _values(task.get("bazel", ""), "-bazel-{}")
            for bazel, bazel_suffix in bazel_values:
                key = task_id + platform_suffix + bazel_suffix
                expanded.append((key, platform, bazel, task))
    return expanded


def _values(value, suffix: str) -> List[Tuple[str, str]]:
    """Return (value, key suffix) pairs; only a matrix value gets a suffix."""
    if isinstance(value, str):
        return [(value, "")]
    pairs: List[Tuple[str, str]] = []
    for item in value:
        # Keys can't contain dots: "7.x" becomes "7".
        pairs.append((item, suffix.format(item.split(".")[0])))
    return pairs


def _command(platform: str, task: _Task) -> Optional[str]:
    """Return the bash command of a task, or None if it runs nothing.

    Like BazelCI, it runs the setup commands, then builds, tests and collects
    coverage. Windows agents run bash too, so each batch command runs through
    cmd.exe; BazelCI ignores shell_commands on Windows.
    """
    lines: List[str] = []
    if platform == "windows":
        for batch_command in task.get("batch_commands", []):
            # `//c`: Git Bash would turn `/c` into a path.
            lines.append("cmd //c " + shlex.quote(batch_command))
    else:
        lines.extend(task.get("shell_commands", []))
    for verb, extra_flags, flags, targets in (
        ("build", (), task.get("build_flags", []), task.get("build_targets")),
        (
            "test",
            _BAZELCI_TEST_FLAGS,
            task.get("test_flags", []),
            task.get("test_targets"),
        ),
        (
            "coverage",
            _BAZELCI_TEST_FLAGS,
            task.get("coverage_flags", []),
            task.get("coverage_targets"),
        ),
    ):
        if targets:
            args = ["bazel", verb, *extra_flags, *flags]
            # Exclusions like `-//foo/...` must follow `--`.
            args += ["--", *targets]
            lines.append(_join(args))
    if not lines:
        return None
    header = ["set -euo pipefail"]
    if "working_directory" in task:
        header.append("cd " + shlex.quote(task["working_directory"]))
    return "\n".join(header + lines)


def _join(args: List[str]) -> str:
    return " ".join(shlex.quote(arg) for arg in args)


class _RequiredStep(TypedDict):
    # Display name in Buildkite.
    label: str


class _Step(_RequiredStep, total=False):
    # Stable identifier of the job.
    key: str
    # Extra environment variables of the job, e.g. the Bazelisk version.
    env: Dict[str, str]
    # Bash command run from the root workspace.
    command: str
    # Selects the agent queue; the cluster's default queue without it.
    agents: Dict[str, str]
    # Cancels a stuck job.
    timeout_in_minutes: int
    # Exit statuses that don't fail the build.
    soft_fail: List[Dict[str, int]]
    # Files to upload after the job, relative to the checkout root.
    artifact_paths: List[str]
    # Buildkite plugins, e.g. docker.
    plugins: List[Dict[str, Dict[str, object]]]


class _Group(TypedDict):
    # Display name of the group of jobs.
    group: str
    steps: List[_Step]


if __name__ == "__main__":
    print(json.dumps(pipeline(), indent=2))
