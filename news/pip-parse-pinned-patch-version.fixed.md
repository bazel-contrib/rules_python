(pypi) {obj}`pip.parse` with an `X.Y` {attr}`pip.parse.python_version` now
uses the latest registered `X.Y.Z` toolchain, and evaluates the requirement
markers for its version, instead of being ignored
([#4415](https://github.com/bazel-contrib/rules_python/pull/4415)).
