# Python root imports

This test case asserts that targets in the package that declares
`# gazelle:python_root` get `imports = ["."]`, as targets in the packages
below it get the relative path up to it (`imports = [".."]`), so a module in
the root package can import its neighbours with an absolute import.
See https://github.com/bazel-contrib/rules_python/issues/2571.

It also asserts that a `py_proto_library` gets no `imports`, an attribute it
does not have, and that a `py_library` whose `imports` is already set keeps it
(`src2`).
