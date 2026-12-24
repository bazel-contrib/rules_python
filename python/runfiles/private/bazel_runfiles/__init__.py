"""The `bazel_runfiles` package for Bazel runfiles lookup.

Provided by both the `bazel-runfiles` PyPI package and the
`@rules_python//python/runfiles` Bazel target. Exposes the same API as
{py:mod}`runfiles`, under a name that other tools' `runfiles` modules
(such as the one in PyCharm's Python console) can't shadow.

:::{versionadded} VERSION_NEXT_FEATURE
:::
"""

from .runfiles import *  # noqa: F403
