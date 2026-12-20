# Per-file generation

This test case generates one `py_library` per file in subdirectories.

In `bar`, each `py_test` honors the shared `__test__.py` conftest annotation
and keeps its own imports. Inheriting the entry point's imports would make
the two tests depend on each other.
