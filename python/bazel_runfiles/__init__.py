"""The `bazel-runfiles` PyPI package's import name.

Same API as `runfiles`, under a name that other tools' `runfiles` modules
(such as the one in PyCharm's Python console) can't shadow.

:::{versionadded} VERSION_NEXT_FEATURE
:::
"""

from .runfiles import *  # noqa: F403
