(pypi) {obj}`compile_pip_requirements` on Windows no longer writes absolute
runfiles paths into the `# via` annotations of inputs it can't find by a
relative path, such as generated files in another repository.
