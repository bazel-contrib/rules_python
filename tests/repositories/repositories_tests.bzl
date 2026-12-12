"""Tests for the `.bzl` files that `//python:repositories.bzl` loads."""

load("@bazel_skylib//:bzl_library.bzl", "StarlarkLibraryInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")

# The repositories that `py_repositories` creates and that are not defined
# before it by the `WORKSPACE` files of the users.
_REPOS_FROM_PY_REPOSITORIES = {
    "pypackaging.bzl": None,
    "toml.bzl": None,
}

_tests = []

# NOTE: The users load `py_repositories` from `//python:repositories.bzl`, so
# if it loaded a file from a repository that `py_repositories` creates, then
# all of the WORKSPACE builds would fail with `Cycle in the workspace file
# detected`. This is why the files that are loaded by the WORKSPACE macros,
# e.g. `coverage_workspace.bzl`, do not use `@pypackaging.bzl` to evaluate the
# markers and parse the versions.
def _test_only_loads_from_repos_available_before_py_repositories(name):
    analysis_test(
        name = name,
        impl = _test_only_loads_from_repos_available_before_py_repositories_impl,
        target = "//python:repositories",
    )

def _test_only_loads_from_repos_available_before_py_repositories_impl(env, target):
    got = []
    for src in target[StarlarkLibraryInfo].transitive_srcs.to_list():
        repo = src.owner.workspace_name

        # Bzlmod uses `+` (`~` before Bazel 8) to separate the module name
        # from the rest of the canonical repository name.
        repo, _, _ = repo.partition("+")
        repo, _, _ = repo.partition("~")
        if repo in _REPOS_FROM_PY_REPOSITORIES:
            got.append(str(src.owner))

    env.expect.that_collection(
        got,
        expr = "files loaded by {} from repos created by py_repositories".format(target.label),
    ).contains_exactly([])

_tests.append(_test_only_loads_from_repos_available_before_py_repositories)

def repositories_test_suite(name):
    test_suite(
        name = name,
        tests = _tests,
    )
