"""Tests for the `.bzl` files that `//python:repositories.bzl` loads."""

load("@bazel_skylib//:bzl_library.bzl", "StarlarkLibraryInfo")
load("@rules_testing//lib:analysis_test.bzl", "analysis_test")
load("@rules_testing//lib:test_suite.bzl", "test_suite")

# The repositories that the files loaded by `//python:repositories.bzl` can
# load from, which are the ones that exist before `py_repositories` is called
# in the `WORKSPACE` files of the users.
_ALLOWED_REPOS = {
    # The main repository, i.e. `rules_python` itself
    "": None,
    "bazel_tools": None,
    # Not loaded by the files of `rules_python`, the `bzl_library` target that
    # is used for `@bazel_tools` has more sources than needed, see
    # `//python/private:bazel_tools`.
    "rules_java": None,
    "rules_java_builtin": None,
}

_tests = []

# NOTE: The users load `py_repositories` from `//python:repositories.bzl`, so
# if it loaded a file from a repository that `py_repositories` creates, e.g.
# `@pypackaging.bzl`, `@bazel_skylib` or `@rules_python_internal`, then the
# WORKSPACE builds would fail with `Cycle in the workspace file detected`. The
# `WORKSPACE` file of `rules_python` defines some of them before calling
# `py_repositories`, so it would not fail for all of them. This is why the
# files that are loaded by the WORKSPACE macros, e.g. `coverage_workspace.bzl`,
# do not use `@pypackaging.bzl` to evaluate the markers and parse the versions.
#
# NOTE: This checks the `deps` of the `bzl_library` targets, so a `load()`
# statement that is added without updating the `deps` is not seen.
def _test_loads_from_preexisting_repos(name):
    analysis_test(
        name = name,
        impl = _test_loads_from_preexisting_repos_impl,
        target = "//python:repositories",
    )

def _test_loads_from_preexisting_repos_impl(env, target):
    got = []
    for src in target[StarlarkLibraryInfo].transitive_srcs.to_list():
        repo = src.owner.workspace_name

        # Bzlmod uses `+` (`~` before Bazel 8) to separate the module name
        # from the rest of the canonical repository name.
        repo, _, _ = repo.partition("+")
        repo, _, _ = repo.partition("~")
        if repo not in _ALLOWED_REPOS:
            got.append(str(src.owner))

    env.expect.that_collection(
        got,
        expr = "files loaded by {} from repos created by py_repositories".format(
            target.label,
        ),
    ).contains_exactly([])

_tests.append(_test_loads_from_preexisting_repos)

def repositories_test_suite(name):
    """Create the test suite.

    Args:
        name: the name of the test suite
    """
    test_suite(
        name = name,
        tests = _tests,
    )
