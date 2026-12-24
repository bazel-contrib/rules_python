(rules) **BREAKING** `//python:{python_version,PY2,PY3}` and
`//python/constraints:py{2,3}_interpreter_path` no longer alias or share
identity with `@bazel_tools//tools/python:*` in `select()` or constraints;
`//python:python_version` always reports `PY3`.
