"""The Python versions that the bundled `coverage` package is locked for."""

# The `X.Y` Python versions that have a `coverage` version locked in the
# `uv.lock` file. The `rules_python_coverage` pip hub is created for them in
# `MODULE.bazel` and the `coverage_wheels.bzl` file, which the WORKSPACE
# toolchains use, is generated for them.
# LINT.IfChange(coverage_python_versions)
COVERAGE_PYTHON_VERSIONS = [
    "3.9",
    "3.10",
    "3.11",
    "3.12",
    "3.13",
    "3.14",
    "3.15",
]
# LINT.ThenChange(//MODULE.bazel:coverage_python_versions)
