# Copyright 2018 The Bazel Authors. All rights reserved.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Alias of {py:mod}`bazel_runfiles.runfiles`, kept for existing imports.

The implementation lives in the {py:mod}`bazel_runfiles` package, whose name
can't clash with other top-level `runfiles` modules (such as the one PyCharm
puts on `sys.path`). Both the `bazel-runfiles` wheel and the
`@rules_python//python/runfiles` target make it importable, so
`from bazel_runfiles import Runfiles` works everywhere and yields the same
objects as `runfiles` and `python.runfiles`.

:::{versionchanged} VERSION_NEXT_FEATURE
The implementation moved to {py:mod}`bazel_runfiles`, and this module now
aliases it.
:::
"""

from bazel_runfiles.runfiles import *  # noqa: F403
from bazel_runfiles.runfiles import (  # noqa: F401
    _DirectoryBased,
    _ManifestBased,
    _RepositoryMapping,
    _Runfiles,
)
