# Conflicting annotations in a per-file test

A test and its local `__test__.py` entry point set opposite values for
`include_pytest_conftest`. Gazelle should report both sources before generating
the `py_test`.
