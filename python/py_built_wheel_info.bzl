"""Provider for a Python wheel built in a Bazel build action.

:::{note}
This API is experimental and may change in future releases.
:::
"""

load(
    "//python/private/pypi:py_built_wheel_info.bzl",
    _PyBuiltWheelInfo = "PyBuiltWheelInfo",
)

PyBuiltWheelInfo = _PyBuiltWheelInfo
