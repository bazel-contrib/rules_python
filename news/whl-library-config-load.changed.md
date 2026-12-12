(pypi) The file that `whl_library.config_load` points to must now also define
`deps_without_extras` and list the extras of each package in `packages`, which
the hub `config.bzl` files do.
