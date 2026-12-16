(zipapp) `--build_python_zip` now keeps symlinks in the runfiles as symlinks,
so it no longer fails when a `py_binary` has another `py_binary` in its
runfiles.
