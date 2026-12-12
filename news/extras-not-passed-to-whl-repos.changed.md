(pypi) With bzlmod the extras are no longer passed to the whl repositories: a
wheel uses one repository for all platforms and the `whl` targets ignore the
extras ([#2786](https://github.com/bazel-contrib/rules_python/issues/2786)).
