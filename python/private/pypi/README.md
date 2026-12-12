# PyPI integration code

This code is for integrating with PyPI and other compatible indexes. At the
moment we have code for:
* Downloading packages using `pip` or `repository_ctx.download`.
* Interacting with PyPI compatible indexes via [SimpleAPI] spec.
* Locking a `requirements.in` or [PEP621] compliant `pyproject.toml`.

[PEP621]: https://peps.python.org/pep-0621/

## Targets of the whl repositories

The hub repositories have aliases to the targets of the whl repositories, so
all of the whl repositories need to have:
* `srcs`: the package itself. It can be any target that has `PyInfo`, e.g. a
  `py_library` with the extracted files or a rule that installs the wheel to a
  directory in a build action.
* `whl_file`, `data`, `dist_info` and `extracted_whl_files`: the file groups.
* `pkg`, `[]`, `[<extra>]` and `whl`: the package with the dependencies, which
  are created by `whl_library_deps_targets` from the `Requires-Dist` and
  `Provides-Extra` fields of the wheel `METADATA`. The hub uses the `[]` target
  and the `[<extra>]` targets for the extras that the lock file requests, so
  they are always created, even if the package does not provide the extra.
* `_whl[]` and `_whl[<extra>]`: the wheels of the `[]` and `[<extra>]` targets
  and of their dependencies, which are also created by
  `whl_library_deps_targets`. The hub creates its `whl` target from them.
