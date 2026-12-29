"""Expanding the platform tags with pypackaging.bzl.

NOTE: `//python:repositories.bzl` loads `select_whl.bzl`, so that file cannot
load `@pypackaging.bzl`, which `py_repositories` creates. This file is only
loaded by the code that runs after it.
"""

load("@pypackaging.bzl", "pypackaging")

# The tags generated for a generic interpreter and no ABI, which list each
# compatible platform once, e.g. `py3-none-manylinux_2_17_x86_64`.
_PREFIX = "py3-none-"

def expand_platform_tag(tag):
    """Returns the platform tags that are compatible with a platform tag.

    It follows pip, e.g. `manylinux_2_17_x86_64` is compatible with the older
    glibc versions and the legacy `manylinux2014_x86_64` alias.

    Args:
        tag: {type}`str` a platform tag, e.g. `manylinux_2_17_x86_64`.

    Returns:
        {type}`list[str]` the compatible platform tags, newest first.
    """
    ret = {}
    supported_tags = pypackaging.tags.get_supported(
        version = "3",
        platforms = [tag],
        impl = "py",
    )
    for supported in supported_tags:
        if not supported.startswith(_PREFIX):
            continue
        platform = supported[len(_PREFIX):]
        if platform != "any":
            ret[platform] = None

    return list(ret)
