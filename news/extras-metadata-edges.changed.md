(pypi) Dependencies between PyPI packages now use the extras from the wheel
`METADATA`; a warning is printed for the ones missing in the lock file, see the
[extras docs](https://rules-python.readthedocs.io/en/latest/pypi/use.html#extras)
([#2786](https://github.com/bazel-contrib/rules_python/issues/2786),
[#4168](https://github.com/bazel-contrib/rules_python/issues/4168)).
