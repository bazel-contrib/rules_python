(pypi) `requirement` from the generated `requirements.bzl` now accepts an
extra, e.g. `requirement("google-api-core[grpc]")`, and
`pip_utils.requirement_label` was added
([#2786](https://github.com/bazel-contrib/rules_python/issues/2786)).
