(pypi) With bzlmod changing the extras in the lock file no longer refetches
the wheels; the `whl` targets and the `experimental_requirement_cycles` groups
ignore the extras
([#2786](https://github.com/bazel-contrib/rules_python/issues/2786)).
